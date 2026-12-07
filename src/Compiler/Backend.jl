# Backend.jl - Isolated WebAssembly compilation boundary and content-addressed cache.
#
# All calls from Therapy.jl into WasmTarget.jl flow through this file so that
# future WasmTarget releases, Wasm bridge extensions, and Julia WebAssembly
# BinaryPlatforms (https://github.com/JuliaLang/julia/pull/64675) can evolve
# without churning Therapy's island compiler or user-facing APIs.

import SHA
using SHA: sha256, bytes2hex
import TOML
import JSON

"""
    WasmPlatformSpec

Target platform descriptor aligned with Julia's WebAssembly BinaryPlatforms
triplet conventions (`wasm32-unknown-unknown-gc`, `wasm32-wasi-musl-preview2`,
etc.).
"""
struct WasmPlatformSpec
    arch::Symbol
    os::Symbol
    libc::Symbol
    abi::Symbol
    features::Vector{String}
end

function WasmPlatformSpec(;
    arch::Symbol = :wasm32,
    os::Symbol = :unknown,
    libc::Symbol = :unknown,
    abi::Symbol = :gc,
    features::Vector{String} = String["gc", "js-string-builtins"],
)
    return WasmPlatformSpec(arch, os, libc, abi, features)
end

const DEFAULT_WASM_PLATFORM = WasmPlatformSpec()

"""
    wasm_platform_triplet(spec::WasmPlatformSpec = DEFAULT_WASM_PLATFORM) -> String

Format `spec` as a canonical target triplet compatible with Julia's
WebAssembly `BinaryPlatforms` naming (e.g. `"wasm32-unknown-unknown-gc"`).
"""
function wasm_platform_triplet(spec::WasmPlatformSpec = DEFAULT_WASM_PLATFORM)::String
    return "$(spec.arch)-$(spec.os)-$(spec.libc)-$(spec.abi)"
end

"""
    WasmLinkedModule

Metadata slot for sidecar WebAssembly modules (such as future wasm32 JLL
artifacts) linked alongside a compiled Therapy island.
"""
struct WasmLinkedModule
    name::String
    triplet::String
    module_path::String
    imports::Vector{String}
    abi::Symbol
end

"""
    WasmCompileResult

Structured result returned by [`compile_island_wasm`](@ref). Carries the
compiled `.wasm` bytes, target platform metadata, any linked sidecar modules,
and cache status.
"""
struct WasmCompileResult
    wasm::Vector{UInt8}
    platform::WasmPlatformSpec
    linked_modules::Vector{WasmLinkedModule}
    from_cache::Bool
    cache_key::String
end

const _BACKEND_FINGERPRINT_LOCK = ReentrantLock()
const _BACKEND_FINGERPRINT_CACHE = Ref{String}("")
const _PROVIDER_FINGERPRINT_LOCK = ReentrantLock()
const _PROVIDER_FINGERPRINT_CACHE = Dict{Tuple{String, String}, String}()

function _hash_dir_julia_files(root::AbstractString)::String
    isdir(root) || return "missing"
    ctx = SHA.SHA2_256_CTX()
    files = String[]
    for (dir, _, names) in walkdir(root)
        for f in names
            (endswith(f, ".jl") || f == "Project.toml") || continue
            push!(files, joinpath(dir, f))
        end
    end
    sort!(files)
    for path in files
        rel = relpath(path, root)
        SHA.update!(ctx, Vector{UInt8}(codeunits(rel)))
        SHA.update!(ctx, UInt8[0x00])
        try
            SHA.update!(ctx, read(path))
        catch
        end
        SHA.update!(ctx, UInt8[0x00])
    end
    return bytes2hex(SHA.digest!(ctx))
end

function _pkg_version_from_dir(pkg_root::Union{String, Nothing})::String
    pkg_root === nothing && return "unknown"
    proj = joinpath(pkg_root, "Project.toml")
    isfile(proj) || return "unknown"
    try
        d = TOML.parsefile(proj)
        return string(get(d, "version", "unknown"))
    catch
        return "unknown"
    end
end

