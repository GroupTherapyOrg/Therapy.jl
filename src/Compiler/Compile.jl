# Compile.jl — Pure-Julia @island → WasmGC compiler (WasmTarget v2)
#
# Architecture:
#   1. Analyze @island component (`analyze_component`) to discover signals,
#      memos, bindings, Show/For control flow, effects, mount hooks, and
#      event handlers.
#   2. Synthesize a self-contained Julia module containing:
#      - `_IslandState` + per-signal auto-tracking getters/setters (`_G_i`, `_S_i`)
#      - Rebound user closures (memos, Show conditions, handlers, effects)
#        whose captured `SignalGetter`/`SignalSetter`/`MemoAnalysisGetter`
#        fields are swapped for the island's zero-cost typed accessors
#      - Pure-Julia reactive flush/batching runtime (`_rt_flush`, `_batch_start`,
#        `_batch_end`) calling typed host-module `ccall` stubs (`dom`, `for_fns`,
#        `js`, `eff_js`, `signals`, and optional `canvas2d`)
#      - `Base.@ccallable` exports for handlers (`_hwN`), signal boundary hooks
#        (`_init_sN`, `_set_sN`, `_set_sN_ext`, `_get_sN`), and mounts
#      - Entry point `_init()` which runs the initial reactive flush
#   3. Compile the entire island in ONE closed-world `WasmTarget.compile` call
#      with `host_modules`.
#   4. Emit a compact JS hydration IIFE that populates per-island DOM node &
#      fragment maps, syncs `data-props` and shared signals, delegates `$$event`
#      handlers, and calls `ex._init()`.

import WasmTarget
const WT = WasmTarget

include("CanvasProvider.jl")
include("HostExtension.jl")
include("Floating.jl")
include("Analysis.jl")
include("SignalRuntime.jl")
include("ForRuntime.jl")
include("KeyedForRuntime.jl")
include("DOMBridge.jl")
include("WasmReactiveRuntime.jl")
include("JuliaHost.jl")
include("WasmRuntime.jl")
include("Backend.jl")

# ─── Public Output Type ───

struct IslandJSOutput
    js::String
    component_name::String
    n_signals::Int
    n_handlers::Int
    wasm_size::Int
    wasm_bytes::Vector{UInt8}
end

IslandJSOutput(
    js::String,
    component_name::String,
    n_signals::Int,
    n_handlers::Int,
    wasm_size::Int,
) = IslandJSOutput(js, component_name, n_signals, n_handlers, wasm_size, UInt8[])

# ─── Closure Rebinding ───

@generated function _construct_rebound(::Type{T}, args...) where {T}
    return Expr(:new, :T, (:(args[$i]) for i in 1:length(args))...)
end

"""
Recursively rebind a closure (or tuple of closures/accessors), replacing any
captured `SignalGetter`, `SignalSetter`, `TransformSignalSetter`, or
`MemoAnalysisGetter` present in `repl` with the island module's typed Wasm
accessor struct.
"""
function _rebind_value(val, repl::IdDict{Any, Any}, cache::IdDict{Any, Any})
    haskey(repl, val) && return repl[val]
    haskey(cache, val) && return cache[val]

    if val isa Tuple
        changed = false
        new_elems = Vector{Any}(undef, length(val))
        for i in eachindex(val)
            nv = _rebind_value(val[i], repl, cache)
            new_elems[i] = nv
            nv !== val[i] && (changed = true)
        end
        return changed ? Tuple(new_elems) : val
    end

    if val isa Function
        T = typeof(val)
        fnames = fieldnames(T)
        isempty(fnames) && return val

        changed = false
        new_vals = Vector{Any}(undef, length(fnames))
        for (i, fname) in enumerate(fnames)
            isdefined(val, fname) ||
                error(
                    "closure $(T) has undefined captured field `$(fname)` and cannot be compiled to Wasm",
                )
            ov = getfield(val, fname)
            nv = _rebind_value(ov, repl, cache)
            new_vals[i] = nv
            nv !== ov && (changed = true)
        end
        changed || return val

        W = T.name.wrapper
        rebound = if W isa UnionAll
            tvars = TypeVar[]
            cur = W
            while cur isa UnionAll
                push!(tvars, cur.var)
                cur = cur.body
            end
            body = Base.unwrap_unionall(W)
            tvar_map = IdDict{TypeVar, Any}()
            for (i, ft) in enumerate(fieldtypes(body))
                if ft isa TypeVar
                    tvar_map[ft] = typeof(new_vals[i])
                end
            end
            params = Any[get(tvar_map, tv, T.parameters[j]) for (j, tv) in enumerate(tvars)]
            Tnew = Core.apply_type(W, params...)
            _construct_rebound(Tnew, new_vals...)
        else
            _construct_rebound(T, new_vals...)
        end
        cache[val] = rebound
        return rebound
    end

    return val
end

# ─── Type Classification Helpers ───

function _type_wasm_kind(T)::Symbol
    if T !== nothing && T <: AbstractString
        return :string_ref
    elseif T !== nothing && T === Bool
        return :i32
    elseif T !== nothing && T <: AbstractFloat
        return :f64
    elseif T !== nothing && T <: AbstractVector
        return :vec_ref
    else
        return :i64
    end
end

function _memo_return_type(m::AnalyzedMemo)
    if m.initial_value !== nothing
        return typeof(m.initial_value)
    end
    typed = Base.code_typed(m.fn, ())
    return isempty(typed) ? Int64 : typed[1][2]
end

function _dom_setter_symbol(attribute, kind::Symbol)
    if attribute === nothing
        kind == :i64 && return :_wasm_dom_set_text_i64
        kind == :f64 && return :_wasm_dom_set_text_f64
        kind == :i32 && return :_wasm_dom_set_text_bool
        kind == :string_ref && return :_wasm_dom_set_text_str
    elseif attribute === :value
        kind == :i64 && return :_wasm_dom_set_value_i64
        kind == :f64 && return :_wasm_dom_set_value_f64
        kind == :i32 && return :_wasm_dom_set_value_bool
        kind == :string_ref && return :_wasm_dom_set_value_str
    elseif attribute === :class
        kind == :i64 && return :_wasm_dom_set_class_i64
        kind == :f64 && return :_wasm_dom_set_class_f64
        kind == :i32 && return :_wasm_dom_set_class_bool
        kind == :string_ref && return :_wasm_dom_set_class_str
    end
    return nothing
end

function _dom_arg_expr(val_expr, kind::Symbol)
    if kind == :string_ref
        return :(_WT.to_js_string($val_expr))
    elseif kind == :f64
        return :(Float64($val_expr))
    elseif kind == :i32
        return :(_to_vis($val_expr))
    else
        return :(Int64($val_expr))
    end
end

function _ccall_boundary_type(kind::Symbol)
    if kind == :string_ref
        return :(_WT.WasmExternRef)
    elseif kind == :f64
        return :Float64
    elseif kind == :i32
        return :Int32
    else
        return :Int64
    end
end

# ─── Public Entry Point ───

function _is_scalar_prop_val(v)::Bool
    return v isa Bool || v isa Integer || v isa AbstractFloat || v isa AbstractString
end

function _ast_prop_to_signal_ordinal(body, prop_names::Vector{Symbol})::Dict{Symbol, Int}
    result = Dict{Symbol, Int}()
    body === nothing && return result
    prop_set = Set{Symbol}(prop_names)
    sig_ord = Ref(0)

    function walk(ex)
        ex isa Expr || return
        if ex.head === :function || ex.head === :(->)
            return
        end
        if ex.head === :call && !isempty(ex.args)
            callee = ex.args[1]
            is_cs = callee === :create_signal ||
                (callee isa GlobalRef && callee.name === :create_signal)
            if is_cs
                sig_ord[] += 1
                ord = sig_ord[]
                pos_args = Any[]
                for a in ex.args[2:end]
                    a isa Expr && a.head in (:parameters, :kw) && continue
                    push!(pos_args, a)
                end
                init_sym = nothing
                if length(pos_args) >= 1 && pos_args[1] isa Symbol && pos_args[1] in prop_set
                    init_sym = pos_args[1]::Symbol
                elseif length(pos_args) >= 2 && pos_args[2] isa Symbol && pos_args[2] in prop_set
                    init_sym = pos_args[2]::Symbol
                end
                if init_sym !== nothing && !haskey(result, init_sym)
                    result[init_sym] = ord
                end
            end
        end
        for a in ex.args
            walk(a)
        end
    end
    walk(body)
    return result
end

const _NON_BUBBLING_DOM_EVENTS = Set{String}([
    "focus",
    "blur",
    "mouseenter",
    "mouseleave",
    "scroll",
    "load",
    "error",
])

"""
    compile_island(name::Symbol; optimize_wasm::Bool = true, opt_level::Symbol = :Os) -> IslandJSOutput

Compile a registered `@island` component to a self-contained WasmGC module via
`WasmTarget.compile` and return its inline JavaScript hydration IIFE.
`opt_level` is forwarded to `WasmTarget.compile` (`:Os` default, `:O3`, `:O2`, or `:Oz`).
"""
function compile_island(
    name::Symbol;
    optimize_wasm::Bool = true,
    opt_level::Symbol = :Os,
    exception_mode::Symbol = :values,
    batch_for::Bool = true,
    wasm_out_path::Union{String, Nothing} = nothing,
    wasm_url::Union{String, Nothing} = nothing,
    hydrate_eager::Bool = false,
    hydrate::Union{Symbol, Nothing} = nothing,
    wasm_opt_o3::Bool = false,
    use_preanalysis_cache::Bool = false,
    persist_cache::Bool = true,
    telemetry::Union{Nothing, Ref{Any}} = nothing,
)::IslandJSOutput
    island_def = get(ISLAND_REGISTRY, name, nothing)
    if island_def === nothing
        error("Island :$name is not registered. Define it with @island first.")
    end

    effective_hydrate = if hydrate !== nothing
        hydrate
    elseif hydrate_eager
        :eager
    else
        island_def.hydrate
    end
    effective_hydrate in (:eager, :idle, :visible) ||
        error(
            "Invalid hydrate strategy :$effective_hydrate (expected :eager, :idle, or :visible)",
        )

    effective_opt_level = wasm_opt_o3 ? :O3 : opt_level

    # Analyze the component with deterministic props:
    # - Single variant: compile with that specialization.
    # - Multiple variants: allow differing SCALAR props (Bool, Integer,
    #   AbstractFloat, AbstractString) since each instance initializes via
    #   `data-props` + `_init_sN`; fail closed if any non-scalar prop differs.
    variants = get_island_prop_variants(name)
    prop_kwargs = if variants === nothing || isempty(variants)
        nothing
    elseif length(variants) == 1
        first(values(variants))
    else
        defaults_set = get(_ISLAND_PROP_HAS_DEFAULT, name, Set{Symbol}())
        all_keys = Set{Symbol}()
        for v in variants
            for k in keys(v)
                push!(all_keys, k)
            end
        end
        merged = Dict{Symbol, Any}()
        for k in all_keys
            has_all = all(v -> haskey(v, k), variants)
            all_equal = has_all && all(v -> isequal(v[k], variants[1][k]), variants)
            if all_equal
                merged[k] = variants[1][k]
            else
                all_scalar = all(v -> !haskey(v, k) || _is_scalar_prop_val(v[k]), variants)
                all_scalar || error(
                    "Island :$name was rendered with $(length(variants)) distinct prop specializations; " *
                        "a single compiled island artifact cannot safely specialize conflicting props.",
                )
                # Omit differing scalar props that have declared defaults so default call sites get the default value
                if !(k in defaults_set) && has_all
                    merged[k] = variants[1][k]
                end
            end
        end
        isempty(merged) ? nothing : merged
    end

    has_disk_source = !isempty(island_def.source_file) && isfile(island_def.source_file)
    cp_desc = _canvas_provider_fingerprint(active_canvas_provider())
    active_exts = active_host_extensions()
    ext_desc = _host_extensions_fingerprint(active_exts)
    t1_key = ""
    if has_disk_source
        t1_key = _compute_tier1_island_key(;
            component_name = String(name),
            island_def = island_def,
            prop_kwargs = prop_kwargs,
            optimize_wasm = optimize_wasm,
            opt_level = effective_opt_level,
            exception_mode = exception_mode,
            batch_for = batch_for,
            effective_hydrate = effective_hydrate,
            streaming_wasm = wasm_url !== nothing,
            canvas_provider_desc = cp_desc,
            host_extensions_desc = ext_desc,
        )
        if use_preanalysis_cache
            hit = _read_tier1_island_cache(t1_key, wasm_url)
            if hit !== nothing
                if wasm_out_path !== nothing && !isempty(hit.output.wasm_bytes)
                    mkpath(dirname(wasm_out_path))
                    write(wasm_out_path, hit.output.wasm_bytes)
                end
                if telemetry !== nothing
                    telemetry[] = (
                        from_cache = true,
                        cache_tier = "tier1",
                        cache_key = hit.cache_key,
                        dep_files = hit.dep_files,
                    )
                end
                return hit.output
            end
        end
    end

    analysis = if prop_kwargs !== nothing && !isempty(prop_kwargs)
        analyze_component(island_def.render_fn; prop_kwargs...)
    else
        analyze_component(island_def.render_fn)
    end

    extra_salt = sprint() do io
        show(io, island_def.prop_names)
        print(io, "\0")
        show(io, island_def.prop_types)
        print(io, "\0")
        show(io, prop_kwargs)
        print(io, "\0")
        show(io, _normalize_expr_for_hash(island_def.body, :__NONE__))
    end

    inner_tel = Ref{Any}(nothing)
    hydrate_overrides = get_island_hydrate_overrides(name)
    js, wasm_size, wasm_bytes = generate_island_js(
        String(name),
        analysis;
        prop_names = island_def.prop_names,
        prop_types = island_def.prop_types,
        island_body = island_def.body,
        optimize_wasm = optimize_wasm,
        opt_level = effective_opt_level,
        exception_mode = exception_mode,
        batch_for = batch_for,
        wasm_out_path = wasm_out_path,
        wasm_url = wasm_url,
        hydrate_eager = effective_hydrate === :eager,
        hydrate = effective_hydrate,
        hydrate_overrides = hydrate_overrides,
        source_fn = island_def.render_fn,
        extra_files = begin
            ef = has_disk_source ? String[island_def.source_file] : String[]
            append!(ef, _expand_host_extension_watch_files(active_exts))
            ef
        end,
        extra_cache_salt = extra_salt,
        persist_cache = persist_cache,
        telemetry = inner_tel,
    )

    out = IslandJSOutput(
        js,
        String(name),
        length(analysis.signals),
        length(analysis.handlers),
        wasm_size,
        wasm_bytes,
    )

    tel_val = inner_tel[]
    if persist_cache && has_disk_source && !isempty(t1_key) && tel_val !== nothing
        _write_tier1_island_cache(
            t1_key,
            out,
            tel_val.cache_key,
            wasm_url,
            tel_val.dep_files,
        )
    end
    if telemetry !== nothing && tel_val !== nothing
        telemetry[] = tel_val
    end

    return out
