# WasmReactiveRuntime.jl — Pure-Julia reactive runtime for WasmTarget v2 islands
#
# Replaces the old hand-assembled Wasm bytecode runtime with pure Julia code
# compiled directly to WasmGC by `WasmTarget.compile`.
#
# Reactive semantics (Leptos / SolidJS parity):
# - Auto-tracking: `_STATE.observer` records active effect index into per-signal
#   subscriber bitsets (`UInt64` fast-path for <= 64 effects, `Vector{UInt64}`
#   multi-word bitset for 65+ effects with no hard upper cap)
# - Dynamic dependency cleanup: before re-running effect `i`, bit `i` is cleared
#   from every signal subscriber bitset
# - Memo caching: `_STATE.mdirty_m` flags invalidate dependent memos on signal
#   mutation so diamond graphs evaluate each memo at most once per update
# - Auto-batching: `_batch_start()` / `_batch_end()` coalesce multiple signal
#   writes inside event handlers into a single `_rt_flush` pass (with cascading
#   loop if an effect writes another signal)
# - Static dispatch: `_run_effect(i::Int32)` dispatches via balanced binary tree
#   to generated effect functions (no funcref tables, no `call_indirect`)

"""Classify a signal's Wasm/JS boundary representation from its Julia type."""
function _signal_wasm_kind(sig::AnalyzedSignal)::Symbol
    if sig.type !== nothing && sig.type <: AbstractString
        return :string_ref
    elseif sig.type !== nothing && sig.type === Bool
        return :i32
    elseif sig.type !== nothing && sig.type <: AbstractFloat
        return :f64
    elseif sig.type !== nothing && sig.type <: AbstractVector
        return :vec_ref
    elseif sig.type !== nothing && sig.type <: Integer
        return :i64
    elseif sig.type !== nothing && isconcretetype(sig.type) && isstructtype(sig.type) && !(sig.type <: Number)
        return :struct_ref
    else
        return :i64
    end
end

"""Concrete Julia storage type for a signal inside `_IslandState`."""
function _signal_storage_type(sig::AnalyzedSignal)::DataType
    T = sig.type
    if T === Bool
        return Bool
    elseif T !== nothing && T <: AbstractFloat
        return Float64
    elseif T !== nothing && T <: AbstractString
        return String
    elseif T === Int32
        return Int32
    elseif T !== nothing && T <: Integer
        return Int64
    elseif T !== nothing && T <: AbstractVector && isconcretetype(T)
        return T
    elseif sig.initial_value !== nothing && isconcretetype(typeof(sig.initial_value))
        return typeof(sig.initial_value)
    else
        return Int64
    end
end

"""Normalized initial value matching `_signal_storage_type(sig)`."""
function _signal_initial_value(sig::AnalyzedSignal, ::Type{T}) where {T}
    v = sig.initial_value
    if T === Bool
        return v isa Bool ? v : (v isa Number ? v != 0 : false)
    elseif T === Float64
        return v isa Number ? Float64(v) : 0.0
    elseif T === String
        return v isa AbstractString ? String(v) : ""
    elseif T === Int32
        return v isa Number ? Int32(v) : Int32(0)
    elseif T === Int64
        return v isa Number ? Int64(v) : Int64(0)
    elseif T <: AbstractVector
        return copy(v)
    else
        return convert(T, v)
    end
end

"""Truthiness helper expressions emitted into every generated island module."""
function _emit_truthiness_helpers_expr()::Expr
    return quote
        @inline _to_vis(x::Bool)::Int32 = x ? Int32(1) : Int32(0)
        @inline _to_vis(x::Integer)::Int32 = x != 0 ? Int32(1) : Int32(0)
        @inline _to_vis(x::AbstractFloat)::Int32 = x != 0.0 ? Int32(1) : Int32(0)
        @inline _to_vis(x::AbstractString)::Int32 = isempty(x) ? Int32(0) : Int32(1)
        @inline _to_vis(::Nothing)::Int32 = Int32(0)
    end
end