"""
    wasm_backend_fingerprint() -> String

Return a deterministic SHA-256 fingerprint of the active Julia version,
`WasmTarget.jl` package sources, and `Therapy.jl` sources. Used as the
toolchain salt for content-addressed island `.wasm` caching.
"""
function wasm_backend_fingerprint()::String
    lock(_BACKEND_FINGERPRINT_LOCK) do
        if !isempty(_BACKEND_FINGERPRINT_CACHE[])
            return _BACKEND_FINGERPRINT_CACHE[]
        end
        wt_dir = pkgdir(WT)
        wt_ver = _pkg_version_from_dir(wt_dir)
        wt_hash = wt_dir === nothing ? "unknown" : _hash_dir_julia_files(joinpath(wt_dir, "src"))
        therapy_dir = dirname(dirname(@__DIR__))
        therapy_ver = _pkg_version_from_dir(therapy_dir)
        therapy_src_hash = _hash_dir_julia_files(joinpath(therapy_dir, "src"))
        raw = join(
            [
                "therapy-wasm-cache-v2",
                "julia=$(VERSION)",
                "therapy=$(therapy_ver):$(therapy_src_hash)",
                "wasmtarget=$(wt_ver):$(wt_hash)",
            ],
            "\n",
        )
        _BACKEND_FINGERPRINT_CACHE[] = bytes2hex(sha256(raw))
        return _BACKEND_FINGERPRINT_CACHE[]
    end
end

"""
Return a cached SHA-256 fingerprint for the active CanvasProvider (e.g. WasmMakie).
"""
function _canvas_provider_fingerprint(cp)::String
    cp === nothing && return "none"
    cp_mod = parentmodule(typeof(cp.import_specs))
    cp_dir = pkgdir(cp_mod)
    key = (String(cp.name), cp_dir === nothing ? "" : String(cp_dir))
    return lock(_PROVIDER_FINGERPRINT_LOCK) do
        get!(_PROVIDER_FINGERPRINT_CACHE, key) do
            ver = _pkg_version_from_dir(cp_dir)
            src_hash = cp_dir === nothing ? "none" : _hash_dir_julia_files(joinpath(cp_dir, "src"))
            string(cp.name, ":", ver, ":", src_hash)
        end
    end
end

"""
Compute a deterministic SHA-256 fingerprint for all active `HostExtension`s,
covering extension names, host modules, `runtime_js()` output, callback
defining source files, and every declared `watch_files` / `watch_paths` entry.
"""
function _host_extensions_fingerprint(exts::AbstractVector{HostExtension})::String
    isempty(exts) && return "none"
    ctx = SHA.SHA2_256_CTX()
    for ext in exts
        SHA.update!(ctx, Vector{UInt8}(codeunits(ext.name)))
        SHA.update!(ctx, UInt8[0x00])
        SHA.update!(ctx, Vector{UInt8}(codeunits(join(ext.host_modules, ","))))
        SHA.update!(ctx, UInt8[0x00])
        # Hash runtime_js() output so dynamic or file-backed runtime JS changes invalidate caches
        rjs = try
            String(Base.invokelatest(ext.runtime_js))
        catch
            "__runtime_js_err__"
        end
        SHA.update!(ctx, sha256(rjs))
        SHA.update!(ctx, UInt8[0x00])
        # Hash defining source files of extension callbacks
        cb_files = Set{String}()
        for fn in (ext.runtime_js, ext.phase2_exprs, ext.hydrate_js)
            try
                for m in Base.invokelatest(methods, fn)
                    f = String(m.file)
                    !isempty(f) && isfile(f) && push!(cb_files, abspath(f))
                end
            catch
            end
        end
        for f in sort!(collect(cb_files))
            SHA.update!(ctx, Vector{UInt8}(codeunits(f)))
            SHA.update!(ctx, UInt8[0x00])
            try
                SHA.update!(ctx, read(f))
            catch
            end
            SHA.update!(ctx, UInt8[0x00])
        end
        # Hash all declared watch_files (both existing files/dirs and missing sentinels)
        for p in sort(ext.watch_files)
            ap = abspath(p)
            if isfile(ap)
                SHA.update!(ctx, Vector{UInt8}(codeunits("file:" * ap)))
                SHA.update!(ctx, UInt8[0x00])
                try
                    SHA.update!(ctx, read(ap))
                catch
                end
                SHA.update!(ctx, UInt8[0x00])
            elseif isdir(ap)
                SHA.update!(ctx, Vector{UInt8}(codeunits("dir:" * ap)))
                SHA.update!(ctx, UInt8[0x00])
                dir_files = String[]
                for (root, dirs, names) in walkdir(ap)
                    filter!(d -> !startswith(d, ".") && d != "node_modules", dirs)
                    for nm in names
                        startswith(nm, ".") && continue
                        fp = joinpath(root, nm)
                        isfile(fp) && push!(dir_files, abspath(fp))
                    end
                end
                sort!(dir_files)
                for fp in dir_files
                    SHA.update!(ctx, Vector{UInt8}(codeunits(relpath(fp, ap))))
                    SHA.update!(ctx, UInt8[0x00])
                    try
                        SHA.update!(ctx, read(fp))
                    catch
                    end
                    SHA.update!(ctx, UInt8[0x00])
                end
            else
                SHA.update!(ctx, Vector{UInt8}(codeunits("missing:" * ap)))
                SHA.update!(ctx, UInt8[0x00])
            end
        end
    end
    return bytes2hex(SHA.digest!(ctx))
