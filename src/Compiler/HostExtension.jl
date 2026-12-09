# HostExtension.jl - Generalized host-module extension hook for Therapy.jl islands
#
# Allows optional companion packages (such as Recollect.jl via RecollectTherapyExt)
# to register WasmGC host modules, Phase-2 island expressions (@ccallable push
# decoders, host stubs), runtime JS import factories on `window.__tw.io(el)`,
# per-island hydration/teardown callbacks hooked into `island._therapyUnsubs`,
# and external `watch_files` / `watch_paths` for automatic Wasm cache
# invalidation and dev-server HMR watching without coupling Therapy.jl to any
# downstream package.

"""
    HostExtension(; name, host_modules, runtime_js, phase2_exprs, hydrate_js, watch_files, watch_paths)

Extensible WasmGC island plugin protocol.

- `name::String`: Unique extension name (e.g. `"Recollect"`).
- `host_modules::Vector{String}`: Wasm host import module names to pass to `WasmTarget.compile`.
- `runtime_js::Function`: `() -> String` JS snippet defining a factory registered on
  `window.__tw_ext[name] = function(el, io) { ... }` (called inside `window.__tw.io(el)`).
  An extension may return or attach `bindExports: function(ex) { ... }` on `io`;
  Therapy invokes `_io.bindExports(ex)` immediately after `WebAssembly.instantiate`
  so host imports can access `ex.memory` and other Wasm exports without manual
  `hydrate_js` boilerplate.
- `phase2_exprs::Function`: `(analysis, sig_idx, island_mod) -> Tuple{Vector{Expr}, Vector{Expr}}`
  returning `(extra_phase2_exprs, extra_keep_export_calls)` emitted into `island_mod`.
- `hydrate_js::Function`: `(analysis, sig_idx, component_name) -> Vector{String}`
  returning JS lines executed post-hydration with `island`, `ex`, `_io`, `_ac`, and
  `island._therapyUnsubs` in scope.
- `watch_files::Vector{String}`: Optional file or directory paths whose contents
  affect this extension's runtime JS or compiled helper code. Included in Tier-1
  and Tier-2 Wasm cache keys and watched by the `dev()` server for live reloads.
- `watch_paths::Vector{String}`: Keyword alias/companion merged into `watch_files`.
"""
struct HostExtension
    name::String
    host_modules::Vector{String}
    runtime_js::Function
    phase2_exprs::Function
    hydrate_js::Function
    watch_files::Vector{String}
end

# Backward-compatible 5-argument positional constructor
function HostExtension(
    name::AbstractString,
    host_modules::AbstractVector{<:AbstractString},
    runtime_js::Function,
    phase2_exprs::Function,
    hydrate_js::Function,
)
    return HostExtension(
        String(name),
        String[String(m) for m in host_modules],
        runtime_js,
        phase2_exprs,
        hydrate_js,
        String[],
    )
end

function HostExtension(;
    name::AbstractString,
    host_modules::AbstractVector{<:AbstractString} = String[],
    runtime_js::Function = () -> "",
    phase2_exprs::Function = (_analysis, _sig_idx, _mod) -> (Expr[], Expr[]),
    hydrate_js::Function = (_analysis, _sig_idx, _cname) -> String[],
    watch_files::AbstractVector{<:AbstractString} = String[],
    watch_paths::AbstractVector{<:AbstractString} = String[],
)
    seen = Set{String}()
    merged = String[]
    for raw in Iterators.flatten((watch_files, watch_paths))
        s = strip(String(raw))
        isempty(s) && continue
        ap = abspath(s)
        if !(ap in seen)
            push!(seen, ap)
            push!(merged, ap)
        end
    end
    return HostExtension(
        String(name),
        String[String(m) for m in host_modules],
        runtime_js,
        phase2_exprs,
        hydrate_js,
        merged,
    )
end

const _HOST_EXTENSIONS_LOCK = ReentrantLock()
const _HOST_EXTENSIONS = HostExtension[]

"""Register (or replace by name) a Therapy WasmGC host extension."""
function register_host_extension!(ext::HostExtension)::HostExtension
    lock(_HOST_EXTENSIONS_LOCK) do
        filter!(e -> e.name != ext.name, _HOST_EXTENSIONS)
        push!(_HOST_EXTENSIONS, ext)
    end
    return ext
end

"""Unregister a Therapy WasmGC host extension by name."""
function unregister_host_extension!(name::AbstractString)::Nothing
    target = String(name)
    lock(_HOST_EXTENSIONS_LOCK) do
        filter!(e -> e.name != target, _HOST_EXTENSIONS)
    end
    return nothing
end

"""Return a snapshot vector of all active host extensions."""
function active_host_extensions()::Vector{HostExtension}
    lock(_HOST_EXTENSIONS_LOCK) do
        return copy(_HOST_EXTENSIONS)
    end
end

"""
Expand all declared `watch_files` (files or directories) for `exts` into a
sorted, deduplicated vector of existing absolute file paths.
"""
function _expand_host_extension_watch_files(exts::AbstractVector{HostExtension})::Vector{String}
    files = Set{String}()
    for ext in exts
        for p in ext.watch_files
            isempty(p) && continue
            ap = abspath(p)
            if isfile(ap)
                push!(files, ap)
            elseif isdir(ap)
                for (root, dirs, names) in walkdir(ap)
                    filter!(d -> !startswith(d, ".") && d != "node_modules", dirs)
                    for f in names
                        startswith(f, ".") && continue
                        fp = joinpath(root, f)
                        isfile(fp) && push!(files, abspath(fp))
                    end
                end
            end
        end
    end
    return sort!(collect(files))
end
