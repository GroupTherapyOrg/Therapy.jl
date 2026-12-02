# WasmReactiveRuntime.jl — Pure-Julia reactive runtime for WasmTarget v2 islands
#
# Replaces the old hand-assembled Wasm bytecode runtime with pure Julia code
# compiled directly to WasmGC by `WasmTarget.compile`.
#
# Reactive semantics (Leptos / SolidJS parity):
# - Auto-tracking: `_STATE.observer` records active effect index into per-signal
#   `UInt64` subscriber bitsets (`_STATE.sub_0`, `_STATE.sub_1`, ...)
# - Dynamic dependency cleanup: before re-running effect `i`, bit `i` is cleared
#   from every signal subscriber bitset
# - Auto-batching: `_batch_start()` / `_batch_end()` coalesce multiple signal
#   writes inside event handlers into a single `_rt_flush` pass (with cascading
#   loop if an effect writes another signal)
# - Static dispatch: `_run_effect(i::Int32)` dispatches directly to generated
#   effect functions (no funcref tables, no `call_indirect`, zero raw bytecode)

const MAX_ISLAND_EFFECTS = 64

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
    _emit_reactive_state_expr(signals, show_hks) -> Expr

Generate the island's `mutable struct _IslandState`, singleton `const _STATE`,
and per-signal `_track_i`, `_notify_i`, `_G_i`, and `_S_i` definitions.
"""
function _emit_reactive_state_expr(
    signals::Vector{AnalyzedSignal},
    show_hks::Vector{Int},
    setter_by_id::Dict{UInt64, Any} = Dict{UInt64, Any}(),
)::Expr
    state_fields = Expr[
        :(observer::Int32),
        :(batch_depth::Int32),
        :(pending::UInt64),
    ]
    state_inits = Any[Int32(-1), Int32(0), UInt64(0)]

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
        push!(state_fields, :($subfield::UInt64))
        push!(state_inits, UInt64(0))

        push!(clear_stmts, :(_STATE.$subfield &= mask))

        track_fn = Symbol("_track_$(idx)")
        notify_fn = Symbol("_notify_$(idx)")
        getter_type = Symbol("_G$(idx)")
        setter_type = Symbol("_S$(idx)")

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
                :(ccall(
                    ($(QuoteNode(pub_sym)), "signals"),
                    Cvoid,
                    (_WT.WasmExternRef,),
                    _WT.to_js_string(nv),
                ))
            elseif kind == :f64
                :(ccall(($(QuoteNode(pub_sym)), "signals"), Cvoid, (Float64,), Float64(nv)))
            elseif kind == :i32
                :(ccall(
                    ($(QuoteNode(pub_sym)), "signals"),
                    Cvoid,
                    (Int32,),
                    _to_vis(nv),
                ))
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
                $publish_expr
                $notify_fn()
                return nv
            end
        else
            quote
                nv = $convert_expr
                if _STATE.$sfield != nv
                    _STATE.$sfield = nv
                    $publish_expr
                    $notify_fn()
                end
                return nv
            end
        end

        push!(
            signal_defs,
            quote
                @inline function $track_fn()::Nothing
                    obs = _STATE.observer
                    if obs >= Int32(0)
                        _STATE.$subfield |= (UInt64(1) << obs)
                    end
                    return nothing
                end

                @inline function $notify_fn()::Nothing
                    bits = _STATE.$subfield
                    if bits != UInt64(0)
                        if _STATE.batch_depth > Int32(0)
                            _STATE.pending |= bits
                        else
                            _rt_flush(bits)
                        end
                    end
                    return nothing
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

    for shk in show_hks
        prev_field = Symbol("show_prev_$(shk)")
        push!(state_fields, :($prev_field::Int32))
        push!(state_inits, Int32(-1))
    end

    state_struct = Expr(
        :struct,
        true,
        :_IslandState,
        Expr(:block, state_fields...),
    )
    state_ctor = Expr(:call, :_IslandState, state_inits...)

    return quote
        $state_struct
        const _STATE = $state_ctor
        const _KEEP_EXPORTS = Ref(false)
        const _KEEP_SINK_I64 = Ref(Int64(0))
        const _KEEP_SINK_F64 = Ref(0.0)

        @inline function _clear_observer_subs(mask::UInt64)::Nothing
            $(clear_stmts...)
            return nothing
        end

        $(signal_defs...)
    end
end

"""
    _emit_reactive_flush_expr(effect_fn_names::Vector{Symbol}) -> Expr

Generate `_run_effect(i::Int32)`, `_rt_flush(bits::UInt64)`, `_batch_start()`,
and `_batch_end()` in pure Julia for the island's compiled effect list.
"""
function _emit_reactive_flush_expr(effect_fn_names::Vector{Symbol})::Expr
    n_effects = length(effect_fn_names)
    n_effects <= MAX_ISLAND_EFFECTS ||
        error("island has $n_effects effects, exceeding the $MAX_ISLAND_EFFECTS-effect bitset limit")

    # Build static if/elseif chain for _run_effect(i::Int32)
    dispatch_expr = :(return nothing)
    for k in n_effects:-1:1
        eff_sym = effect_fn_names[k]
        idx = Int32(k - 1)
        dispatch_expr = Expr(
            :if,
            :(i == $idx),
            quote
                $eff_sym()
                return nothing
            end,
            dispatch_expr,
        )
    end

    return quote
        @noinline function _run_effect(i::Int32)::Nothing
            $dispatch_expr
        end

        @noinline function _rt_flush(bits::UInt64)::Nothing
            prev = _STATE.observer
            i = Int32(0)
            while i < Int32($n_effects)
                if ((bits >> i) & UInt64(1)) != UInt64(0)
                    _STATE.observer = i
                    _clear_observer_subs(~(UInt64(1) << i))
                    _run_effect(i)
                end
                i += Int32(1)
            end
            _STATE.observer = prev
            return nothing
        end

        @inline function _batch_start()::Nothing
            _STATE.batch_depth += Int32(1)
            return nothing
        end

        @inline function _batch_end()::Nothing
            _STATE.batch_depth -= Int32(1)
            if _STATE.batch_depth == Int32(0)
                while _STATE.pending != UInt64(0)
                    p = _STATE.pending
                    _STATE.pending = UInt64(0)
                    _rt_flush(p)
                end
            end
            return nothing
        end
    end
end