end

"""
Hash active Julia environment Project.toml + Manifest.toml (if present) so
dependency upgrades invalidate pre-analysis caches.
"""
function _active_env_fingerprint()::String
    proj = Base.active_project()
    (proj === nothing || !isfile(proj)) && return "none"
    env_dir = dirname(proj)
    ver_manifest = joinpath(env_dir, "Manifest-v$(VERSION.major).$(VERSION.minor).toml")
    ctx = SHA.SHA2_256_CTX()
    for path in (proj, ver_manifest, joinpath(env_dir, "Manifest.toml"))
        isfile(path) || continue
        SHA.update!(ctx, Vector{UInt8}(codeunits(basename(path))))
        SHA.update!(ctx, UInt8[0x00])
        try
            SHA.update!(ctx, read(path))
        catch
        end
        SHA.update!(ctx, UInt8[0x00])
    end
    return bytes2hex(SHA.digest!(ctx))
end

"""
    wasm_cache_dir() -> Union{String, Nothing}

Resolve the on-disk directory used for content-addressed island `.wasm`
caching, or `nothing` if caching is disabled (`THERAPY_CACHE=0`).

Honors `THERAPY_CACHE_DIR` when set; otherwise defaults to a scratch directory
under the primary Julia depot so user repositories stay clean.
"""
function wasm_cache_dir()::Union{String, Nothing}
    flag = lowercase(strip(get(ENV, "THERAPY_CACHE", "1")))
    flag in ("0", "false", "no", "off") && return nothing
    explicit = strip(get(ENV, "THERAPY_CACHE_DIR", ""))
    if !isempty(explicit)
        return abspath(explicit)
    end
    depot = isempty(Base.DEPOT_PATH) ? tempdir() : first(Base.DEPOT_PATH)
    return joinpath(depot, "therapy-wasm-cache")
end

"""
    clear_wasm_cache!() -> Int

Delete all cached `.wasm` files (and any pre-analysis island cache metadata) in
[`wasm_cache_dir`](@ref) and return the number of removed `.wasm` entries.
"""
function clear_wasm_cache!()::Int
    dir = wasm_cache_dir()
    (dir === nothing || !isdir(dir)) && return 0
    removed = 0
    for f in readdir(dir; join = true)
        endswith(f, ".wasm") || continue
        try
            rm(f; force = true)
            removed += 1
        catch
        end
    end
    tier1_dir = joinpath(dir, "islands")
    if isdir(tier1_dir)
        try
            rm(tier1_dir; recursive = true, force = true)
        catch
        end
    end
    return removed
end

function _normalize_expr_for_hash(ex, island_mod_name::Symbol)
    if ex isa LineNumberNode
        return nothing
    elseif ex isa Symbol
        return ex === island_mod_name ? :__THERAPY_ISLAND_MOD__ : ex
    elseif ex isa Module
        return nameof(ex) === island_mod_name ? :__THERAPY_ISLAND_MOD__ : nameof(ex)
    elseif ex isa Expr
        args = Any[]
        for a in ex.args
            a isa LineNumberNode && continue
            push!(args, _normalize_expr_for_hash(a, island_mod_name))
        end
        return Expr(ex.head, args...)
    elseif ex isa Vector
        return Any[_normalize_expr_for_hash(a, island_mod_name) for a in ex]
    elseif ex isa Tuple
        return Tuple(_normalize_expr_for_hash(a, island_mod_name) for a in ex)
    else
        return ex
    end
end

