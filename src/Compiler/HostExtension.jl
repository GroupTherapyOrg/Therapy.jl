# HostExtension.jl — Generalized host-module extension hook for Therapy.jl islands
#
# Allows optional companion packages (such as Recall.jl via RecallTherapyExt)
# to register WasmGC host modules, Phase-2 island expressions (@ccallable push
# decoders, host stubs), runtime JS import factories on `window.__tw.io(el)`,
# and per-island hydration/teardown callbacks hooked into `island._therapyUnsubs`
# without coupling Therapy.jl to any downstream package.

"""
    HostExtension(; name, host_modules, runtime_js, phase2_exprs, hydrate_js)

Extensible WasmGC island plugin protocol.

- `name::String`: Unique extension name (e.g. `"Recall"`).
- `host_modules::Vector{String}`: Wasm host import module names to pass to `WasmTarget.compile`.
- `runtime_js::Function`: `() -> String` JS snippet defining a factory registered on
  `window.__tw_ext[name] = function(el, io) { ... }` (called inside `window.__tw.io(el)`).
- `phase2_exprs::Function`: `(analysis, sig_idx, island_mod) -> Tuple{Vector{Expr}, Vector{Expr}}`
  returning `(extra_phase2_exprs, extra_keep_export_calls)` emitted into `island_mod`.
- `hydrate_js::Function`: `(analysis, sig_idx, component_name) -> Vector{String}`
  returning JS lines executed post-hydration with `island`, `ex`, `_io`, `_ac`, and
  `island._therapyUnsubs` in scope.
"""
struct HostExtension
    name::String
    host_modules::Vector{String}
    runtime_js::Function
    phase2_exprs::Function
    hydrate_js::Function
end

function HostExtension(;
    name::AbstractString,
    host_modules::AbstractVector{<:AbstractString} = String[],
    runtime_js::Function = () -> "",
    phase2_exprs::Function = (_analysis, _sig_idx, _mod) -> (Expr[], Expr[]),
    hydrate_js::Function = (_analysis, _sig_idx, _cname) -> String[],
)
    return HostExtension(
        String(name),
        String[String(m) for m in host_modules],
        runtime_js,
        phase2_exprs,
        hydrate_js,
    )
end

const _HOST_EXTENSIONS = HostExtension[]

"""Register (or replace by name) a Therapy WasmGC host extension."""
function register_host_extension!(ext::HostExtension)::HostExtension
    filter!(e -> e.name != ext.name, _HOST_EXTENSIONS)
    push!(_HOST_EXTENSIONS, ext)
    return ext
end

"""Unregister a Therapy WasmGC host extension by name."""
function unregister_host_extension!(name::AbstractString)::Nothing
    filter!(e -> e.name != String(name), _HOST_EXTENSIONS)
    return nothing
end

"""Return a snapshot vector of all active host extensions."""
function active_host_extensions()::Vector{HostExtension}
    return copy(_HOST_EXTENSIONS)
end
