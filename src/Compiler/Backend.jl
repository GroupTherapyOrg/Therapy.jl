# Backend.jl - Isolated WebAssembly compilation boundary and content-addressed cache.
#
# All calls from Therapy.jl into WasmTarget.jl flow through this file so that
# future WasmTarget releases, Wasm bridge extensions, and Julia WebAssembly
# BinaryPlatforms (https://github.com/JuliaLang/julia/pull/64675) can evolve
# without churning Therapy's island compiler or user-facing APIs.

import SHA
using SHA: sha256, bytes2hex
import TOML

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
`WasmTarget.jl` package sources, and `Therapy.jl` compiler sources. Used as the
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
        compiler_hash = _hash_dir_julia_files(@__DIR__)
        raw = join(
            [
                "therapy-wasm-cache-v1",
                "julia=$(VERSION)",
                "therapy=$(therapy_ver):$(compiler_hash)",
                "wasmtarget=$(wt_ver):$(wt_hash)",
            ],
            "\n",
        )
        _BACKEND_FINGERPRINT_CACHE[] = bytes2hex(sha256(raw))
        return _BACKEND_FINGERPRINT_CACHE[]
    end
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

Delete all cached `.wasm` files in [`wasm_cache_dir`](@ref) and return the
number of removed entries.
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

function _collect_source_files_hash(fns)::String
    files = Set{String}()
    for f in fns
        f === nothing && continue
        try
            for m in methods(f)
                p = String(m.file)
                !isempty(p) && isfile(p) && push!(files, abspath(p))
            end
        catch
        end
    end
    isempty(files) && return "none"
    ctx = SHA.SHA2_256_CTX()
    for p in sort!(collect(files))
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

function _compute_island_cache_key(;
    component_name::AbstractString,
    island_mod_name::Symbol,
    phase2_exprs::Vector{Expr},
    host_modules::Vector{String},
    optimize::Bool,
    opt_level::Symbol,
    platform::WasmPlatformSpec,
    canvas_provider_name::String,
    source_fns::Vector{Any},
    extra_salt::String = "",
)::String
    norm_ir = sprint(show, _normalize_expr_for_hash(phase2_exprs, island_mod_name))
    norm_ir = replace(norm_ir, string(island_mod_name) => "__THERAPY_ISLAND_MOD__")
    norm_ir = replace(norm_ir, r"##_TherapyIsland#\d+" => "__THERAPY_ISLAND_MOD__")
    src_hash = _collect_source_files_hash(source_fns)
    payload = join(
        [
            wasm_backend_fingerprint(),
            wasm_platform_triplet(platform),
            join(platform.features, ","),
            String(component_name),
            join(host_modules, ","),
            string(optimize),
            string(opt_level),
            canvas_provider_name,
            src_hash,
            extra_salt,
            norm_ir,
        ],
        "\0",
    )
    return bytes2hex(sha256(payload))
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

    supports_opt_level = any(methods(WT.compile)) do m
        :opt_level in Base.kwarg_decl(m)
    end
    wasm_bytes = Base.invokelatest() do
        world = Base.get_world_counter()
        kw = supports_opt_level ?
            (; optimize = optimize, opt_level = opt_level, world = world, host_modules = host_modules) :
            (; optimize = optimize, world = world, host_modules = host_modules)
        WT.compile(init_fn, (); kw...)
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