"""
Deterministically alpha-rename Julia anonymous closure gensyms (`var"#12#15"`,
`#12#15`) in first-seen order (`__CLOSURE_1__`, `__CLOSURE_2__`, ...).

This prevents unrelated edits or process restarts (which shift Julia's module-wide
anonymous closure counter) from busting untouched island caches, while preserving
distinct closure identities and sensitivity to swapped handlers/effects.
"""
function _alpha_rename_closures(s::AbstractString)::String
    mapping = Dict{String, String}()
    next_id = Ref(0)
    pattern = r"(?:var\"#\d+(?:#\d+)*\"|(?<![A-Za-z0-9_])#\d+(?:#\d+)+)"
    return replace(String(s), pattern => function (tok)
        get!(mapping, String(tok)) do
            next_id[] += 1
            "__CLOSURE_$(next_id[])__"
        end
    end)
end

function _collect_globalrefs!(refs::Set{GlobalRef}, ex)
    if ex isa GlobalRef
        push!(refs, ex)
    elseif ex isa Expr
        for a in ex.args
            _collect_globalrefs!(refs, a)
        end
    elseif ex isa Core.CodeInfo
        for stmt in ex.code
            _collect_globalrefs!(refs, stmt)
        end
    end
    return nothing
end

"""
Collect sorted absolute paths of all source files defining `fns` and any
project-local helper functions in the same application module transitively
referenced by their lowered IR. Stops at external packages (`Base`, `Core`,
`Therapy`, `WasmMakie`, etc.) so discovery completes in <1ms.
"""
function _path_within_dir(path::AbstractString, dir::AbstractString)::Bool
    (isempty(path) || isempty(dir)) && return false
    ap = normpath(abspath(String(path)))
    ad = normpath(abspath(String(dir)))
    if Sys.iswindows()
        ap = lowercase(ap)
        ad = lowercase(ad)
    end
    ap == ad && return true
    prefix = joinpath(ad, "")
    return startswith(ap, prefix)
end

"""
Return `true` when `p` resides strictly inside `proj_root` (enforcing a trailing
path separator so sibling directories sharing a string prefix never false-match)
and outside Julia's stdlib and depot package trees.
"""
function _is_project_local_file(
    p::AbstractString,
    proj_root::AbstractString;
    stdlib_dir::AbstractString = abspath(Sys.STDLIB),
    depot_pkgs::AbstractVector{<:AbstractString} = String[
        abspath(joinpath(d, "packages")) for d in Base.DEPOT_PATH if !isempty(d)
    ],
)::Bool
    isempty(p) && return false
    _path_within_dir(p, stdlib_dir) && return false
    for dp in depot_pkgs
        _path_within_dir(p, dp) && return false
    end
    !isempty(proj_root) && return _path_within_dir(p, proj_root)
    return false
end