end

# ─── Island Module Synthesis + Compilation + JS Loader Generation ───

function generate_island_js(
    component_name::String,
    analysis::ComponentAnalysis;
    prop_names::Vector{Symbol} = Symbol[],
    prop_types::Vector{Type} = Type[],
    island_body::Any = nothing,
    optimize_wasm::Bool = true,
    opt_level::Symbol = :Os,
    exception_mode::Symbol = :values,
    batch_for::Bool = true,
    wasm_out_path::Union{String, Nothing} = nothing,
    wasm_url::Union{String, Nothing} = nothing,
    hydrate_eager::Bool = false,
    hydrate::Symbol = hydrate_eager ? :eager : :idle,
    hydrate_overrides::Set{Symbol} = Set{Symbol}(),
    wasm_opt_o3::Bool = false,
    source_fn::Any = nothing,
    extra_files::Vector{String} = String[],
    extra_cache_salt::String = "",
    persist_cache::Bool = true,
    telemetry::Union{Nothing, Ref{Any}} = nothing,
)::Tuple{String, Int, Vector{UInt8}}
    cn = lowercase(component_name)

    # ─── Signal index map (signal_id -> 0-based index) ───
    sig_idx = Dict{UInt64, Int}()
    for (i, sig) in enumerate(analysis.signals)
        sig_idx[sig.id] = i - 1
    end

    string_signal_indices = Set{Int}()
    bool_signal_indices = Set{Int}()
    float_signal_indices = Set{Int}()
    vec_signal_indices = Set{Int}()
    for (i, sig) in enumerate(analysis.signals)
        idx = i - 1
        k = _signal_wasm_kind(sig)
        k == :string_ref && push!(string_signal_indices, idx)
        k == :i32 && push!(bool_signal_indices, idx)
        k == :f64 && push!(float_signal_indices, idx)
        k == :vec_ref && push!(vec_signal_indices, idx)
    end

    # ─── Collect all hydration keys needed by DOM bindings, Show, For, handlers, inputs ───
    needed_hks = Set{Int}()
    for b in analysis.bindings
        haskey(sig_idx, b.signal_id) && push!(needed_hks, b.target_hk)
    end
    for mb in analysis.memo_bindings
        push!(needed_hks, mb.target_hk)
    end
    for bb in analysis.bool_bindings
        haskey(sig_idx, bb.signal_id) && push!(needed_hks, bb.target_hk)
    end
    for mb in analysis.modal_bindings
        haskey(sig_idx, mb.signal_id) && push!(needed_hks, mb.target_hk)
    end
    for sn in analysis.show_nodes
        if haskey(sig_idx, sn.signal_id) || sn.condition_fn !== nothing
            push!(needed_hks, sn.target_hk)
            sn.fallback_hk > 0 && push!(needed_hks, sn.fallback_hk)
        end
    end
    for f in analysis.for_nodes
        push!(needed_hks, f.target_hk)
    end
    show_hk_ranges = [
        (sn.content_hk_start, sn.content_hk_end)
        for sn in analysis.show_nodes
    ]
    for h in analysis.handlers
        in_show = any(r -> h.target_hk >= r[1] && h.target_hk <= r[2], show_hk_ranges)
        in_show || push!(needed_hks, h.target_hk)
    end
    for ib in analysis.input_bindings
        haskey(sig_idx, ib.signal_id) && push!(needed_hks, ib.target_hk)
    end
    needed_hks_vec = sort(collect(needed_hks))

    # ─── Props validation & name-bound signal matching ───
    length(prop_names) == length(prop_types) ||
        error("island $component_name has inconsistent prop metadata")
    local_signals = Tuple{Int, AnalyzedSignal}[
        (i - 1, sig)
        for (i, sig) in enumerate(analysis.signals)
        if sig.shared_name === nothing
    ]
    ast_prop_ord = _ast_prop_to_signal_ordinal(island_body, prop_names)
    prop_to_sig_idx = Dict{Symbol, Int}()
    for p_i in eachindex(prop_names)
        pname = prop_names[p_i]
        ptype = prop_types[p_i]
        ptype <: AbstractVector && continue
        ord = get(ast_prop_ord, pname, nothing)
        if ord !== nothing && 1 <= ord <= length(local_signals)
            sidx, sig = local_signals[ord]
            sig_kind = _signal_wasm_kind(sig)
            sig_kind == :vec_ref && continue
            if sig.type === ptype || sig.type <: ptype || (ptype !== Any && _type_wasm_kind(ptype) == sig_kind)
                prop_to_sig_idx[pname] = sidx
            end
        end
    end
    # Fallback for non-macro islands without AST metadata: match only if every
    # scalar prop aligns unambiguously by order and type.
    if isempty(prop_to_sig_idx) &&
            !isempty(prop_names) &&
            island_body === nothing &&
            length(local_signals) >= length(prop_names) &&
            all(i -> local_signals[i][2].type === prop_types[i], eachindex(prop_names))
        for p_i in eachindex(prop_names)
            prop_types[p_i] <: AbstractVector && continue
            prop_to_sig_idx[prop_names[p_i]] = local_signals[p_i][1]
        end
    end

    # ─── Determine which signals need boundary exports ───
    init_signal_indices = Set{Int}(values(prop_to_sig_idx))
    set_signal_indices = Set{Int}()
    shared_signal_indices = Set{Int}()
    for (i, sig) in enumerate(analysis.signals)
        idx = i - 1
        if sig.shared_name !== nothing
            push!(shared_signal_indices, idx)
            if occursin("dark", string(sig.shared_name))
                push!(init_signal_indices, idx)
            end
        end
    end
    for ib in analysis.input_bindings
        idx = get(sig_idx, ib.signal_id, nothing)
        idx !== nothing && push!(set_signal_indices, idx)
    end
    for mb in analysis.modal_bindings
        idx = get(sig_idx, mb.signal_id, nothing)
        idx !== nothing && push!(set_signal_indices, idx)
    end
    has_shared_signals = !isempty(shared_signal_indices)

    # ─── Pre-analyze memos, For nodes, handlers, effects, mounts ───
    memo_by_idx = Dict{Int, AnalyzedMemo}(m.idx => m for m in analysis.memos)
    memo_ret_types = Dict{Int, Any}(m.idx => _memo_return_type(m) for m in analysis.memos)

    # Compile render plans for For() nodes (keyed WasmGC reconciler vs legacy innerHTML)
    keyed_for_plans = Dict{Int, KeyedForPlan}()
    for_compiled = Dict{Int, NamedTuple}()
    for f in analysis.for_nodes
        src_vec_type = if f.items_type == :memo
            get(memo_ret_types, f.memo_idx, nothing)
        elseif f.items_type == :signal
            idx = get(sig_idx, f.signal_id, nothing)
            idx !== nothing ? analysis.signals[idx + 1].type : nothing
        else
            nothing
        end

        if f.key_fn !== nothing &&
                src_vec_type !== nothing &&
                src_vec_type <: AbstractVector
            et = eltype(src_vec_type)
            if isconcretetype(et)
                kplan = _analyze_keyed_for(f, et, analysis.getter_map)
                if kplan !== nothing
                    keyed_for_plans[f.id] = kplan
                    continue
                end
            end
        end

        render_result = _compile_for_render(f.render_fn, f.id)
        elem_kind = src_vec_type === Vector{String} ?
            :str :
            src_vec_type === Vector{Int64} ?
                :i64 :
                src_vec_type === Vector{Float64} ? :f64 : nothing
        for_compiled[f.id] = (
            for_node = f,
            render_js = render_result.render_js,
            elem_kind = elem_kind,
        )
    end
    has_keyed_for = !isempty(keyed_for_plans)

    # Pre-scan handlers for js() calls (using typed WasmGC boundary params, matching effects)
    handler_js = Dict{Int, Vector{NamedTuple}}()
    for h in analysis.handlers
        _, js_strings, all_arg_refs, _ = _extract_js_calls(
            h.handler,
            analysis,
            sig_idx,
            memo_ret_types;
            use_params = true,
        )
        if !isempty(js_strings)
            param_names = ["_p$(j - 1)" for j in eachindex(all_arg_refs)]
            handler_js[h.id] = NamedTuple[(
                name = "js_h$(h.id)",
                params_str = join(param_names, ","),
                js_code = join(js_strings, ";"),
                arg_refs = all_arg_refs,
            )]
        end
    end

    # Pre-scan effects for js() calls
    effect_js_plans = Dict{Int, Vector{NamedTuple}}()
    for eff in analysis.effects
        _, js_strings, _, call_plans = _extract_js_calls(
            eff.fn,
            analysis,
            sig_idx,
            memo_ret_types;
            use_params = true,
        )
        if !isempty(call_plans)
            calls = NamedTuple[]
            p_offset = 0
            for (cno, plan) in enumerate(call_plans)
                param_names = ["_p$(p_offset + j - 1)" for j in eachindex(plan.arg_refs)]
                p_offset += length(plan.arg_refs)
                push!(
                    calls,
                    (
                        name = "eff_$(eff.id)_$(cno)",
                        params_str = join(param_names, ","),
                        js_code = plan.js_code,
                        arg_refs = plan.arg_refs,
                    ),
                )
            end
            effect_js_plans[eff.id] = calls
        end
    end

    # Pre-scan mount effects for pure-JS vs Julia mounts
    mount_js = Dict{Int, String}()
    julia_mounts = NamedTuple{(:id, :fn), Tuple{Int, Function}}[]
    for mt in analysis.mount_effects
        _, js_strings, _, _ = _extract_js_calls(mt.fn, analysis, sig_idx, memo_ret_types)
        if !isempty(js_strings)
            mount_js[mt.id] = join(js_strings, ";") * ";"
        else
            push!(julia_mounts, mt)
        end
    end

    # Pre-scan on_cleanup callbacks for pure-JS, js()-with-args, or pure-Julia cleanups
    cleanup_js = Dict{Int, String}()
    cleanup_js_plans = Dict{Int, Vector{NamedTuple}}()
    julia_cleanups = NamedTuple{(:id, :fn), Tuple{Int, Function}}[]
    for cl in analysis.cleanups
        _, js_strings, all_arg_refs, call_plans = _extract_js_calls(
            cl.fn,
            analysis,
            sig_idx,
            memo_ret_types;
            use_params = true,
        )
        has_setter = any(
            fn -> getfield(cl.fn, fn) isa SignalSetter || getfield(cl.fn, fn) isa TransformSignalSetter,
            fieldnames(typeof(cl.fn)),
        )
        if !isempty(call_plans) && !has_setter && isempty(all_arg_refs)
            cleanup_js[cl.id] = join(js_strings, ";") * ";"
        elseif !isempty(call_plans)
            calls = NamedTuple[]
            p_offset = 0
            for (cno, plan) in enumerate(call_plans)
                param_names = ["_p$(p_offset + j - 1)" for j in eachindex(plan.arg_refs)]
                p_offset += length(plan.arg_refs)
                push!(
                    calls,
                    (
                        name = "cl_$(cl.id)_$(cno)",
                        params_str = join(param_names, ","),
                        js_code = plan.js_code,
                        arg_refs = plan.arg_refs,
                    ),
                )
            end
            cleanup_js_plans[cl.id] = calls
            push!(julia_cleanups, cl)
        else
            push!(julia_cleanups, cl)
        end
    end

    # Active Show nodes
    active_shows = AnalyzedShow[
        sn
        for sn in analysis.show_nodes
        if haskey(sig_idx, sn.signal_id) || sn.condition_fn !== nothing
    ]
    active_show_hks = Int[sn.target_hk for sn in active_shows]

    # ─── Pre-count effects so Phase 1 sizes the subscriber/pending bitset ───
    expected_n_effects = 0
    for b in analysis.bindings
        haskey(sig_idx, b.signal_id) && (expected_n_effects += 1)
    end
    for mb in analysis.memo_bindings
        haskey(memo_by_idx, mb.memo_idx) && (expected_n_effects += 1)
    end
    for bb in analysis.bool_bindings
        haskey(sig_idx, bb.signal_id) && (expected_n_effects += 1)
    end
    for mb in analysis.modal_bindings
        haskey(sig_idx, mb.signal_id) && (expected_n_effects += 1)
    end
    for plan in values(keyed_for_plans)
        expected_n_effects += 1
        if plan.selector !== nothing && haskey(sig_idx, plan.selector.signal_id)
            expected_n_effects += 1
        end
    end
    for fc in values(for_compiled)
        fc.elem_kind !== nothing && (expected_n_effects += 1)
    end
    expected_n_effects += length(active_shows)
    expected_n_effects += length(analysis.effects)
    n_effect_words = max(1, cld(expected_n_effects, 64))

    # ─── Memo caching metadata (transitive signal deps & storage types) ───
    memo_specs = NamedTuple{
        (:idx, :storage_type, :init_val, :dep_sigs),
        Tuple{Int, DataType, Any, Vector{Int}},
    }[]
    memo_spec_by_idx = Dict{
        Int,
        NamedTuple{
            (:idx, :storage_type, :init_val, :dep_sigs),
            Tuple{Int, DataType, Any, Vector{Int}},
        },
    }()
    sig_to_memos = Dict{Int, Vector{Int}}()
    for m in analysis.memos
        ret_t = get(memo_ret_types, m.idx, Any)
        dep_sigs = _discover_memo_signal_indices(m.fn, analysis, sig_idx, memo_by_idx)
        ok, init_val = _memo_cache_init_value(ret_t, m.initial_value)
        if ok && !isempty(dep_sigs)
            spec = (
                idx = m.idx,
                storage_type = ret_t::DataType,
                init_val = init_val,
                dep_sigs = dep_sigs,
            )
            push!(memo_specs, spec)
            memo_spec_by_idx[m.idx] = spec
            for sidx in dep_sigs
                push!(get!(sig_to_memos, sidx, Int[]), m.idx)
            end
        end
    end

    # ─── Phase 1: Build temporary Julia island module with state & accessors ───
    setter_by_id = Dict{UInt64, Any}(sid => setter for (setter, sid) in analysis.setter_map)
    island_mod = Module(gensym(:_TherapyIsland))
    Core.eval(
        island_mod,
        quote
            const _WT = $(WT)
            const _Therapy = $(@__MODULE__)
            $(_emit_truthiness_helpers_expr())
            $(
                _emit_reactive_state_expr(
                    analysis.signals,
                    active_show_hks,
                    setter_by_id;
                    n_effect_words = n_effect_words,
                    memo_specs = memo_specs,
                    sig_to_memos = sig_to_memos,
                )
            )
        end,
    )

    # Declare Memo getter structs and _WasmBatch handle in Phase 1 so closures can capture them during rebinding
    phase1_structs = Expr[:(struct _WasmBatch end)]
    for m in analysis.memos
        push!(phase1_structs, :(struct $(Symbol("_MGetter$(m.idx)")) end))
    end
    Core.eval(island_mod, Expr(:block, phase1_structs...))

    # ─── Build replacement table for closure rebinding ───
    # Use Core.eval inside island_mod so singleton construction happens in the
    # fresh world age (Julia 1.12 strict world-age semantics).
    repl = IdDict{Any, Any}()
    repl[_WasmBatchHandle()] = Core.eval(island_mod, :(_WasmBatch()))
    for (getter, sid) in analysis.getter_map
        idx = get(sig_idx, sid, nothing)
        idx !== nothing &&
            (repl[getter] = Core.eval(island_mod, :($(Symbol("_G$(idx)"))())))
    end
    for (setter, sid) in analysis.setter_map
        idx = get(sig_idx, sid, nothing)
        idx !== nothing &&
            (repl[setter] = Core.eval(island_mod, :($(Symbol("_S$(idx)"))())))
    end
    for (mgetter, midx) in analysis.memo_getter_map
        repl[mgetter] = Core.eval(island_mod, :($(Symbol("_MGetter$(midx)"))()))
    end

    rebind_cache = IdDict{Any, Any}()

    # ─── Phase 2: Emit memos, effects, reactive runtime, handlers, exports, _init ───
    phase2_exprs = Expr[]
    effect_fn_names = Symbol[]
    keep_export_calls = Expr[]

    # 2a. Memos (with _STATE.mdirty_m caching so diamond graphs evaluate once per update)
    for m in analysis.memos
        rebound_fn = _rebind_value(m.fn, repl, rebind_cache)
        fn_const = Symbol("_MEMO_FN_$(m.idx)")
        memo_fn = Symbol("_memo_$(m.idx)")
        mgetter_t = Symbol("_MGetter$(m.idx)")
        spec = get(memo_spec_by_idx, m.idx, nothing)
        if spec !== nothing
            mval_field = Symbol("mval_$(m.idx)")
            mdirty_field = Symbol("mdirty_$(m.idx)")
            T_m = spec.storage_type
            track_stmts = Expr[:($(Symbol("_track_$(sidx)"))()) for sidx in spec.dep_sigs]
            push!(
                phase2_exprs,
                quote
                    const $fn_const = $rebound_fn
                    @noinline function $memo_fn()::$T_m
                        if _STATE.$mdirty_field
                            v = convert($T_m, $fn_const())
                            _STATE.$mval_field = v
                            _STATE.$mdirty_field = false
                            return v
                        else
                            $(track_stmts...)
                            return _STATE.$mval_field
                        end
                    end
                    @inline (::$mgetter_t)() = $memo_fn()
                end,
            )
        else
            push!(
                phase2_exprs,
                quote
                    const $fn_const = $rebound_fn
                    @noinline function $memo_fn()
                        return $fn_const()
                    end
                    @inline (::$mgetter_t)() = $memo_fn()
                end,
            )
        end
    end

    # 2b. Signal DOM binding effects
    for (k, b) in enumerate(analysis.bindings)
        idx = get(sig_idx, b.signal_id, nothing)
        idx === nothing && continue
        kind = _signal_wasm_kind(analysis.signals[idx + 1])
        setter_sym = _dom_setter_symbol(b.attribute, kind)
        eff_sym = Symbol("_eff_bind_$(k)")
        g_type = Symbol("_G$(idx)")
        arg_expr = _dom_arg_expr(:($g_type()()), kind)
        if setter_sym !== nothing
            push!(
                phase2_exprs,
                quote
                    @noinline function $eff_sym()::Nothing
                        _Therapy.$setter_sym(Int32($(b.target_hk)), $arg_expr)
                        return nothing
                    end
                end,
            )
        elseif b.attribute !== nothing && kind == :string_ref
            attr_str = replace(string(b.attribute), "_" => "-")
            push!(
                phase2_exprs,
                quote
                    @noinline function $eff_sym()::Nothing
                        _Therapy._wasm_dom_set_attr_str(
                            Int32($(b.target_hk)),
                            _WT.to_js_string($attr_str),
                            $arg_expr,
                        )
                        return nothing
                    end
                end,
            )
        elseif b.attribute !== nothing && kind == :i32
            attr_str = replace(string(b.attribute), "_" => "-")
            push!(
                phase2_exprs,
                quote
                    @noinline function $eff_sym()::Nothing
                        bv = _to_vis($g_type()()) != Int32(0) ? "true" : "false"
                        _Therapy._wasm_dom_set_attr_str(
                            Int32($(b.target_hk)),
                            _WT.to_js_string($attr_str),
                            _WT.to_js_string(bv),
                        )
                        return nothing
                    end
                end,
            )
        else
            error(
                "unsupported DOM binding at hk=$(b.target_hk): signal $(idx), attribute $(b.attribute)",
            )
        end
        push!(effect_fn_names, eff_sym)
    end

    # 2c. Memo DOM text & attribute binding effects
    for (k, mb) in enumerate(analysis.memo_bindings)
        haskey(memo_by_idx, mb.memo_idx) || continue
        ret_t = get(memo_ret_types, mb.memo_idx, Int64)
        kind = _type_wasm_kind(ret_t)
        setter_sym = _dom_setter_symbol(mb.attribute, kind)
        eff_sym = Symbol("_eff_mb_$(k)")
        memo_fn = Symbol("_memo_$(mb.memo_idx)")
        arg_expr = _dom_arg_expr(:($memo_fn()), kind)
        if setter_sym !== nothing
            push!(
                phase2_exprs,
                quote
                    @noinline function $eff_sym()::Nothing
                        _Therapy.$setter_sym(Int32($(mb.target_hk)), $arg_expr)
                        return nothing
                    end
                end,
            )
        elseif mb.attribute !== nothing && kind == :string_ref
            attr_str = replace(string(mb.attribute), "_" => "-")
            push!(
                phase2_exprs,
                quote
                    @noinline function $eff_sym()::Nothing
                        _Therapy._wasm_dom_set_attr_str(
                            Int32($(mb.target_hk)),
                            _WT.to_js_string($attr_str),
                            $arg_expr,
                        )
                        return nothing
                    end
                end,
            )
        elseif mb.attribute !== nothing && kind == :i32
            attr_str = replace(string(mb.attribute), "_" => "-")
            push!(
                phase2_exprs,
                quote
                    @noinline function $eff_sym()::Nothing
                        bv = _to_vis($memo_fn()) != Int32(0) ? "true" : "false"
                        _Therapy._wasm_dom_set_attr_str(
                            Int32($(mb.target_hk)),
                            _WT.to_js_string($attr_str),
                            _WT.to_js_string(bv),
                        )
                        return nothing
                    end
                end,
            )
        else
            error(
                "unsupported memo DOM binding at hk=$(mb.target_hk): memo $(mb.memo_idx) returning $(ret_t), attribute $(mb.attribute)",
            )
        end
        push!(effect_fn_names, eff_sym)
    end

    # 2d. BindBool attribute effects
    for (k, bb) in enumerate(analysis.bool_bindings)
        idx = get(sig_idx, bb.signal_id, nothing)
        idx === nothing && continue
        eff_sym = Symbol("_eff_bb_$(k)")
        g_type = Symbol("_G$(idx)")
        attr_str = replace(string(bb.attribute), "_" => "-")
        push!(
            phase2_exprs,
            quote
                @noinline function $eff_sym()::Nothing
                    v = _to_vis($g_type()()) != Int32(0) ? $(bb.on_value) : $(bb.off_value)
                    _Therapy._wasm_dom_set_attr_str(
                        Int32($(bb.target_hk)),
                        _WT.to_js_string($attr_str),
                        _WT.to_js_string(v),
                    )
                    return nothing
                end
            end,
        )
        push!(effect_fn_names, eff_sym)
    end

    # 2d-b. BindModal native <dialog> effects
    for (k, mb) in enumerate(analysis.modal_bindings)
        idx = get(sig_idx, mb.signal_id, nothing)
        idx === nothing && continue
        eff_sym = Symbol("_eff_modal_$(k)")
        g_type = Symbol("_G$(idx)")
        push!(
            phase2_exprs,
            quote
                @noinline function $eff_sym()::Nothing
                    _Therapy._wasm_dom_set_dialog_open(
                        Int32($(mb.target_hk)),
                        _to_vis($g_type()()),
                    )
                    return nothing
                end
            end,
        )
        push!(effect_fn_names, eff_sym)
    end

    # 2e. For() list effects (keyed WasmGC reconciler + legacy innerHTML)
    if has_keyed_for
        push!(phase2_exprs, _emit_keyed_for_shared_helpers_expr())
        for_by_id = Dict{Int, AnalyzedFor}(f.id => f for f in analysis.for_nodes)
        for fid in sort(collect(keys(keyed_for_plans)))
            plan = keyed_for_plans[fid]
            f = for_by_id[fid]
            items_expr = if f.items_type == :memo
                :($(Symbol("_memo_$(f.memo_idx)"))())
            else
                idx = sig_idx[f.signal_id]
                :($(Symbol("_G$(idx)"))()())
            end
            push!(
                phase2_exprs,
                _emit_keyed_for_reconciler_expr(plan, items_expr, batch_for),
            )
            push!(effect_fn_names, Symbol("_eff_for_$(fid)"))

            if plan.selector !== nothing
                sel_sidx = get(sig_idx, plan.selector.signal_id, nothing)
                if sel_sidx !== nothing
                    sel_eff = Symbol("_eff_for_sel_$(fid)")
                    g_sel = Symbol("_G$(sel_sidx)")
                    st_sym = Symbol("_KFOR_STATE_$(fid)")
                    push!(
                        phase2_exprs,
                        quote
                            @noinline function $sel_eff()::Nothing
                                cur = Int64($g_sel()())
                                st = $st_sym
                                prev = st.sel_prev
                                if !st.sel_has_prev || cur != prev
                                    had_prev = st.sel_has_prev
                                    st.sel_prev = cur
                                    st.sel_has_prev = true
                                    if had_prev
                                        old_dom = _kmap_get(st.key_to_dom, prev)
                                        if old_dom >= Int32(0)
                                            _Therapy._wasm_kfor_set_class(
                                                Int32($fid),
                                                old_dom,
                                                Int32(0),
                                            )
                                        end
                                    end
                                    new_dom = _kmap_get(st.key_to_dom, cur)
                                    if new_dom >= Int32(0)
                                        _Therapy._wasm_kfor_set_class(
                                            Int32($fid),
                                            new_dom,
                                            Int32(1),
                                        )
                                    end
                                end
                                return nothing
                            end
                        end,
                    )
                    push!(effect_fn_names, sel_eff)
                end
            end
        end
    end

    has_active_for = false
    for (fid, fc) in sort(collect(for_compiled))
        f = fc.for_node
        ek = fc.elem_kind
        if ek === nothing
            if f.items_type == :memo
                @warn "For() node $(fid): memo does not return Vector{String}, Vector{Int64}, or Vector{Float64} — cannot reconcile" memo_idx = f.memo_idx
            elseif f.items_type == :signal
                @warn "For() with unsupported signal source — cannot reconcile" for_id = fid
            else
                @warn "For() node $(fid): static items — no reconciliation needed" for_id = fid
            end
            continue
        end
        has_active_for = true
        eff_sym = Symbol("_eff_for_$(fid)")
        items_expr = if f.items_type == :memo
            :($(Symbol("_memo_$(f.memo_idx)"))())
        else
            idx = sig_idx[f.signal_id]
            :($(Symbol("_G$(idx)"))()())
        end
        push_item_expr = if ek == :str
            :(
                _Therapy._wasm_for_item_str(
                    Int32($fid),
                    _WT.to_js_string(items[i]),
                    Int32(i),
                )
            )
        elseif ek == :i64
            :(_Therapy._wasm_for_item_i64(Int32($fid), Int64(items[i]), Int32(i)))
        else
            :(_Therapy._wasm_for_item_f64(Int32($fid), Float64(items[i]), Int32(i)))
        end
        push!(
            phase2_exprs,
            quote
                @noinline function $eff_sym()::Nothing
                    items = $items_expr
                    _Therapy._wasm_for_begin(Int32($fid))
                    n = length(items)
                    i = 1
                    while i <= n
                        $push_item_expr
                        i += 1
                    end
                    _Therapy._wasm_for_commit(Int32($fid), Int32($(f.target_hk)))
                    return nothing
                end
            end,
        )
        push!(effect_fn_names, eff_sym)
    end

    # 2f. Show() conditional effects
    for sn in active_shows
        shk = sn.target_hk
        has_fallback = sn.fallback_hk > 0
        eff_sym = Symbol("_eff_show_$(shk)")
        prev_field = Symbol("show_prev_$(shk)")
        cond_expr = if sn.condition_fn !== nothing
            rebound_cond = _rebind_value(sn.condition_fn, repl, rebind_cache)
            cond_const = Symbol("_SHOW_COND_$(shk)")
            push!(phase2_exprs, :(const $cond_const = $rebound_cond))
            :(_to_vis($cond_const()))
        else
            idx = sig_idx[sn.signal_id]
            g_type = Symbol("_G$(idx)")
            :(_to_vis($g_type()()))
        end
        swap_expr = if has_fallback
            :(_Therapy._wasm_dom_show_swap_fb(Int32($shk), Int32($(sn.fallback_hk)), vis))
        else
            :(_Therapy._wasm_dom_show_swap(Int32($shk), vis))
        end
        push!(
            phase2_exprs,
            quote
                @noinline function $eff_sym()::Nothing
                    vis = $cond_expr
                    if vis == _STATE.$prev_field
                        return nothing
                    end
                    _STATE.$prev_field = vis
                    $swap_expr
                    return nothing
                end
            end,
        )
        push!(effect_fn_names, eff_sym)
    end

    # 2g. User create_effect() effects
    for eff in analysis.effects
        eff_sym = Symbol("_eff_user_$(eff.id)")
        js_calls = get(effect_js_plans, eff.id, nothing)
        if js_calls !== nothing
            call_stmts = Expr[]
            for call in js_calls
                arg_types = Any[]
                arg_exprs = Any[]
                for (ref_kind, ref_idx, wasm_kind) in call.arg_refs
                    push!(arg_types, _ccall_boundary_type(wasm_kind))
                    val_expr = if ref_kind == :signal
                        :($(Symbol("_G$(ref_idx)"))()())
                    else
                        :($(Symbol("_memo_$(ref_idx)"))())
                    end
                    push!(arg_exprs, _dom_arg_expr(val_expr, wasm_kind))
                end
                ccall_expr = Expr(
                    :call,
                    :ccall,
                    Expr(:tuple, QuoteNode(Symbol(call.name)), "eff_js"),
                    :Cvoid,
                    Expr(:tuple, arg_types...),
                    arg_exprs...,
                )
                push!(call_stmts, ccall_expr)
            end
            push!(
                phase2_exprs,
                quote
                    @noinline function $eff_sym()::Nothing
                        $(call_stmts...)
                        return nothing
                    end
                end,
            )
        else
            rebound_eff = _rebind_value(eff.fn, repl, rebind_cache)
            fn_const = Symbol("_EFF_FN_$(eff.id)")
            push!(
                phase2_exprs,
                quote
                    const $fn_const = $rebound_eff
                    @noinline function $eff_sym()::Nothing
                        $fn_const()
                        return nothing
                    end
                end,
            )
        end
        push!(effect_fn_names, eff_sym)
    end

    # 2h. Reactive flush & batch runtime
    push!(
        phase2_exprs,
        _emit_reactive_flush_expr(effect_fn_names; n_effect_words = n_effect_words),
    )
    push!(
        phase2_exprs,
        quote
            @inline function (::_WasmBatch)(fn::F) where {F}
                _batch_start()
                try
                    return fn()
                finally
                    _batch_end()
                end
            end
        end,
    )

    # 2i. Event handler exports (_hw$(h.id))
    for h in analysis.handlers
        rebound_h = _rebind_value(h.handler, repl, rebind_cache)
        h_const = Symbol("_H_FN_$(h.id)")
        hw_sym = Symbol("_hw$(h.id)")
        hw_name = "_hw$(h.id)"
        js_call_stmts = Expr[]
        if haskey(handler_js, h.id)
            for call in handler_js[h.id]
                arg_types = Any[]
                arg_exprs = Any[]
                for (ref_kind, ref_idx, wasm_kind) in call.arg_refs
                    push!(arg_types, _ccall_boundary_type(wasm_kind))
                    val_expr = if ref_kind == :signal
                        :($(Symbol("_G$(ref_idx)"))()())
                    else
                        :($(Symbol("_memo_$(ref_idx)"))())
                    end
                    push!(arg_exprs, _dom_arg_expr(val_expr, wasm_kind))
                end
                push!(
                    js_call_stmts,
                    Expr(
                        :call,
                        :ccall,
                        Expr(:tuple, QuoteNode(Symbol(call.name)), "js"),
                        :Cvoid,
                        Expr(:tuple, arg_types...),
                        arg_exprs...,
                    ),
                )
            end
        end
        if isempty(js_call_stmts)
            push!(
                phase2_exprs,
                quote
                    const $h_const = $rebound_h
                    Base.@ccallable $hw_name function $hw_sym()::Nothing
                        @noinline
                        _batch_start()
                        $h_const()
                        _batch_end()
                        return nothing
                    end
                end,
            )
        else
            push!(
                phase2_exprs,
                quote
                    const $h_const = $rebound_h
                    Base.@ccallable $hw_name function $hw_sym()::Nothing
                        @noinline
                        _batch_start()
                        _Therapy._JS_INTEROP_SINK[] = 0
                        $h_const()
                        if _Therapy._JS_INTEROP_SINK[] != 0
                            $(js_call_stmts...)
                        end
                        _batch_end()
                        return nothing
                    end
                end,
            )
        end
        push!(keep_export_calls, :($hw_sym()))
    end

    # 2i-b. Keyed For() delegated item handler exports (_kfh_$(fid)_$(hidx)(key::Int64))
    if has_keyed_for
        for fid in sort(collect(keys(keyed_for_plans)))
            plan = keyed_for_plans[fid]
            E = plan.elem_type
            key_ft = hasfield(E, plan.key_field) ? fieldtype(E, plan.key_field) : Int64
            st_sym = Symbol("_KFOR_STATE_$(fid)")
            for kh in plan.handlers
                T = typeof(kh.closure)
                fnames = fieldnames(T)
                field_cap_map = Dict{Int, Symbol}(
                    fi => fn
                    for (fi, fn) in kh.field_captures
                )
                needs_item = !isempty(kh.item_capture_indices) ||
                    !isempty(kh.field_captures) ||
                    !(key_ft <: Integer)
                cap_exprs = Any[]
                new_field_types = Type[]
                for (fi, fname) in enumerate(fnames)
                    if fi in kh.key_field_indices
                        if key_ft <: Integer
                            push!(cap_exprs, key_ft === Int64 ? :key : :(convert($key_ft, key)))
                        else
                            push!(cap_exprs, :(getfield(item, $(QuoteNode(plan.key_field)))))
                        end
                        push!(new_field_types, key_ft)
                    elseif fi in kh.item_capture_indices
                        push!(cap_exprs, :item)
                        push!(new_field_types, E)
                    elseif haskey(field_cap_map, fi)
                        fref = field_cap_map[fi]
                        push!(cap_exprs, :(getfield(item, $(QuoteNode(fref)))))
                        push!(new_field_types, fieldtype(E, fref))
                    else
                        ov = getfield(kh.closure, fname)
                        nv = _rebind_value(ov, repl, rebind_cache)
                        csym = Symbol("_KFH_CAP_$(fid)_$(kh.handler_idx)_$(fi)")
                        push!(phase2_exprs, :(const $csym = $nv))
                        push!(cap_exprs, csym)
                        push!(new_field_types, typeof(nv))
                    end
                end
                W = T.name.wrapper
                Tnew = if W isa UnionAll
                    tvars = TypeVar[]
                    cur = W
                    while cur isa UnionAll
                        push!(tvars, cur.var)
                        cur = cur.body
                    end
                    body = Base.unwrap_unionall(W)
                    tvar_map = IdDict{TypeVar, Any}()
                    for (fi, ft) in enumerate(fieldtypes(body))
                        if ft isa TypeVar
                            tvar_map[ft] = new_field_types[fi]
                        end
                    end
                    params = Any[
                        get(tvar_map, tv, T.parameters[j])
                        for (j, tv) in enumerate(tvars)
                    ]
                    Core.apply_type(W, params...)
                else
                    T
                end
                kfh_sym = Symbol("_kfh_$(fid)_$(kh.handler_idx)")
                kfh_name = "_kfh_$(fid)_$(kh.handler_idx)"
                lookup_stmt = if needs_item
                    quote
                        st = $st_sym
                        keys_v = st.keys
                        items_v = st.items
                        found_idx = 0
                        k_i = 1
                        k_n = length(keys_v)
                        while k_i <= k_n
                            if keys_v[k_i] == key
                                found_idx = k_i
                                break
                            end
                            k_i += 1
                        end
                        if found_idx == 0
                            return nothing
                        end
                        item = items_v[found_idx]
                    end
                else
                    :(nothing)
                end
                push!(
                    phase2_exprs,
                    quote
                        Base.@ccallable $kfh_name function $kfh_sym(key::Int64)::Nothing
                            @noinline
                            $lookup_stmt
                            _batch_start()
                            _Therapy._construct_rebound($Tnew, $(cap_exprs...))()
                            _batch_end()
                            return nothing
                        end
                    end,
                )
                push!(keep_export_calls, :($kfh_sym(Int64(0))))
            end
        end
    end

    # 2j. Pure-Julia on_mount exports (_mount_$(mt.id))
    for mt in julia_mounts
        rebound_mt = _rebind_value(mt.fn, repl, rebind_cache)
        mt_const = Symbol("_MOUNT_FN_$(mt.id)")
        mt_sym = Symbol("_mount_$(mt.id)")
        mt_name = "_mount_$(mt.id)"
        push!(
            phase2_exprs,
            quote
                const $mt_const = $rebound_mt
                Base.@ccallable $mt_name function $mt_sym()::Nothing
                    @noinline
                    _batch_start()
                    $mt_const()
                    _batch_end()
                    return nothing
                end
            end,
        )
        push!(keep_export_calls, :($mt_sym()))
    end

    # 2j-b. on_cleanup exports (_cleanup_$(cl.id))
    for cl in julia_cleanups
        rebound_cl = _rebind_value(cl.fn, repl, rebind_cache)
        cl_const = Symbol("_CLEANUP_FN_$(cl.id)")
        cl_sym = Symbol("_cleanup_$(cl.id)")
        cl_name = "_cleanup_$(cl.id)"
        cl_call_stmts = Expr[]
        cl_plans = get(cleanup_js_plans, cl.id, nothing)
        if cl_plans !== nothing
            for call in cl_plans
                arg_types = Any[]
                arg_exprs = Any[]
                for (ref_kind, ref_idx, wasm_kind) in call.arg_refs
                    push!(arg_types, _ccall_boundary_type(wasm_kind))
                    val_expr = if ref_kind == :signal
                        :($(Symbol("_G$(ref_idx)"))()())
                    else
                        :($(Symbol("_memo_$(ref_idx)"))())
                    end
                    push!(arg_exprs, _dom_arg_expr(val_expr, wasm_kind))
                end
                push!(
                    cl_call_stmts,
                    Expr(
                        :call,
                        :ccall,
                        Expr(:tuple, QuoteNode(Symbol(call.name)), "eff_js"),
                        :Cvoid,
                        Expr(:tuple, arg_types...),
                        arg_exprs...,
                    ),
                )
            end
        end
        push!(
            phase2_exprs,
            quote
                const $cl_const = $rebound_cl
                Base.@ccallable $cl_name function $cl_sym()::Nothing
                    @noinline
                    _batch_start()
                    $cl_const()
                    $(cl_call_stmts...)
                    _batch_end()
                    return nothing
                end
            end,
        )
        push!(keep_export_calls, :($cl_sym()))
    end

    # 2k. Signal boundary exports (_init_sN, _set_sN, _set_sN_ext, _get_sN)
    for (i, sig) in enumerate(analysis.signals)
        idx = i - 1
        kind = _signal_wasm_kind(sig)
        T = _signal_storage_type(sig)
        sfield = Symbol("s_$(idx)")
        notify_fn = Symbol("_notify_$(idx)")
        s_type = Symbol("_S$(idx)")
        dep_memos = get(sig_to_memos, idx, Int[])
        dirty_memo_stmts = Expr[
            :(_STATE.$(Symbol("mdirty_$(midx)")) = true)
            for midx in dep_memos
        ]

        if idx in init_signal_indices
            init_sym = Symbol("_init_s$(idx)")
            init_name = "_init_s$(idx)"
            if kind == :string_ref
                push!(
                    phase2_exprs,
                    quote
                        Base.@ccallable $init_name function $init_sym()::Nothing
                            @noinline
                            _STATE.$sfield = _WT.from_js_string(
                                _Therapy._wasm_dom_take_str(),
                            )
                            $(dirty_memo_stmts...)
                            return nothing
                        end
                    end,
                )
                push!(keep_export_calls, :($init_sym()))
            elseif kind == :f64
                push!(
                    phase2_exprs,
                    quote
                        Base.@ccallable $init_name function $init_sym(v::Float64)::Nothing
                            @noinline
                            _STATE.$sfield = v
                            $(dirty_memo_stmts...)
                            return nothing
                        end
                    end,
                )
                push!(keep_export_calls, :($init_sym(0.0)))
            elseif kind == :i32
                push!(
                    phase2_exprs,
                    quote
                        Base.@ccallable $init_name function $init_sym(v::Int32)::Nothing
                            @noinline
                            _STATE.$sfield = $(
                                T === Bool ? :(v != Int32(0)) : :(convert($T, v))
                            )
                            $(dirty_memo_stmts...)
                            return nothing
                        end
                    end,
                )
                push!(keep_export_calls, :($init_sym(Int32(0))))
            else
                push!(
                    phase2_exprs,
                    quote
                        Base.@ccallable $init_name function $init_sym(v::Int64)::Nothing
                            @noinline
                            _STATE.$sfield = convert($T, v)
                            $(dirty_memo_stmts...)
                            return nothing
                        end
                    end,
                )
                push!(keep_export_calls, :($init_sym(Int64(0))))
            end
        end

        if idx in set_signal_indices
            set_sym = Symbol("_set_s$(idx)")
            set_name = "_set_s$(idx)"
            if kind == :string_ref
                push!(
                    phase2_exprs,
                    quote
                        Base.@ccallable $set_name function $set_sym()::Nothing
                            @noinline
                            $s_type()(_WT.from_js_string(_Therapy._wasm_dom_take_str()))
                            return nothing
                        end
                    end,
                )
                push!(keep_export_calls, :($set_sym()))
            elseif kind == :f64
                push!(
                    phase2_exprs,
                    quote
                        Base.@ccallable $set_name function $set_sym(v::Float64)::Nothing
                            @noinline
                            $s_type()(v)
                            return nothing
                        end
                    end,
                )
                push!(keep_export_calls, :($set_sym(0.0)))
            elseif kind == :i32
                push!(
                    phase2_exprs,
                    quote
                        Base.@ccallable $set_name function $set_sym(v::Int32)::Nothing
                            @noinline
                            $s_type()($(T === Bool ? :(v != Int32(0)) : :(convert($T, v))))
                            return nothing
                        end
                    end,
                )
                push!(keep_export_calls, :($set_sym(Int32(0))))
            else
                push!(
                    phase2_exprs,
                    quote
                        Base.@ccallable $set_name function $set_sym(v::Int64)::Nothing
                            @noinline
                            $s_type()(convert($T, v))
                            return nothing
                        end
                    end,
                )
                push!(keep_export_calls, :($set_sym(Int64(0))))
            end
        end

        if idx in shared_signal_indices
            ext_sym = Symbol("_set_s$(idx)_ext")
            ext_name = "_set_s$(idx)_ext"
            get_sym = Symbol("_get_s$(idx)")
            get_name = "_get_s$(idx)"
            if kind == :string_ref
                push!(
                    phase2_exprs,
                    quote
                        Base.@ccallable $ext_name function $ext_sym()::Nothing
                            @noinline
                            nv = _WT.from_js_string(_Therapy._wasm_dom_take_str())
                            if !isequal(_STATE.$sfield, nv)
                                _STATE.$sfield = nv
                                $(dirty_memo_stmts...)
                                $notify_fn()
                            end
                            return nothing
                        end
                    end,
                )
                push!(keep_export_calls, :($ext_sym()))
            elseif kind == :f64
                push!(
                    phase2_exprs,
                    quote
                        Base.@ccallable $ext_name function $ext_sym(v::Float64)::Nothing
                            @noinline
                            if !isequal(_STATE.$sfield, v)
                                _STATE.$sfield = v
                                $(dirty_memo_stmts...)
                                $notify_fn()
                            end
                            return nothing
                        end
                        Base.@ccallable $get_name function $get_sym()::Float64
                            @noinline
                            return Float64(_STATE.$sfield)
                        end
                    end,
                )
                push!(keep_export_calls, :($ext_sym(0.0)), :(_KEEP_SINK_F64[] = $get_sym()))
            elseif kind == :i32
                push!(
                    phase2_exprs,
                    quote
                        Base.@ccallable $ext_name function $ext_sym(v::Int32)::Nothing
                            @noinline
                            nv = $(T === Bool ? :(v != Int32(0)) : :(convert($T, v)))
                            if !isequal(_STATE.$sfield, nv)
                                _STATE.$sfield = nv
                                $(dirty_memo_stmts...)
                                $notify_fn()
                            end
                            return nothing
                        end
                        Base.@ccallable $get_name function $get_sym()::Int32
                            @noinline
                            return _to_vis(_STATE.$sfield)
                        end
                    end,
                )
                push!(
                    keep_export_calls,
                    :($ext_sym(Int32(0))),
                    :(_KEEP_SINK_I64[] = Int64($get_sym())),
                )
            else
                push!(
                    phase2_exprs,
                    quote
                        Base.@ccallable $ext_name function $ext_sym(v::Int64)::Nothing
                            @noinline
                            nv = convert($T, v)
                            if !isequal(_STATE.$sfield, nv)
                                _STATE.$sfield = nv
                                $(dirty_memo_stmts...)
                                $notify_fn()
                            end
                            return nothing
                        end
                        Base.@ccallable $get_name function $get_sym()::Int64
                            @noinline
                            return Int64(_STATE.$sfield)
                        end
                    end,
                )
                push!(
                    keep_export_calls,
                    :($ext_sym(Int64(0))),
                    :(_KEEP_SINK_I64[] = $get_sym()),
                )
            end
        end
    end

    # 2l. Entry point _init()
    n_effects = length(effect_fn_names)
    init_flush_stmt = if n_effects == 0
        :(nothing)
    elseif n_effect_words == 1
        all_bits = n_effects == 64 ?
            typemax(UInt64) :
            ((UInt64(1) << n_effects) - UInt64(1))
        :(_rt_flush($all_bits))
    else
        all_words = zeros(UInt64, n_effect_words)
        for k in 0:(n_effects - 1)
            all_words[(k >> 6) + 1] |= UInt64(1) << (k & 63)
        end
        word_inits = Expr[:(init_bits[$w] = $(all_words[w])) for w in 1:n_effect_words]
        quote
            init_bits = Vector{UInt64}(undef, $n_effect_words)
            $(word_inits...)
            _rt_flush(init_bits)
        end
    end
    # 2k. Active HostExtension Phase-2 expressions (e.g. RecollectTherapyExt pull-cursor decoders)
    # MUST run before keep_block / _init() assembly and Core.eval(island_mod, ...)!
    host_exts = active_host_extensions()
    for ext in host_exts
        ext_p2, ext_keep = ext.phase2_exprs(analysis, sig_idx, island_mod)
        append!(phase2_exprs, ext_p2)
        append!(keep_export_calls, ext_keep)
    end

    push!(keep_export_calls, :(_rt_reset()))

    keep_block = isempty(keep_export_calls) ?
        :(nothing) :
        quote
            if _KEEP_EXPORTS[]
                $(keep_export_calls...)
            end
        end

    push!(
        phase2_exprs,
        quote
            function _init()::Nothing
                $init_flush_stmt
                $keep_block
                return nothing
            end
        end,
    )

    Core.eval(island_mod, Expr(:block, phase2_exprs...))

    # ─── Compile island module with WasmTarget v2 ───
    host_mods = String["dom"]
    has_active_for && push!(host_mods, "for_fns")
    has_keyed_for && push!(host_mods, "kfor")
    !isempty(handler_js) && push!(host_mods, "js")
    has_eff_js = !isempty(effect_js_plans) || !isempty(cleanup_js_plans)
    has_eff_js && push!(host_mods, "eff_js")
    has_shared_signals && push!(host_mods, "signals")
    active_canvas_provider() !== nothing && push!(host_mods, "canvas2d")
    for ext in host_exts
        for hm in ext.host_modules
            hm in host_mods || push!(host_mods, hm)
        end
    end

    effective_opt_level = wasm_opt_o3 ? :O3 : opt_level
    init_fn = Base.invokelatest(getfield, island_mod, :_init)
    cp = active_canvas_provider()
    cp_desc = _canvas_provider_fingerprint(cp)
    sig_salt = sprint() do io
        for sig in analysis.signals
            print(io, typeof(sig.initial_value), "=", repr(sig.initial_value), ":", sig.shared_name, ";")
        end
        print(io, "|shows=", active_show_hks, "|batch_for=", batch_for, "|exts=", join([e.name for e in host_exts], ","), "|", extra_cache_salt)
    end
    source_fns = Any[]
    source_fn !== nothing && push!(source_fns, source_fn)
    for h in analysis.handlers
        push!(source_fns, h.handler)
    end
    for m in analysis.memos
        push!(source_fns, m.fn)
    end
    for eff in analysis.effects
        push!(source_fns, eff.fn)
    end
    for mt in analysis.mount_effects
        push!(source_fns, mt.fn)
    end
    for cl in analysis.cleanups
        push!(source_fns, cl.fn)
    end
    for sn in analysis.show_nodes
        sn.condition_fn !== nothing && push!(source_fns, sn.condition_fn)
    end
    for f in analysis.for_nodes
        f.render_fn !== nothing && push!(source_fns, f.render_fn)
        f.key_fn !== nothing && push!(source_fns, f.key_fn)
    end
    for ext in host_exts
        push!(source_fns, ext.runtime_js)
        push!(source_fns, ext.phase2_exprs)
        push!(source_fns, ext.hydrate_js)
    end
    all_extra_files = vcat(extra_files, _expand_host_extension_watch_files(host_exts))
    dep_files = _collect_source_files(source_fns; extra_files = all_extra_files)
    host_ext_desc = _host_extensions_fingerprint(host_exts)
    cache_key = _compute_island_cache_key(;
        component_name = component_name,
        island_mod_name = nameof(island_mod),
        phase2_exprs = phase2_exprs,
        keep_exprs = keep_export_calls,
        host_modules = host_mods,
        host_extensions_desc = host_ext_desc,
        optimize = optimize_wasm,
        opt_level = effective_opt_level,
        exception_mode = exception_mode,
        platform = DEFAULT_WASM_PLATFORM,
        canvas_provider_name = cp_desc,
        source_fns = source_fns,
        extra_files = dep_files,
        extra_salt = sig_salt,
    )
    compile_result = compile_island_wasm(
        init_fn;
        optimize = optimize_wasm,
        opt_level = effective_opt_level,
        host_modules = host_mods,
        platform = DEFAULT_WASM_PLATFORM,
        cache_key = persist_cache ? cache_key : "",
        exception_mode = exception_mode,
    )
    wasm_bytes = compile_result.wasm
    if telemetry !== nothing
        telemetry[] = (
            from_cache = compile_result.from_cache,
            cache_tier = compile_result.from_cache ? "tier2" : "live",
            cache_key = compile_result.cache_key,
            dep_files = dep_files,
        )
    end

    if wasm_out_path !== nothing
        mkpath(dirname(wasm_out_path))
        write(wasm_out_path, wasm_bytes)
    end

    # ─── Generate JS loader ───
    parts = String[]
    push!(parts, "(function() {")
    push!(parts, "  window.TherapyHydrate = window.TherapyHydrate || {};")
    push!(parts, "  window.TherapyObserve = window.TherapyObserve || {};")
    push!(parts, "  function hydrate_$cn() {")
    push!(
        parts,
        "    var _t = arguments[0] && arguments[0].nodeType === 1 ? arguments[0] : null;",
    )
    push!(
        parts,
        "    var _list = _t ? [_t] : Array.prototype.slice.call(document.querySelectorAll('[data-component=\"$cn\"]:not([data-hydrated]):not([data-hydrating])'));",
    )
    push!(parts, "    _list.forEach(function(island) {")
    push!(parts, "      if (island.dataset.hydrated || island.dataset.hydrating) return;")
    push!(parts, "      island.dataset.hydrating = \"true\";")
    push!(
        parts,
        "      var _ac = typeof AbortController !== 'undefined' ? new AbortController() : null;",
    )
    push!(parts, "      island._therapyAbort = _ac;")
    push!(parts, "      island._therapyUnsubs = [];")
    push!(parts, "      var ex = null;")
    push!(
        parts,
        "      function _repErr(e){if(ex&&ex._rt_reset){try{ex._rt_reset();}catch(_){}}console.error('[therapy] WASM runtime error in $cn:',e);if(window.__therapyDev&&window.TherapyWS&&window.TherapyWS.reportRuntimeError){window.TherapyWS.reportRuntimeError(\"$cn\",e);}}",
    )

    if !isempty(prop_names)
        push!(parts, "      var props = JSON.parse(island.dataset.props || '{}');")
    end

    # Import object from __tw.io(island)
    push!(parts, "      var _io = __tw.io(island);")

    # Handler js() host imports (typed WasmGC params, matching eff_js)
    if !isempty(handler_js)
        js_imports = String[]
        for h in analysis.handlers
            calls = get(handler_js, h.id, nothing)
            calls === nothing && continue
            for call in calls
                push!(
                    js_imports,
                    "$(call.name):function($(call.params_str)){$(call.js_code);}",
                )
            end
        end
        push!(parts, "      _io.js={$(join(js_imports, ","))};")
    end

    # Effect & cleanup js() host imports (strings arrive natively as JS strings via wasm:js-string!)
    if !isempty(effect_js_plans) || !isempty(cleanup_js_plans)
        eff_js_imports = String[]
        for eff in analysis.effects
            calls = get(effect_js_plans, eff.id, nothing)
            calls === nothing && continue
            for call in calls
                push!(
                    eff_js_imports,
                    "$(call.name):function($(call.params_str)){$(call.js_code);}",
                )
            end
        end
        for cl in analysis.cleanups
            calls = get(cleanup_js_plans, cl.id, nothing)
            calls === nothing && continue
            for call in calls
                push!(
                    eff_js_imports,
                    "$(call.name):function($(call.params_str)){$(call.js_code);}",
                )
            end
        end
        push!(parts, "      _io.eff_js={$(join(eff_js_imports, ","))};")
    end

    # Shared signal publish imports
    if has_shared_signals
        pub_imports = String[]
        for (i, sig) in enumerate(analysis.signals)
            sig.shared_name === nothing && continue
            idx = i - 1
            kind = _signal_wasm_kind(sig)
            v_expr = kind == :i64 ? "Number(v)" : "v"
            push!(
                pub_imports,
                "pub_s$(idx):function(v){window.__therapy.set(\"$(sig.shared_name)\",$(v_expr));}",
            )
        end
        push!(parts, "      _io.signals={$(join(pub_imports, ","))};")
    end

    # For() host imports + render functions
    if has_active_for
        push!(
            parts,
            "      function _escH(v){return String(v).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/\"/g,'&quot;');}",
        )
        push!(parts, "      var _fr={};var _fh={};")
        for (fid, fc) in sort(collect(for_compiled))
            fc.elem_kind === nothing && continue
            push!(parts, fc.render_js)
            push!(parts, "      _fr[$(fid)]=_for_$(fid)_render;")
        end
        push!(
            parts,
            "      _io.for_fns={begin:function(f){_fh[f]='';},item_str:function(f,v,i){if(_fr[f])_fh[f]+=_fr[f](v,i);},item_i64:function(f,v,i){if(_fr[f])_fh[f]+=_fr[f](Number(v),i);},item_f64:function(f,v,i){if(_fr[f])_fh[f]+=_fr[f](v,i);},commit:function(f,hk){var n=_io._n[hk];if(n)n.innerHTML=_fh[f]||'';}};",
        )
    end

    # Keyed For() WasmGC reconciler host imports
    kf_post_parts = String[]
    if has_keyed_for
        sorted_plans = [
            keyed_for_plans[fid]
            for fid in sort(collect(keys(keyed_for_plans)))
        ]
        kf_init_parts, kf_post_parts = _emit_keyed_for_js(sorted_plans)
        append!(parts, kf_init_parts)
    end

    # Instantiate WASM: compile & cache ONE Promise<WebAssembly.Module> per .wasm URL
    # with Safari 26.2-26.5 streaming-builtins ArrayBuffer fallback, then instantiate per instance.
    if wasm_url !== nothing
        esc_url = _esc_js_str(wasm_url)
        push!(
            parts,
            "      window.__therapyWasmMods=window.__therapyWasmMods||{};var _wm=window.__therapyWasmMods[\"$esc_url\"];if(!_wm){var _wo={builtins:['js-string']};var _wfb=function(){return fetch(\"$esc_url\").then(function(r){if(!r.ok)throw new Error('HTTP '+r.status);return r.arrayBuffer();}).then(function(b){return WebAssembly.compile(b,_wo);});};_wm=(typeof WebAssembly.compileStreaming==='function'?Promise.resolve().then(function(){return WebAssembly.compileStreaming(fetch(\"$esc_url\"),_wo);}).catch(_wfb):_wfb()).catch(function(e){delete window.__therapyWasmMods[\"$esc_url\"];throw e;});window.__therapyWasmMods[\"$esc_url\"]=_wm;}island._hydrationPromise=_wm.then(function(m){if(island.isConnected===false||(_ac&&_ac.signal.aborted))return null;return WebAssembly.instantiate(m,_io);}).then(function(result){if(!result||island.isConnected===false||(_ac&&_ac.signal.aborted)){delete island.dataset.hydrating;return;}",
        )
    else
        bytes_str = join(string.(wasm_bytes), ",")
        push!(parts, "      var _wb = new Uint8Array([$bytes_str]);")
        push!(
            parts,
            "      island._hydrationPromise = WebAssembly.instantiate(_wb, _io, {builtins:['js-string']}).then(function(result) {if(!result||island.isConnected===false||(_ac&&_ac.signal.aborted)){delete island.dataset.hydrating;return;}",
        )
    end
    push!(parts, "        ex = (result.instance || result).exports;")
    push!(parts, "        if (_io && typeof _io.bindExports === 'function') _io.bindExports(ex);")
    push!(parts, "        island._wasmExports = ex;")
    push!(parts, "        island.dataset.hydrated = \"true\";")
    push!(parts, "        delete island.dataset.hydrating;")

    # Resolve DOM refs into _io._n map
    for hk in needed_hks_vec
        push!(parts, "        var hk_$hk = island.querySelector('[data-hk=\"$hk\"]');")
        push!(parts, "        _io._n[$hk] = hk_$hk;")
    end

    # Keyed For() delegated item event listeners
    if !isempty(kf_post_parts)
        append!(parts, kf_post_parts)
    end

    # Show() DocumentFragments + inner $$event delegation
    delegated_events = Set{String}()
    for sn in active_shows
        shk = sn.target_hk
        has_fallback = sn.fallback_hk > 0
        push!(parts, "        var _show_$(shk)_frag = document.createDocumentFragment();")
        push!(
            parts,
            "        if(hk_$(shk)){while(hk_$(shk).firstChild)_show_$(shk)_frag.appendChild(hk_$(shk).firstChild);hk_$(shk).style.display='';}",
        )
        push!(parts, "        _io._f[$(shk)] = _show_$(shk)_frag;")

        if has_fallback
            fbhk = sn.fallback_hk
            push!(
                parts,
                "        var _show_$(shk)_fb_frag = document.createDocumentFragment();",
            )
            push!(
                parts,
                "        if(hk_$(fbhk)){while(hk_$(fbhk).firstChild)_show_$(shk)_fb_frag.appendChild(hk_$(fbhk).firstChild);hk_$(fbhk).style.display='';}",
            )
            push!(parts, "        _io._fb[$(shk)] = _show_$(shk)_fb_frag;")
        end

        inner_handlers = [
            h
            for h in analysis.handlers
            if h.target_hk >= sn.content_hk_start && h.target_hk <= sn.content_hk_end
        ]
        for h in inner_handlers
            hk_h = h.target_hk
            dom_event = event_name_to_dom(h.event)
            prevent = dom_event == "submit" ? "e.preventDefault();" : ""
            push!(
                parts,
                "        var _ih_$(hk_h) = _show_$(shk)_frag.querySelector('[data-hk=\"$(hk_h)\"]');",
            )
            if dom_event in _NON_BUBBLING_DOM_EVENTS
                push!(
                    parts,
                    "        if(_ih_$(hk_h)){_ih_$(hk_h).\$\$$(dom_event)=function(e){try{$(prevent)ex._hw$(h.id)();_io.present();}catch(err){_repErr(err);}};_ih_$(hk_h).addEventListener(\"$(dom_event)\",_ih_$(hk_h).\$\$$(dom_event),_ac?{signal:_ac.signal}:false);}",
                )
            else
                push!(
                    parts,
                    "        if (_ih_$(hk_h)) _ih_$(hk_h).\$\$$(dom_event) = function(e){try{$(prevent)ex._hw$(h.id)();_io.present();}catch(err){_repErr(err);}};",
                )
                push!(delegated_events, dom_event)
            end
        end
    end

    # Sync props and dark mode BEFORE initial ex._init() flush
    for p_i in eachindex(prop_names)
        pname = prop_names[p_i]
        idx = get(prop_to_sig_idx, pname, nothing)
        idx === nothing && continue
        idx in vec_signal_indices && continue
        sig = analysis.signals[idx + 1]
        kind = _signal_wasm_kind(sig)
        pstr = string(pname)
        if kind == :string_ref
            push!(
                parts,
                "        if (props.$pstr !== undefined && typeof props.$pstr === 'string') { _io._st.s = props.$pstr; ex._init_s$(idx)(); }",
            )
        elseif kind == :i32
            push!(
                parts,
                "        if (props.$pstr !== undefined) ex._init_s$(idx)(props.$pstr ? 1 : 0);",
            )
        elseif kind == :f64
            push!(
                parts,
                "        if (props.$pstr !== undefined && typeof props.$pstr === 'number') ex._init_s$(idx)(props.$pstr);",
            )
        else
            push!(
                parts,
                "        if (props.$pstr !== undefined && typeof props.$pstr === 'number') ex._init_s$(idx)(BigInt(props.$pstr));",
            )
        end
    end
    for (i, sig) in enumerate(analysis.signals)
        idx = i - 1
        kind = _signal_wasm_kind(sig)
        if sig.shared_name !== nothing && occursin("dark", string(sig.shared_name))
            one_val = kind == :i32 ? "1" : kind == :f64 ? "1.0" : "BigInt(1)"
            push!(
                parts,
                "        if(document.documentElement.classList.contains('dark'))ex._init_s$(idx)($(one_val));",
            )
        end
    end

    # Register cross-island shared signal subscribers
    if has_shared_signals
        for (i, sig) in enumerate(analysis.signals)
            sig.shared_name === nothing && continue
            idx = i - 1
            kind = _signal_wasm_kind(sig)
            if kind == :string_ref
                init_js = _js_initial_value(sig.initial_value)
                push!(
                    parts,
                    "        island._therapyUnsubs.push(window.__therapy.reg(\"$(sig.shared_name)\",$(init_js),function(v){_io._st.s=(v===null||v===undefined)?'':String(v);ex._set_s$(idx)_ext();_io.present();}));",
                )
            elseif kind == :i32
                push!(
                    parts,
                    "        island._therapyUnsubs.push(window.__therapy.reg(\"$(sig.shared_name)\",ex._get_s$(idx)(),function(v){ex._set_s$(idx)_ext(v?1:0);_io.present();}));",
                )
            elseif kind == :f64
                push!(
                    parts,
                    "        island._therapyUnsubs.push(window.__therapy.reg(\"$(sig.shared_name)\",ex._get_s$(idx)(),function(v){ex._set_s$(idx)_ext(Number(v)||0);_io.present();}));",
                )
            else
                push!(
                    parts,
                    "        island._therapyUnsubs.push(window.__therapy.reg(\"$(sig.shared_name)\",Number(ex._get_s$(idx)()),function(v){ex._set_s$(idx)_ext(BigInt(Number(v)||0));_io.present();}));",
                )
            end
        end
    end

    # HostExtension post-hydration hooks (e.g., Recollect WebSocket subscriptions pushed onto _therapyUnsubs)
    for ext in host_exts
        for hline in ext.hydrate_js(analysis, sig_idx, component_name)
            push!(parts, "        " * hline)
        end
    end

    # Register on_cleanup callbacks into island._therapyUnsubs
    for cl in analysis.cleanups
        js_code = get(cleanup_js, cl.id, nothing)
        if js_code !== nothing
            push!(parts, "        island._therapyUnsubs.push(function(){try{$(js_code)}catch(err){_repErr(err);}});")
        else
            push!(parts, "        island._therapyUnsubs.push(function(){try{ex._cleanup_$(cl.id)();_io.present();}catch(err){_repErr(err);}});")
        end
    end

    # Event handlers ($$ property delegation for bubbling events, direct listener for non-bubbling)
    for h in analysis.handlers
        in_show = any(r -> h.target_hk >= r[1] && h.target_hk <= r[2], show_hk_ranges)
        in_show && continue
        dom_event = event_name_to_dom(h.event)
        prevent = dom_event == "submit" ? "e.preventDefault();" : ""
        if dom_event in _NON_BUBBLING_DOM_EVENTS
            push!(
                parts,
                "        if(hk_$(h.target_hk)){hk_$(h.target_hk).\$\$$(dom_event)=function(e){try{$(prevent)ex._hw$(h.id)();_io.present();}catch(err){_repErr(err);}};hk_$(h.target_hk).addEventListener(\"$(dom_event)\",hk_$(h.target_hk).\$\$$(dom_event),_ac?{signal:_ac.signal}:false);}",
            )
        else
            push!(
                parts,
                "        if(hk_$(h.target_hk)) hk_$(h.target_hk).\$\$$(dom_event) = function(e){try{$(prevent)ex._hw$(h.id)();_io.present();}catch(err){_repErr(err);}};",
            )
            push!(delegated_events, dom_event)
        end
    end

    for dom_event in sort(collect(delegated_events))
        push!(
            parts,
            "        island.addEventListener(\"$dom_event\", function(e){var el=e.target;while(el&&el!==island){if(el.\$\$$dom_event){el.\$\$$(dom_event)(e);return;}el=el.parentNode;}}, _ac?{signal:_ac.signal}:false);",
        )
    end

    # Input bindings
    for ib in analysis.input_bindings
        idx = get(sig_idx, ib.signal_id, nothing)
        idx === nothing && continue
        kind = _signal_wasm_kind(analysis.signals[idx + 1])

        if ib.input_type == :number || ib.input_type == :range
            if kind == :f64
                push!(
                    parts,
                    "        if(hk_$(ib.target_hk))hk_$(ib.target_hk).addEventListener(\"input\", function(e){try{var v=Number(e.target.value)||0;ex._set_s$(idx)(v);_io.present();}catch(err){_repErr(err);}}, _ac?{signal:_ac.signal}:false);",
                )
            elseif kind == :i32
                push!(
                    parts,
                    "        if(hk_$(ib.target_hk))hk_$(ib.target_hk).addEventListener(\"input\", function(e){try{var v=Number(e.target.value)||0;ex._set_s$(idx)(v?1:0);_io.present();}catch(err){_repErr(err);}}, _ac?{signal:_ac.signal}:false);",
                )
            else
                push!(
                    parts,
                    "        if(hk_$(ib.target_hk))hk_$(ib.target_hk).addEventListener(\"input\", function(e){try{var v=Number(e.target.value)||0;ex._set_s$(idx)(BigInt(Math.trunc(v)));_io.present();}catch(err){_repErr(err);}}, _ac?{signal:_ac.signal}:false);",
                )
            end
        elseif ib.input_type == :checkbox
            if kind == :i32
                push!(
                    parts,
                    "        if(hk_$(ib.target_hk))hk_$(ib.target_hk).addEventListener(\"change\", function(e){try{ex._set_s$(idx)(e.target.checked?1:0);_io.present();}catch(err){_repErr(err);}}, _ac?{signal:_ac.signal}:false);",
                )
            elseif kind == :f64
                push!(
                    parts,
                    "        if(hk_$(ib.target_hk))hk_$(ib.target_hk).addEventListener(\"change\", function(e){try{ex._set_s$(idx)(e.target.checked?1:0);_io.present();}catch(err){_repErr(err);}}, _ac?{signal:_ac.signal}:false);",
                )
            else
                push!(
                    parts,
                    "        if(hk_$(ib.target_hk))hk_$(ib.target_hk).addEventListener(\"change\", function(e){try{ex._set_s$(idx)(BigInt(e.target.checked?1:0));_io.present();}catch(err){_repErr(err);}}, _ac?{signal:_ac.signal}:false);",
                )
            end
        elseif kind == :string_ref
            ev_name = ib.input_type == :select ? "change" : "input"
            push!(
                parts,
                "        if(hk_$(ib.target_hk))hk_$(ib.target_hk).addEventListener(\"$ev_name\", function(e){try{_io._st.s=e.target.value;ex._set_s$(idx)();_io.present();}catch(err){_repErr(err);}}, _ac?{signal:_ac.signal}:false);",
            )
        else
            push!(
                parts,
                "        if(hk_$(ib.target_hk))hk_$(ib.target_hk).addEventListener(\"input\", function(e){try{var v=Number(e.target.value)||0;ex._set_s$(idx)(BigInt(Math.trunc(v)));_io.present();}catch(err){_repErr(err);}}, _ac?{signal:_ac.signal}:false);",
            )
        end
    end

    # Modal dialog close / backdrop dismiss / alert_dialog cancel sync
    for mb in analysis.modal_bindings
        idx = get(sig_idx, mb.signal_id, nothing)
        idx === nothing && continue
        kind = _signal_wasm_kind(analysis.signals[idx + 1])
        zero_val = kind == :i32 ? "0" : kind == :f64 ? "0" : "BigInt(0)"
        extra_listener = mb.mode == Int32(0) ?
            "hk_$(mb.target_hk).addEventListener(\"click\",function(e){if(e.target===hk_$(mb.target_hk)&&hk_$(mb.target_hk).open){hk_$(mb.target_hk).close();}},_ac?{signal:_ac.signal}:false);" :
            "hk_$(mb.target_hk).addEventListener(\"cancel\",function(e){e.preventDefault();},_ac?{signal:_ac.signal}:false);"
        push!(
            parts,
            "        if(hk_$(mb.target_hk)){hk_$(mb.target_hk).addEventListener(\"close\",function(){try{ex._set_s$(idx)($(zero_val));_io.present();}catch(err){_repErr(err);}},_ac?{signal:_ac.signal}:false);$(extra_listener)}",
        )
    end

    # Initial flush via _init()
    push!(parts, "        try { ex._init(); _io.present(); } catch (err) { _repErr(err); }")

    # Mount effects (run once after initial hydration)
    for mt in analysis.mount_effects
        js_code = get(mount_js, mt.id, nothing)
        if js_code !== nothing
            push!(parts, "        queueMicrotask(function(){try{$(js_code)_io.present();}catch(err){_repErr(err);}});")
        else
            push!(
                parts,
                "        queueMicrotask(function(){try{ex._mount_$(mt.id)();_io.present();}catch(err){_repErr(err);}});",
            )
        end
    end

    push!(
        parts,
        "      }).catch(function(e){delete island.dataset.hydrating;console.error('[therapy] WASM instantiation failed for $cn:',e);if(window.__therapyDev&&window.TherapyWS&&window.TherapyWS.reportRuntimeError){window.TherapyWS.reportRuntimeError(\"$cn\",e);}});",
    )
    push!(parts, "    });")
    push!(parts, "  }")
    push!(parts, "  window.TherapyHydrate[\"$cn\"] = hydrate_$cn;")
    if hydrate === :visible || (:visible in hydrate_overrides)
        push!(parts, "  function observe_$cn() {")
        push!(
            parts,
            "    var _t = arguments[0] && arguments[0].nodeType === 1 ? arguments[0] : null;",
        )
        sel_expr = hydrate === :visible ?
            "[data-component=\"$cn\"]:not([data-hydrated]):not([data-hydrating]):not([data-observing]):not([data-hydrate=\"eager\"]):not([data-hydrate=\"idle\"])" :
            "[data-component=\"$cn\"][data-hydrate=\"visible\"]:not([data-hydrated]):not([data-hydrating]):not([data-observing])"
        push!(
            parts,
            "    var els = _t ? [_t] : document.querySelectorAll('$(sel_expr)');",
        )
        push!(parts, "    if (!els.length) return;")
        push!(
            parts,
            "    if (typeof IntersectionObserver === 'undefined') { Array.prototype.slice.call(els).forEach(function(el){ hydrate_$cn(el); }); return; }",
        )
        push!(parts, "    window._therapyObservers = window._therapyObservers || [];")
        push!(parts, "    var io = new IntersectionObserver(function(entries) {")
        push!(parts, "      entries.forEach(function(entry) {")
        push!(parts, "        if (entry.isIntersecting) {")
        push!(parts, "          io.unobserve(entry.target);")
        push!(parts, "          delete entry.target.dataset.observing;")
        push!(parts, "          hydrate_$cn(entry.target);")
        push!(parts, "        }")
        push!(parts, "      });")
        push!(parts, "    }, { rootMargin: '100px' });")
        push!(parts, "    window._therapyObservers.push(io);")
        push!(
            parts,
            "    Array.prototype.slice.call(els).forEach(function(el) { el.dataset.observing = 'true'; el._therapyObserver = io; io.observe(el); });",
        )
        push!(parts, "  }")
        push!(parts, "  window.TherapyObserve[\"$cn\"] = observe_$cn;")
    end
    if hydrate === :visible
        push!(
            parts,
            "  if (!window._therapyRouterHydrating) { var _boot_$cn=function(){ Array.prototype.slice.call(document.querySelectorAll('[data-component=\"$cn\"][data-hydrate=\"eager\"]:not([data-hydrated]):not([data-hydrating])')).forEach(function(el){hydrate_$cn(el);}); Array.prototype.slice.call(document.querySelectorAll('[data-component=\"$cn\"][data-hydrate=\"idle\"]:not([data-hydrated]):not([data-hydrating])')).forEach(function(el){(window.requestIdleCallback||setTimeout)(function(){hydrate_$cn(el);});}); observe_$cn(); }; if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', _boot_$cn); else _boot_$cn(); }",
        )
    elseif hydrate === :eager || hydrate_eager
        if isempty(hydrate_overrides)
            push!(
                parts,
                "  if (!window._therapyRouterHydrating) { if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', function(){ hydrate_$cn(); }); else hydrate_$cn(); }",
            )
        else
            vis_boot = (:visible in hydrate_overrides) ? "observe_$cn();" : ""
            idle_boot = (:idle in hydrate_overrides) ? "Array.prototype.slice.call(document.querySelectorAll('[data-component=\"$cn\"][data-hydrate=\"idle\"]:not([data-hydrated]):not([data-hydrating])')).forEach(function(el){(window.requestIdleCallback||setTimeout)(function(){hydrate_$cn(el);});});" : ""
            push!(
                parts,
                "  if (!window._therapyRouterHydrating) { var _boot_$cn=function(){ Array.prototype.slice.call(document.querySelectorAll('[data-component=\"$cn\"]:not([data-hydrated]):not([data-hydrating]):not([data-hydrate=\"idle\"]):not([data-hydrate=\"visible\"])')).forEach(function(el){hydrate_$cn(el);}); $(idle_boot) $(vis_boot) }; if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', _boot_$cn); else _boot_$cn(); }",
            )
        end
    else
        vis_boot = (:visible in hydrate_overrides) ? "observe_$cn();" : ""
        push!(
            parts,
            "  if (!window._therapyRouterHydrating) { var _boot_$cn=function(){ Array.prototype.slice.call(document.querySelectorAll('[data-component=\"$cn\"][data-hydrate=\"eager\"]:not([data-hydrated]):not([data-hydrating])')).forEach(function(el){hydrate_$cn(el);}); $(vis_boot) Array.prototype.slice.call(document.querySelectorAll('[data-component=\"$cn\"]:not([data-hydrated]):not([data-hydrating]):not([data-hydrate=\"eager\"]):not([data-hydrate=\"visible\"])')).forEach(function(el){(window.requestIdleCallback||setTimeout)(function(){hydrate_$cn(el);});}); }; if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', _boot_$cn); else _boot_$cn(); }",
        )
    end
    push!(parts, "})();")

    return (join(parts, "\n"), length(wasm_bytes), wasm_bytes)