"""
    _emit_reactive_state_expr(signals, show_hks, setter_by_id; n_effect_words, memo_specs, sig_to_memos) -> Expr

Generate the island's `mutable struct _IslandState`, singleton `const _STATE`,
and per-signal `_track_i`, `_notify_i`, `_G_i`, and `_S_i` definitions.

When `n_effect_words == 1` (`<= 64` effects), subscriber & pending bitsets use a
single zero-allocation `UInt64`. When `n_effect_words > 1` (`65+` effects), they
use `Vector{UInt64}` multi-word bitsets with no upper effect limit.
"""
function _emit_reactive_state_expr(
    signals::Vector{AnalyzedSignal},
    show_hks::Vector{Int},
    setter_by_id::Dict{UInt64, Any} = Dict{UInt64, Any}();
    n_effect_words::Int = 1,
    memo_specs::Vector = Any[],
    sig_to_memos::Dict{Int, Vector{Int}} = Dict{Int, Vector{Int}}(),
)::Expr
    multi_word = n_effect_words > 1

    state_fields = Expr[
        :(observer::Int32),
        :(batch_depth::Int32),
        :(flushing::Bool),
        multi_word ? :(pending::Vector{UInt64}) : :(pending::UInt64),
    ]
    state_inits = Any[
        Int32(-1),
        Int32(0),
        false,
        multi_word ? zeros(UInt64, n_effect_words) : UInt64(0),
    ]

    signal_defs = Expr[]
    clear_stmts = Expr[]

    for (i, sig) in enumerate(signals)
        idx = i - 1
        T = _signal_storage_type(sig)
        init_val = _signal_initial_value(sig, T)
        kind = _signal_wasm_kind(sig)

        sfield = Symbol("s_$(idx)")
        subfield = Symbol("sub_$(idx)")
        push!(state_fields, :($sfield::$T))
        push!(state_inits, init_val)
        if multi_word
            push!(state_fields, :($subfield::Vector{UInt64}))
            push!(state_inits, zeros(UInt64, n_effect_words))
            push!(clear_stmts, :(_STATE.$subfield[word_idx] &= mask))
        else
            push!(state_fields, :($subfield::UInt64))
            push!(state_inits, UInt64(0))
            push!(clear_stmts, :(_STATE.$subfield &= mask))
        end

        track_fn = Symbol("_track_$(idx)")
        notify_fn = Symbol("_notify_$(idx)")
        getter_type = Symbol("_G$(idx)")
        setter_type = Symbol("_S$(idx)")

        # Mark dependent cached memos dirty whenever this signal mutates
        dep_memos = get(sig_to_memos, idx, Int[])
        dirty_memo_stmts = Expr[
            :(_STATE.$(Symbol("mdirty_$(midx)")) = true)
            for midx in dep_memos
        ]

        # Transform support for create_signal(initial, transform)
        orig_setter = get(setter_by_id, sig.id, nothing)
        if orig_setter isa TransformSignalSetter
            tx_const = Symbol("_TX_$(idx)")
            push!(signal_defs, :(const $tx_const = $(orig_setter.transform)))
            convert_expr = :(convert($T, $tx_const(val)))
        elseif T === Bool
            convert_expr = :(val isa Bool ? val : (val != 0))
        else
            convert_expr = :(convert($T, val))
        end

        # Shared signal publish call (when mutated inside Wasm)
        publish_expr = if sig.shared_name !== nothing
            pub_sym = Symbol("pub_s$(idx)")
            if kind == :string_ref
                :(
                    ccall(
                        ($(QuoteNode(pub_sym)), "signals"),
                        Cvoid,
                        (_WT.WasmExternRef,),
                        _WT.to_js_string(nv),
                    )
                )
            elseif kind == :f64
                :(ccall(($(QuoteNode(pub_sym)), "signals"), Cvoid, (Float64,), Float64(nv)))
            elseif kind == :i32
                :(ccall(($(QuoteNode(pub_sym)), "signals"), Cvoid, (Int32,), _to_vis(nv)))
            else
                :(ccall(($(QuoteNode(pub_sym)), "signals"), Cvoid, (Int64,), Int64(nv)))
            end
        else
            :(nothing)
        end

        setter_body = if T <: AbstractVector
            quote
                nv = $convert_expr
                _STATE.$sfield = nv
                $(dirty_memo_stmts...)
                $publish_expr
                $notify_fn()
                return nv
            end
        else
            quote
                nv = $convert_expr
                if !isequal(_STATE.$sfield, nv)
                    _STATE.$sfield = nv
                    $(dirty_memo_stmts...)
                    $publish_expr
                    $notify_fn()
                end
                return nv
            end
        end

        track_body = if multi_word
            quote
                obs = _STATE.observer
                if obs >= Int32(0)
                    w = Int(obs >> Int32(6)) + 1
                    bit = UInt64(1) << (obs & Int32(63))
                    _STATE.$subfield[w] |= bit
                end
                return nothing
            end
        else
            quote
                obs = _STATE.observer
                if obs >= Int32(0)
                    _STATE.$subfield |= (UInt64(1) << obs)
                end
                return nothing
            end
        end

        notify_body = if multi_word
            quote
                subs = _STATE.$subfield
                any_set = false
                w = 1
                while w <= $n_effect_words
                    if subs[w] != UInt64(0)
                        any_set = true
                        break
                    end
                    w += 1
                end
                if any_set
                    if _STATE.batch_depth > Int32(0) || _STATE.flushing
                        pend = _STATE.pending
                        w = 1
                        while w <= $n_effect_words
                            pend[w] |= subs[w]
                            w += 1
                        end
                    else
                        snap = Vector{UInt64}(undef, $n_effect_words)
                        w = 1
                        while w <= $n_effect_words
                            snap[w] = subs[w]
                            w += 1
                        end
                        _rt_flush(snap)
                    end
                end
                return nothing
            end
        else
            quote
                bits = _STATE.$subfield
                if bits != UInt64(0)
                    if _STATE.batch_depth > Int32(0) || _STATE.flushing
                        _STATE.pending |= bits
                    else
                        _rt_flush(bits)
                    end
                end
                return nothing
            end
        end

        push!(
            signal_defs,
            quote
                @inline function $track_fn()::Nothing
                    $track_body
                end

                @inline function $notify_fn()::Nothing
                    $notify_body
                end

                struct $getter_type end
                @inline function (::$getter_type)()::$T
                    $track_fn()
                    return _STATE.$sfield
                end

                struct $setter_type end
                @inline function (::$setter_type)(val)::$T
                    $setter_body
                end
            end,
        )
    end

    # Cached memo storage & dirty flags
    for ms in memo_specs
        mval_field = Symbol("mval_$(ms.idx)")
        mdirty_field = Symbol("mdirty_$(ms.idx)")
        push!(state_fields, :($mval_field::$(ms.storage_type)))
        push!(state_inits, ms.init_val)
        push!(state_fields, :($mdirty_field::Bool))
        push!(state_inits, true)
    end

    for shk in show_hks
        prev_field = Symbol("show_prev_$(shk)")
        push!(state_fields, :($prev_field::Int32))
        push!(state_inits, Int32(-1))
    end

    state_struct = Expr(:struct, true, :_IslandState, Expr(:block, state_fields...))
    state_ctor = Expr(:call, :_IslandState, state_inits...)

    clear_fn_expr = if multi_word
        quote
            @inline function _clear_observer_subs(word_idx::Int, mask::UInt64)::Nothing
                $(clear_stmts...)
                return nothing
            end
        end
    else
        quote
            @inline function _clear_observer_subs(mask::UInt64)::Nothing
                $(clear_stmts...)
                return nothing
            end
        end
    end

    return quote
        $state_struct
        const _STATE = $state_ctor
        const _KEEP_EXPORTS = Ref(false)
        const _KEEP_SINK_I64 = Ref(Int64(0))
        const _KEEP_SINK_F64 = Ref(0.0)

        $clear_fn_expr

        $(signal_defs...)
    end