function _collect_source_files(fns; extra_files::AbstractVector{<:AbstractString} = String[])::Vector{String}
    files = Set{String}()
    for f in extra_files
        isempty(f) && continue
        isfile(f) && push!(files, abspath(String(f)))
    end

    # Identify user application modules from input functions and active project root
    app_mods = Set{Module}()
    for f in fns
        f === nothing && continue
        try
            pm = parentmodule(typeof(f))
            if pm !== Base && pm !== Core && pm !== @__MODULE__
                push!(app_mods, pm)
            end
        catch
        end
    end

    proj_file = Base.active_project()
    proj_root = (proj_file !== nothing && isfile(proj_file)) ? abspath(dirname(proj_file)) : ""
    stdlib_dir = abspath(Sys.STDLIB)
    depot_pkgs = String[abspath(joinpath(d, "packages")) for d in Base.DEPOT_PATH if !isempty(d)]

    _is_local_file(p::AbstractString)::Bool = _is_project_local_file(
        p,
        proj_root;
        stdlib_dir = stdlib_dir,
        depot_pkgs = depot_pkgs,
    )

    function _is_local_module(mod::Module)::Bool
        (mod === Base || mod === Core || mod === @__MODULE__) && return false
        mod in app_mods && return true
        pdir = try
            pkgdir(mod)
        catch
            nothing
        end
        if pdir !== nothing
            return _is_local_file(String(pdir))
        end
        return false
    end

    queue = Any[f for f in fns if f !== nothing]
    visited = Set{UInt}()
    max_walk = 256
    walked = 0

    while !isempty(queue) && walked < max_walk
        fn = popfirst!(queue)
        oid = objectid(fn)
        oid in visited && continue
        push!(visited, oid)
        walked += 1

        # Record defining file(s) of this function's methods (invokelatest for Julia 1.12 world-age safety)
        fn_has_local_file = false
        try
            for m in Base.invokelatest(methods, fn)
                p = String(m.file)
                if !isempty(p) && isfile(p)
                    ap = abspath(p)
                    push!(files, ap)
                    if _is_local_file(ap)
                        fn_has_local_file = true
                    end
                end
            end
        catch
        end

        # Walk lowered IR for functions in user app modules or project-local files
        fn_mod = try
            parentmodule(typeof(fn))
        catch
            nothing
        end
        if fn_mod !== nothing && (fn_mod in app_mods || fn_has_local_file || _is_local_module(fn_mod))
            # Check captured closure fields for function values
            try
                T = typeof(fn)
                for fname in fieldnames(T)
                    isdefined(fn, fname) || continue
                    fv = getfield(fn, fname)
                    if fv isa Function && !(objectid(fv) in visited)
                        push!(queue, fv)
                    end
                end
            catch
            end

            # Walk lowered IR for same-module and project-local helper calls.
            # Use Base.invokelatest around code_lowered, isdefined, getfield, and
            # methods so Julia 1.12 never emits binding world-age warnings for
            # dynamically included islands or Revise reloads.
            try
                lowered = Base.invokelatest(Base.code_lowered, fn)
                grefs = Set{GlobalRef}()
                for ci in lowered
                    _collect_globalrefs!(grefs, ci)
                end
                for gr in grefs
                    (gr.mod === Base || gr.mod === Core || gr.mod === @__MODULE__) && continue
                    Base.invokelatest(isdefined, gr.mod, gr.name) || continue
                    val = Base.invokelatest(getfield, gr.mod, gr.name)
                    if val isa Function && !(objectid(val) in visited)
                        if gr.mod === fn_mod || gr.mod in app_mods || _is_local_module(gr.mod)
                            push!(queue, val)
                        else
                            # Also capture project-local helper functions from sibling modules
                            try
                                for m in Base.invokelatest(methods, val)
                                    mp = String(m.file)
                                    if !isempty(mp) && isfile(mp) && _is_local_file(mp)
                                        push!(queue, val)
                                        break
                                    end
                                end
                            catch
                            end
                        end
                    end
                end
            catch
            end
        end
    end

    return sort!(collect(files))
end

function _hash_file_list(files::AbstractVector{<:AbstractString})::String
    isempty(files) && return "none"
    ctx = SHA.SHA2_256_CTX()
    for p in sort(String[abspath(String(f)) for f in files if isfile(f)])
        SHA.update!(ctx, Vector{UInt8}(codeunits(basename(p))))
        SHA.update!(ctx, UInt8[0x00])
        try
            SHA.update!(ctx, read(p))
        catch
        end
        SHA.update!(ctx, UInt8[0x00])
    end
    return bytes2hex(SHA.digest!(ctx))
end

function _collect_source_files_hash(fns; extra_files::AbstractVector{<:AbstractString} = String[])::String
    return _hash_file_list(_collect_source_files(fns; extra_files = extra_files))
end

function _compute_island_cache_key(;
    component_name::AbstractString,
    island_mod_name::Symbol,
    phase2_exprs::Vector{Expr},
    keep_exprs::Vector{Expr} = Expr[],
    host_modules::Vector{String},
    host_extensions_desc::String = "",
    optimize::Bool,
    opt_level::Symbol,
    exception_mode::Symbol = :values,
    platform::WasmPlatformSpec,
    canvas_provider_name::String,
    source_fns::Vector{Any},
    extra_files::Vector{String} = String[],
    extra_salt::String = "",
)::String
    norm_ir = sprint(show, _normalize_expr_for_hash(phase2_exprs, island_mod_name))
    norm_ir = replace(norm_ir, string(island_mod_name) => "__THERAPY_ISLAND_MOD__")
    norm_ir = replace(norm_ir, r"##_TherapyIsland#\d+" => "__THERAPY_ISLAND_MOD__")
    norm_ir = _alpha_rename_closures(norm_ir)
    norm_keep = if isempty(keep_exprs)
        ""
    else
        k = sprint(show, _normalize_expr_for_hash(keep_exprs, island_mod_name))
        k = replace(k, string(island_mod_name) => "__THERAPY_ISLAND_MOD__")
        k = replace(k, r"##_TherapyIsland#\d+" => "__THERAPY_ISLAND_MOD__")
        _alpha_rename_closures(k)
    end
    src_hash = _collect_source_files_hash(source_fns; extra_files = extra_files)
    payload = join(
        [
            wasm_backend_fingerprint(),
            wasm_platform_triplet(platform),
            join(platform.features, ","),
            String(component_name),
            join(host_modules, ","),
            host_extensions_desc,
            string(optimize),
            string(opt_level),
            string(exception_mode),
            canvas_provider_name,
            src_hash,
            extra_salt,
            norm_keep,
            norm_ir,
        ],
        "\0",
    )
    return bytes2hex(sha256(payload))