end

# ─── Helpers ───

function _memo_cache_init_value(T, init_val)
    if !(T isa DataType) || !isconcretetype(T) || T === Nothing
        return (false, nothing)
    end
    if init_val !== nothing && typeof(init_val) === T
        return (true, init_val isa AbstractVector ? copy(init_val) : init_val)
    elseif T === Int64
        return (true, Int64(0))
    elseif T === Int32
        return (true, Int32(0))
    elseif T === Float64
        return (true, 0.0)
    elseif T === Bool
        return (true, false)
    elseif T === String
        return (true, "")
    elseif T <: Vector
        return (true, T())
    else
        return (false, nothing)
    end
end

function _discover_memo_signal_indices(
    fn,
    analysis::ComponentAnalysis,
    sig_idx::Dict{UInt64, Int},
    memo_by_idx::Dict{Int, AnalyzedMemo},
)::Vector{Int}
    dep_set = Set{Int}()
    visited = Set{UInt64}()
    _walk_memo_signal_deps!(fn, analysis, sig_idx, memo_by_idx, dep_set, visited)
    return sort(collect(dep_set))
end

function _walk_memo_signal_deps!(
    val,
    analysis::ComponentAnalysis,
    sig_idx::Dict{UInt64, Int},
    memo_by_idx::Dict{Int, AnalyzedMemo},
    dep_set::Set{Int},
    visited::Set{UInt64},
)
    oid = objectid(val)
    oid in visited && return
    push!(visited, oid)

    gid = get(analysis.getter_map, val, nothing)
    if gid !== nothing
        idx = get(sig_idx, gid, nothing)
        idx !== nothing && push!(dep_set, idx)
        return
    end
    midx = get(analysis.memo_getter_map, val, nothing)
    if midx !== nothing
        m = get(memo_by_idx, midx, nothing)
        m !== nothing &&
            _walk_memo_signal_deps!(m.fn, analysis, sig_idx, memo_by_idx, dep_set, visited)
        return
    end
    if val isa Tuple
        for item in val
            _walk_memo_signal_deps!(item, analysis, sig_idx, memo_by_idx, dep_set, visited)
        end
        return
    end
    if val isa Function
        ct = typeof(val)
        for fname in fieldnames(ct)
            isdefined(val, fname) || continue
            _walk_memo_signal_deps!(
                getfield(val, fname),
                analysis,
                sig_idx,
                memo_by_idx,
                dep_set,
                visited,
            )
        end
    end