end

"""Build a balanced binary-search dispatch tree for `_run_effect(i::Int32)`."""
function _build_effect_dispatch_tree(
    effect_fn_names::Vector{Symbol},
    lo::Int,
    hi::Int,
)::Expr
    if lo > hi
        return :(return nothing)
    elseif lo == hi
        eff_sym = effect_fn_names[lo]
        idx = Int32(lo - 1)
        return Expr(
            :if,
            :(i == $idx),
            quote
                $eff_sym()
                return nothing
            end,
            :(return nothing),
        )
    elseif hi - lo <= 3
        expr = :(return nothing)
        for k in hi:-1:lo
            eff_sym = effect_fn_names[k]
            idx = Int32(k - 1)
            expr = Expr(
                :if,
                :(i == $idx),
                quote
                    $eff_sym()
                    return nothing
                end,
                expr,
            )
        end
        return expr
    else
        mid = (lo + hi) >> 1
        mid_idx = Int32(
            mid,
        ) # 0-based start of right half (`mid` is 1-based end of left half)
        left_expr = _build_effect_dispatch_tree(effect_fn_names, lo, mid)
        right_expr = _build_effect_dispatch_tree(effect_fn_names, mid + 1, hi)
        return Expr(:if, :(i < $mid_idx), left_expr, right_expr)
    end
end