end

# ─── Tier-1 Pre-Analysis Island Cache (sub-ms cold boot hits) ───

const _TIER1_WASM_URL_PLACEHOLDER = "__THERAPY_TIER1_WASM_URL__"

function _compute_tier1_island_key(;
    component_name::AbstractString,
    island_def::IslandDef,
    prop_kwargs,
    optimize_wasm::Bool,
    opt_level::Symbol,
    exception_mode::Symbol = :values,
    batch_for::Bool,
    effective_hydrate::Symbol,
    streaming_wasm::Bool,
    canvas_provider_desc::String,
    host_extensions_desc::String = "",
    platform::WasmPlatformSpec = DEFAULT_WASM_PLATFORM,
)::String
    meta_salt = sprint() do io
        print(io, "tier1-v2\0")
        print(io, wasm_backend_fingerprint(), "\0")
        print(io, _active_env_fingerprint(), "\0")
        print(io, canvas_provider_desc, "\0")
        print(io, host_extensions_desc, "\0")
        print(io, wasm_platform_triplet(platform), "\0")
        print(io, join(platform.features, ","), "\0")
        print(io, component_name, "\0")
        print(io, island_def.has_children, "\0")
        show(io, island_def.prop_names)
        print(io, "\0")
        show(io, island_def.prop_types)
        print(io, "\0")
        show(io, prop_kwargs)
        print(io, "\0")
        print(io, optimize_wasm, ":", opt_level, ":", exception_mode, ":", batch_for, ":", effective_hydrate, ":", streaming_wasm, "\0")
        show(io, _normalize_expr_for_hash(island_def.body, :__NONE__))
    end
    return bytes2hex(sha256(meta_salt))
end

function _read_tier1_island_cache(
    t1_key::String,
    wasm_url::Union{String, Nothing},
)
    dir = wasm_cache_dir()
    dir === nothing && return nothing
    meta_path = joinpath(dir, "islands", "$(t1_key).json")
    isfile(meta_path) || return nothing

    meta = try
        JSON.parsefile(meta_path)
    catch
        return nothing
    end
    meta isa AbstractDict || return nothing

    # Verify every recorded source dependency file still exists and matches its SHA-256
    dep_hashes = get(meta, "dep_hashes", nothing)
    (dep_hashes isa AbstractDict && !isempty(dep_hashes)) || return nothing
    dep_files = String[]
    for (fpath, expected_sha) in dep_hashes
        p = String(fpath)
        isfile(p) || return nothing
        actual_sha = try
            bytes2hex(sha256(read(p)))
        catch
            return nothing
        end
        actual_sha == String(expected_sha) || return nothing
        push!(dep_files, p)
    end
    sort!(dep_files)

    wasm_key = String(get(meta, "wasm_key", ""))
    isempty(wasm_key) && return nothing
    wasm_bytes = _read_cached_wasm(wasm_key)
    wasm_bytes === nothing && return nothing

    js_template = String(get(meta, "js", ""))
    isempty(js_template) && return nothing
    js = if wasm_url !== nothing
        replace(js_template, _TIER1_WASM_URL_PLACEHOLDER => _esc_js_str(wasm_url))
    else
        js_template
    end

    out = IslandJSOutput(
        js,
        String(get(meta, "component_name", "")),
        Int(get(meta, "n_signals", 0)),
        Int(get(meta, "n_handlers", 0)),
        length(wasm_bytes),
        wasm_bytes,
    )
    return (output = out, dep_files = dep_files, cache_key = wasm_key)
end