end

"""Convert Julia initial value to JS literal."""
function _js_initial_value(val)::String
    if val isa Bool
        return val ? "true" : "false"
    elseif val isa Integer
        return string(val)
    elseif val isa AbstractFloat
        return string(val)
    elseif val isa AbstractString
        return "\"$(escape_string(val))\""
    elseif val === nothing
        return "null"
    elseif val isa AbstractVector
        items = join([_js_initial_value(v) for v in val], ",")
        return "[$items]"
    elseif val isa AbstractDict
        pairs = join(
            ["\"$(escape_string(string(k)))\":$(_js_initial_value(v))" for (k, v) in val],
            ",",
        )
        return "{$pairs}"
    else
        return string(val)
    end
end

"""
Walk a closure's captured fields to discover which signals it depends on.
"""
function _discover_closure_signal_deps(fn, analysis::ComponentAnalysis)::Set{UInt64}
    deps = Set{UInt64}()
    visited = Set{UInt64}()
    _walk_signal_deps!(fn, analysis, deps, visited)
    return deps
end

function _walk_signal_deps!(
    fn,
    analysis::ComponentAnalysis,
    deps::Set{UInt64},
    visited::Set{UInt64},
)
    oid = objectid(fn)
    oid in visited && return
    push!(visited, oid)

    closure_type = typeof(fn)
    for fname in fieldnames(closure_type)
        captured = getfield(fn, fname)
        gid = get(analysis.getter_map, captured, nothing)
        if gid !== nothing
            push!(deps, gid)
            continue
        end
        if captured isa Function
            _walk_signal_deps!(captured, analysis, deps, visited)
        end
    end