"""
    _emit_reactive_flush_expr(effect_fn_names::Vector{Symbol}; n_effect_words::Int = 1) -> Expr

Generate `_run_effect(i::Int32)`, `_rt_flush(...)`, `_batch_start()`,
and `_batch_end()` in pure Julia for the island's compiled effect list.
"""
function _emit_reactive_flush_expr(
    effect_fn_names::Vector{Symbol};
    n_effect_words::Int = 1,
)::Expr
    n_effects = length(effect_fn_names)
    multi_word = n_effect_words > 1
    n_effects <= n_effect_words * 64 ||
        error(
            "island has $n_effects effects, exceeding allocated $(n_effect_words * 64)-effect bitset capacity",
        )

    dispatch_expr = _build_effect_dispatch_tree(effect_fn_names, 1, n_effects)

    if !multi_word
        return quote
            @noinline function _run_effect(i::Int32)::Nothing
                $dispatch_expr
            end

            @noinline function _rt_flush(initial_bits::UInt64)::Nothing
                prev = _STATE.observer
                was_flushing = _STATE.flushing
                _STATE.flushing = true
                bits = initial_bits
                while bits != UInt64(0)
                    i = Int32(0)
                    while i < Int32($n_effects)
                        if ((bits >> i) & UInt64(1)) != UInt64(0)
                            _STATE.observer = i
                            _clear_observer_subs(~(UInt64(1) << i))
                            _run_effect(i)
                        end
                        i += Int32(1)
                    end
                    bits = _STATE.pending
                    _STATE.pending = UInt64(0)
                end
                _STATE.observer = prev
                _STATE.flushing = was_flushing
                return nothing
            end

            Base.@ccallable "_rt_reset" function _rt_reset()::Nothing
                @noinline
                _STATE.observer = Int32(-1)
                _STATE.flushing = false
                _STATE.batch_depth = Int32(0)
                _STATE.pending = UInt64(0)
                return nothing
            end

            @inline function _batch_start()::Nothing
                _STATE.batch_depth += Int32(1)
                return nothing
            end

            @inline function _batch_end()::Nothing
                if _STATE.batch_depth <= Int32(0)
                    _STATE.batch_depth = Int32(0)
                    return nothing
                end
                _STATE.batch_depth -= Int32(1)
                if _STATE.batch_depth == Int32(0) && !_STATE.flushing && _STATE.pending != UInt64(0)
                    p = _STATE.pending
                    _STATE.pending = UInt64(0)
                    _rt_flush(p)
                end
                return nothing
            end
        end
    else
        return quote
            @noinline function _run_effect(i::Int32)::Nothing
                $dispatch_expr
            end

            @noinline function _rt_flush(initial_bits::Vector{UInt64})::Nothing
                prev = _STATE.observer
                was_flushing = _STATE.flushing
                _STATE.flushing = true
                bits = initial_bits
                has_bits = true
                while has_bits
                    w = 1
                    while w <= $n_effect_words
                        word = bits[w]
                        if word != UInt64(0)
                            base = Int32((w - 1) << 6)
                            b = Int32(0)
                            while b < Int32(64)
                                idx = base + b
                                if idx >= Int32($n_effects)
                                    break
                                end
                                if ((word >> b) & UInt64(1)) != UInt64(0)
                                    _STATE.observer = idx
                                    _clear_observer_subs(w, ~(UInt64(1) << b))
                                    _run_effect(idx)
                                end
                                b += Int32(1)
                            end
                        end
                        w += 1
                    end
                    has_bits = false
                    pend = _STATE.pending
                    w = 1
                    while w <= $n_effect_words
                        if pend[w] != UInt64(0)
                            has_bits = true
                            break
                        end
                        w += 1
                    end
                    if has_bits
                        next_bits = Vector{UInt64}(undef, $n_effect_words)
                        w = 1
                        while w <= $n_effect_words
                            next_bits[w] = pend[w]
                            pend[w] = UInt64(0)
                            w += 1
                        end
                        bits = next_bits
                    end
                end
                _STATE.observer = prev
                _STATE.flushing = was_flushing
                return nothing
            end

            Base.@ccallable "_rt_reset" function _rt_reset()::Nothing
                @noinline
                _STATE.observer = Int32(-1)
                _STATE.flushing = false
                _STATE.batch_depth = Int32(0)
                pend = _STATE.pending
                w = 1
                while w <= $n_effect_words
                    pend[w] = UInt64(0)
                    w += 1
                end
                return nothing
            end

            @inline function _has_pending()::Bool
                pend = _STATE.pending
                w = 1
                while w <= $n_effect_words
                    if pend[w] != UInt64(0)
                        return true
                    end
                    w += 1
                end
                return false
            end

            @inline function _batch_start()::Nothing
                _STATE.batch_depth += Int32(1)
                return nothing
            end

            @inline function _batch_end()::Nothing
                if _STATE.batch_depth <= Int32(0)
                    _STATE.batch_depth = Int32(0)
                    return nothing
                end
                _STATE.batch_depth -= Int32(1)
                if _STATE.batch_depth == Int32(0) && !_STATE.flushing && _has_pending()
                    p = Vector{UInt64}(undef, $n_effect_words)
                    pend = _STATE.pending
                    w = 1
                    while w <= $n_effect_words
                        p[w] = pend[w]
                        pend[w] = UInt64(0)
                        w += 1
                    end
                    _rt_flush(p)
                end
                return nothing
            end
        end
    end
end