function _write_tier1_island_cache(
    t1_key::String,
    out,
    wasm_key::String,
    wasm_url::Union{String, Nothing},
    dep_files::Vector{String},
)
    dir = wasm_cache_dir()
    (dir === nothing || isempty(dep_files) || isempty(wasm_key)) && return nothing
    try
        dep_hashes = Dict{String, String}()
        for f in dep_files
            isfile(f) || continue
            ap = abspath(f)
            dep_hashes[ap] = bytes2hex(sha256(read(ap)))
        end
        isempty(dep_hashes) && return nothing

        js_template = if wasm_url !== nothing
            replace(out.js, _esc_js_str(wasm_url) => _TIER1_WASM_URL_PLACEHOLDER)
        else
            out.js
        end

        meta_dir = joinpath(dir, "islands")
        mkpath(meta_dir)
        dest = joinpath(meta_dir, "$(t1_key).json")
        tmp = joinpath(meta_dir, ".$(t1_key).$(getpid()).tmp")
        payload = Dict{String, Any}(
            "component_name" => out.component_name,
            "n_signals" => out.n_signals,
            "n_handlers" => out.n_handlers,
            "wasm_size" => out.wasm_size,
            "wasm_key" => wasm_key,
            "dep_hashes" => dep_hashes,
            "js" => js_template,
        )
        write(tmp, JSON.json(payload))
        mv(tmp, dest; force = true)
    catch
        # Caching is strictly best-effort and must never break a build.
    end
    return nothing
end

function _read_cached_wasm(cache_key::String)::Union{Vector{UInt8}, Nothing}
    dir = wasm_cache_dir()
    dir === nothing && return nothing
    path = joinpath(dir, "$(cache_key).wasm")
    isfile(path) || return nothing
    try
        bytes = read(path)
        # Validate WebAssembly binary magic header (\0asm)
        if length(bytes) >= 8 &&
           bytes[1] == 0x00 &&
           bytes[2] == 0x61 &&
           bytes[3] == 0x73 &&
           bytes[4] == 0x6d
            return bytes
        end
    catch
    end
    return nothing
end

function _write_cached_wasm(cache_key::String, bytes::Vector{UInt8})
    dir = wasm_cache_dir()
    dir === nothing && return nothing
    try
        mkpath(dir)
        dest = joinpath(dir, "$(cache_key).wasm")
        tmp = joinpath(dir, ".$(cache_key).$(getpid()).tmp")
        write(tmp, bytes)
        mv(tmp, dest; force = true)
    catch
        # Caching is strictly best-effort and must never break a build.
    end
    return nothing
end

"""
    compile_island_wasm(init_fn::Function; kwargs...) -> WasmCompileResult

Compile an island's `_init` entrypoint to WebAssembly bytes via the active
`WasmTarget.jl` backend, using content-addressed on-disk caching when a
`cache_key` is provided.
"""
function compile_island_wasm(
    init_fn::Function;
    optimize::Bool = true,
    opt_level::Symbol = :Os,
    host_modules::Vector{String} = String["dom"],
    platform::WasmPlatformSpec = DEFAULT_WASM_PLATFORM,
    cache_key::String = "",
    exception_mode::Symbol = :values,
    ir_cache::Bool = true,
)::WasmCompileResult
    if !isempty(cache_key)
        cached = _read_cached_wasm(cache_key)
        if cached !== nothing
            return WasmCompileResult(
                cached,
                platform,
                WasmLinkedModule[],
                true,
                cache_key,
            )
        end
    end

    supports_config = isdefined(WT, :Config) && isdefined(WT, :Entry)
    supports_opt_level = any(methods(WT.compile)) do m
        :opt_level in Base.kwarg_decl(m)
    end
    wasm_bytes = Base.invokelatest() do
        world = Base.get_world_counter()
        if supports_config
            cfg = WT.Config(;
                optimize = optimize,
                opt_level = opt_level,
                host_modules = host_modules,
                world = world,
                exception_mode = exception_mode,
                ir_cache = ir_cache,
            )
            args = (WT.Entry[WT.Entry(init_fn, ())],)
            kw = (; config = cfg)
        else
            args = (init_fn, ())
            kw = supports_opt_level ?
                (; optimize = optimize, opt_level = opt_level, world = world, host_modules = host_modules) :
                (; optimize = optimize, world = world, host_modules = host_modules)
        end
        WT.compile(args...; kw...)
    end

    if !isempty(cache_key)
        _write_cached_wasm(cache_key, wasm_bytes)
    end

    return WasmCompileResult(
        wasm_bytes,
        platform,
        WasmLinkedModule[],
        false,
        cache_key,
    )
end