end

# ─── js() Extraction ───

function _ir_callee_name(callee)
    if callee isa GlobalRef
        return callee.name
    elseif callee isa Core.IntrinsicFunction
        return nameof(callee)
    elseif callee isa Core.CodeInstance
        mi = callee.def
        return (mi isa Core.MethodInstance && mi.def isa Method) ? mi.def.name : nothing
    elseif callee isa Core.MethodInstance
        return callee.def isa Method ? callee.def.name : nothing
    elseif callee isa Function
        return nameof(callee)
    end
    return nothing
end

function _resolve_ssa_js_expr(
    val,
    code_info::Core.CodeInfo,
    ssa_ref::Dict{Int, Tuple{Symbol, Int, Symbol}},
    ssa_js::Dict{Int, String},
    arg_refs::Vector{Tuple{Symbol, Int, Symbol}},
    local_refs::Vector{Tuple{Symbol, Int, Symbol}},
    use_params::Bool,
    visited::Set{Int},
)::Union{String, Nothing}
    if val isa Core.SSAValue
        id = val.id
        id in visited && return nothing
        ref = get(ssa_ref, id, nothing)
        if ref !== nothing
            if use_params
                pidx = length(arg_refs)
                push!(arg_refs, ref)
                push!(local_refs, ref)
                return ref[3] == :string_ref ? "_p$(pidx)" : "Number(_p$(pidx))"
            else
                return get(ssa_js, id, nothing)
            end
        end
        (1 <= id <= length(code_info.code)) || return nothing
        stmt = code_info.code[id]
        push!(visited, id)
        res = nothing
        if stmt isa Core.SSAValue || stmt isa Number || stmt isa Bool || stmt isa AbstractString || stmt isa QuoteNode
            res = _resolve_ssa_js_expr(stmt, code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
        elseif stmt isa Expr && (stmt.head === :call || stmt.head === :invoke)
            cname = _ir_callee_name(stmt.args[1])
            operands = stmt.args[2:end]
            # Strip Core.IntrinsicFunction casts (first operand is Type in sitofp/fptosi/sext_int/zext_int/trunc_int)
            if cname in (:sitofp, :uitofp, :fptosi, :fptoui, :sext_int, :zext_int, :trunc_int, :fpext, :fptrunc) && length(operands) >= 2
                res = _resolve_ssa_js_expr(operands[2], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
            elseif cname in (:Int64, :Int32, :Float64, :Bool, :identity, :copy) && length(operands) == 1
                inner = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                if inner !== nothing && cname === :Bool
                    res = "Boolean($inner)"
                else
                    res = inner
                end
            elseif cname in (:add_int, :add_float, :+) && length(operands) == 2
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                b = _resolve_ssa_js_expr(operands[2], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                (a !== nothing && b !== nothing) && (res = "($a+$b)")
            elseif cname in (:sub_int, :sub_float, :-) && length(operands) == 2
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                b = _resolve_ssa_js_expr(operands[2], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                (a !== nothing && b !== nothing) && (res = "($a-$b)")
            elseif cname in (:neg_int, :neg_float, :-) && length(operands) == 1
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                a !== nothing && (res = "(-$a)")
            elseif cname in (:mul_int, :mul_float, :*) && length(operands) == 2
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                b = _resolve_ssa_js_expr(operands[2], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                (a !== nothing && b !== nothing) && (res = "($a*$b)")
            elseif cname in (:div_float, :/) && length(operands) == 2
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                b = _resolve_ssa_js_expr(operands[2], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                (a !== nothing && b !== nothing) && (res = "($a/$b)")
            elseif cname in (:sdiv_int, :div) && length(operands) == 2
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                b = _resolve_ssa_js_expr(operands[2], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                (a !== nothing && b !== nothing) && (res = "Math.trunc($a/$b)")
            elseif cname in (:srem_int, :rem) && length(operands) == 2
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                b = _resolve_ssa_js_expr(operands[2], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                (a !== nothing && b !== nothing) && (res = "($a%$b)")
            elseif cname in (:eq_int, :eq_float, :(===), :(==)) && length(operands) == 2
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                b = _resolve_ssa_js_expr(operands[2], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                (a !== nothing && b !== nothing) && (res = "($a===$b)")
            elseif cname in (:ne_int, :ne_float, :(!==), :!=) && length(operands) == 2
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                b = _resolve_ssa_js_expr(operands[2], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                (a !== nothing && b !== nothing) && (res = "($a!==$b)")
            elseif cname in (:slt_int, :ult_int, :lt_float, :<) && length(operands) == 2
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                b = _resolve_ssa_js_expr(operands[2], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                (a !== nothing && b !== nothing) && (res = "($a<$b)")
            elseif cname in (:sle_int, :ule_int, :le_float, :<=) && length(operands) == 2
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                b = _resolve_ssa_js_expr(operands[2], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                (a !== nothing && b !== nothing) && (res = "($a<=$b)")
            elseif cname in (:>, :>=) && length(operands) == 2
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                b = _resolve_ssa_js_expr(operands[2], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                op_s = cname === :> ? ">" : ">="
                (a !== nothing && b !== nothing) && (res = "($a$op_s$b)")
            elseif cname in (:not_int, :!) && length(operands) == 1
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                a !== nothing && (res = "(!$a)")
            elseif cname === :ifelse && length(operands) == 3
                c = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                t = _resolve_ssa_js_expr(operands[2], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                f = _resolve_ssa_js_expr(operands[3], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                (c !== nothing && t !== nothing && f !== nothing) && (res = "($c?$t:$f)")
            elseif cname === :string && !isempty(operands)
                parts = String[]
                ok_s = true
                for op in operands
                    r = _resolve_ssa_js_expr(op, code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                    if r === nothing
                        ok_s = false
                        break
                    end
                    push!(parts, "String($r)")
                end
                ok_s && (res = "(" * join(parts, "+") * ")")
            elseif cname === :lowercase && length(operands) == 1
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                a !== nothing && (res = "String($a).toLowerCase()")
            elseif cname === :uppercase && length(operands) == 1
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                a !== nothing && (res = "String($a).toUpperCase()")
            elseif cname === :length && length(operands) == 1
                a = _resolve_ssa_js_expr(operands[1], code_info, ssa_ref, ssa_js, arg_refs, local_refs, use_params, visited)
                a !== nothing && (res = "($a).length")
            end
        end
        delete!(visited, id)
        return res
    elseif val isa QuoteNode
        inner = val.value
        if inner isa AbstractString
            return "\"" * _esc_js_str(String(inner)) * "\""
        elseif inner isa Bool
            return inner ? "true" : "false"
        elseif inner isa Number
            return isfinite(inner) ? string(inner) : (isnan(inner) ? "NaN" : (inner > 0 ? "Infinity" : "-Infinity"))
        end
        return nothing
    elseif val isa AbstractString
        return "\"" * _esc_js_str(String(val)) * "\""
    elseif val isa Bool
        return val ? "true" : "false"
    elseif val isa Number
        return isfinite(val) ? string(val) : (isnan(val) ? "NaN" : (val > 0 ? "Infinity" : "-Infinity"))
    end
    return nothing
end

"""
    _extract_js_calls(closure, analysis, sig_idx, memo_ret_types; use_params=false)
        -> (skip_indices, js_strings, arg_refs, call_plans)

Pre-scan a closure's typed IR for `js(...)` calls. Returns the SSA indices,
extracted JS code strings with `\$N` placeholders resolved, aggregate argument
references, and per-call plans.

When `use_params=true`, `\$N` placeholders resolve to host-import parameter
expressions (`_p0` for native JS strings via `wasm:js-string`, `Number(_p0)`
for numeric/boolean values).
"""
function _extract_js_calls(
    closure::Function,
    analysis::ComponentAnalysis = ComponentAnalysis(),
    sig_idx::Dict{UInt64, Int} = Dict{UInt64, Int}(),
    memo_ret_types::Dict{Int, Any} = Dict{Int, Any}();
    use_params::Bool = false,
)
    skip_indices = Set{Int}()
    js_strings = String[]
    arg_refs = Tuple{Symbol, Int, Symbol}[]
    call_plans = Any[]
    ssa_ref = Dict{Int, Tuple{Symbol, Int, Symbol}}()

    typed_results = Base.code_typed(closure, ())
    isempty(typed_results) && return (skip_indices, js_strings, arg_refs, call_plans)
    code_info = typed_results[1][1]

    ssa_js = Dict{Int, String}()
    closure_type = typeof(closure)

    ssa_field = Dict{Int, Symbol}()
    for (i, stmt) in enumerate(code_info.code)
        if stmt isa Expr && stmt.head === :call && length(stmt.args) >= 3
            if stmt.args[1] isa GlobalRef &&
                    stmt.args[1].name === :getfield &&
                    stmt.args[3] isa QuoteNode
                ssa_field[i] = stmt.args[3].value::Symbol
            end
        end
    end

    for (i, stmt) in enumerate(code_info.code)
        if stmt isa Expr && stmt.head === :invoke && length(stmt.args) >= 2
            src = stmt.args[2]
            src_id = src isa Core.SSAValue ? src.id : nothing
            fname = src_id !== nothing ? get(ssa_field, src_id, nothing) : nothing
            fname === nothing && continue
            if fname in fieldnames(closure_type)
                captured = getfield(closure, fname)
                gid = get(analysis.getter_map, captured, nothing)
                if gid !== nothing
                    idx = get(sig_idx, gid, nothing)
                    if idx !== nothing
                        sig = analysis.signals[idx + 1]
                        wasm_kind = _signal_wasm_kind(sig)
                        ssa_ref[i] = (:signal, idx, wasm_kind)
                        ssa_js[i] = wasm_kind == :string_ref ?
                            "s$(idx)[0]()" :
                            "Number(s$(idx)[0]())"
                    end
                end
                if captured isa MemoAnalysisGetter
                    midx = get(analysis.memo_getter_map, captured, nothing)
                    if midx !== nothing
                        ret_t = get(memo_ret_types, midx, Int64)
                        mkind = _type_wasm_kind(ret_t)
                        ssa_ref[i] = (:memo, midx, mkind)
                        ssa_js[i] = mkind == :string_ref ?
                            "m$(midx)()" :
                            "Number(m$(midx)())"
                    end
                end
            end
        end
    end

    for (i, stmt) in enumerate(code_info.code)
        if stmt isa Expr && stmt.head === :invoke
            ci_or_mi = stmt.args[1]
            mi = if ci_or_mi isa Core.CodeInstance
                ci_or_mi.def
            elseif ci_or_mi isa Core.MethodInstance
                ci_or_mi
            else
                nothing
            end
            if mi isa Core.MethodInstance && mi.def isa Method && mi.def.name === :js
                push!(skip_indices, i)
                local_refs = Tuple{Symbol, Int, Symbol}[]
                selected_args = Int[]
                if length(stmt.args) >= 3
                    str_arg = stmt.args[3]
                    js_str = if str_arg isa String
                        str_arg
                    elseif str_arg isa QuoteNode
                        string(str_arg.value)
                    else
                        string(str_arg)
                    end
                    # Resolve placeholders in ascending order to keep _p0.._pN deterministic,
                    # then substitute in descending order so $1 never clobbers $10+.
                    n_args = length(stmt.args) - 3
                    repls = Vector{Tuple{Int, String}}(undef, n_args)
                    for n in 1:n_args
                        arg = stmt.args[3 + n]
                        js_expr = if arg isa Core.SSAValue
                            ref = get(ssa_ref, arg.id, nothing)
                            if use_params && ref !== nothing
                                pidx = length(arg_refs)
                                push!(arg_refs, ref)
                                push!(local_refs, ref)
                                push!(selected_args, n + 1)
                                ref[3] == :string_ref ? "_p$(pidx)" : "Number(_p$(pidx))"
                            else
                                resolved = _resolve_ssa_js_expr(
                                    arg,
                                    code_info,
                                    ssa_ref,
                                    ssa_js,
                                    arg_refs,
                                    local_refs,
                                    use_params,
                                    Set{Int}(),
                                )
                                if resolved !== nothing
                                    if use_params && !isempty(local_refs)
                                        push!(selected_args, n + 1)
                                    end
                                    resolved
                                else
                                    get(ssa_js, arg.id, "undefined")
                                end
                            end
                        elseif arg isa AbstractString
                            "\"" * _esc_js_str(String(arg)) * "\""
                        elseif arg isa Bool
                            arg ? "true" : "false"
                        else
                            string(arg)
                        end
                        repls[n] = (n, js_expr)
                    end
                    for n in n_args:-1:1
                        js_str = replace(js_str, "\$$(repls[n][1])" => repls[n][2])
                    end
                    push!(js_strings, js_str)
                    push!(
                        call_plans,
                        (
                            site = i,
                            js_code = js_str,
                            arg_refs = local_refs,
                            argument_indices = selected_args,
                        ),
                    )
                end
            end
        end
    end

    return (skip_indices, js_strings, arg_refs, call_plans)
end
