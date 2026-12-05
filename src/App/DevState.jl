# DevState.jl - Thread-safe dev-server state, snapshots, and agent status API.
#
# Powers:
# - Atomic immutable `ServerSnapshot` reads for HTTP handlers (no torn HTML/JS/WASM/CSS)
# - Per-island compile status, cache-tier telemetry, and error tracking
# - `GET /_therapy/status` and `GET /_therapy/wait?since=<id>&timeout=<s>` JSON endpoints
# - Browser-side WASM runtime trap ingestion (`dev_runtime_error`)
# - Active error replay for newly connected WebSocket clients

using JSON
using SHA

"""
Structured development error surfaced in `/_therapy/status` and the browser overlay.
"""
struct DevError
    kind::String       # "css" | "island_compile" | "ssr" | "reload" | "wasm_runtime" | "config"
    target::String     # island name, route path, or file label
    file::String       # project-relative path (empty if unknown)
    line::Int          # 1-indexed line number (0 if unknown)
    message::String
    stacktrace::String
    timestamp::Float64
end

"""
Latest Tailwind CSS build status in `dev` mode.
"""
mutable struct CssBuildState
    status::Symbol # :disabled | :idle | :building | :ok | :error
    hash::String
    version::Int
    size_bytes::Int
    duration_ms::Float64
    error::Union{Nothing, DevError}
    updated_at::Float64
end

CssBuildState(enabled::Bool) = CssBuildState(
    enabled ? :idle : :disabled,
    "",
    0,
    0,
    0.0,
    nothing,
    0.0,
)

"""
Per-island compilation state and telemetry in `dev` mode.
"""
mutable struct IslandBuildState
    name::String
    key::String # lowercase(name)
    source_file::String
    status::Symbol # :pending | :compiling | :ready | :error
    from_cache::Bool
    cache_tier::String # "" | "tier1" | "tier2" | "live"
    wasm_bytes::Int
    duration_ms::Float64
    cache_key::String
    ssr_hash::String
    error::Union{Nothing, DevError}
    updated_at::Float64
end

IslandBuildState(name::AbstractString, source_file::AbstractString = "") = IslandBuildState(
    String(name),
    lowercase(String(name)),
    String(source_file),
    :pending,
    false,
    "",
    0,
    0.0,
    "",
    "",
    nothing,
    0.0,
)

"""
Immutable snapshot of server routing and compiled assets.
HTTP handlers grab one reference under lock so HTML, JS, `.wasm`, and `.css`
served during concurrent HMR/background builds are always internally consistent.
"""
struct ServerSnapshot
    routes::Vector{Pair{String, Function}}
    compiled_components::Vector{CompiledInteractive}
    wasm_bytes::Dict{String, Vector{UInt8}}
    css_bytes::Vector{UInt8}
    css_version::Int
    tailwind_built::Bool
    island_names::Set{String} # lowercase names of all registered islands
    api_routes::Vector{ApiRoute}
    route_layouts::Dict{String, Vector{Function}}
    route_catch_all_params::Dict{String, Symbol}
    css_asset_path::String
    wasm_asset_urls::Dict{String, String}
end

ServerSnapshot(
    routes::Vector{Pair{String, Function}},
    compiled_components::Vector{CompiledInteractive},
    wasm_bytes::Dict{String, Vector{UInt8}},
    css_bytes::Vector{UInt8},
    css_version::Int,
    tailwind_built::Bool,
    island_names::Set{String},
) = ServerSnapshot(
    routes,
    compiled_components,
    wasm_bytes,
    css_bytes,
    css_version,
    tailwind_built,
    island_names,
    ApiRoute[],
    Dict{String, Vector{Function}}(),
    Dict{String, Symbol}(),
    "/styles.css",
    Dict{String, String}(),
)

ServerSnapshot() = ServerSnapshot(
    Pair{String, Function}[],
    CompiledInteractive[],
    Dict{String, Vector{UInt8}}(),
    UInt8[],
    0,
    false,
    Set{String}(),
)

"""
Thread-safe live state for a running `therapy dev` server.
"""
mutable struct DevState
    lock::ReentrantLock
    build_cond::Threads.Condition
    island_cond::Threads.Condition
    app_root::String
    started_at::Float64
    ready::Bool
    rebuilding::Bool
    build_id::Int
    config_changed::Bool
    config_changed_files::Vector{String}
    css::CssBuildState
    islands::Dict{String, IslandBuildState}
    ssr_errors::Dict{String, DevError}
    reload_errors::Dict{String, DevError}
    config_error::Union{Nothing, DevError}
    runtime_errors::Vector{DevError}
    file_to_islands::Dict{String, Set{String}} # abspath -> Set{lowercase island name}
    static_updated_at::Float64
    last_event::Union{Nothing, Dict{String, Any}}
    snapshot::ServerSnapshot
    ws_count_fn::Function
end

function DevState(
    app_root::AbstractString;
    tailwind_enabled::Bool = true,
    ws_count_fn::Function = ws_connection_count,
)
    lk = ReentrantLock()
    return DevState(
        lk,
        Threads.Condition(lk),
        Threads.Condition(lk),
        abspath(String(app_root)),
        time(),
        false,
        false,
        0,
        false,
        String[],
        CssBuildState(tailwind_enabled),
        Dict{String, IslandBuildState}(),
        Dict{String, DevError}(),
        Dict{String, DevError}(),
        nothing,
        DevError[],
        Dict{String, Set{String}}(),
        0.0,
        nothing,
        ServerSnapshot(),
        ws_count_fn,
    )
end

const _MAX_DEV_RUNTIME_ERRORS = 50

"""
Canonical filesystem path key for cross-platform equality and Dict lookups.
Handles `normpath`, trailing separators, and case-insensitive Windows paths.
"""
function _norm_path_key(path::AbstractString)::String
    isempty(path) && return ""
    p = normpath(abspath(String(path)))
    # Strip trailing separator unless it's a root like "/" or "C:\\"
    while length(p) > 1 && (endswith(p, "/") || endswith(p, "\\"))
        Sys.iswindows() && length(p) == 3 && p[2] == ':' && break
        p = p[1:(prevind(p, lastindex(p)))]
    end
    return Sys.iswindows() ? lowercase(p) : p
end

"""
Format a filesystem path relative to `app_root` using forward slashes without
leaking host paths outside the project.
"""
function _rel_dev_path(app_root::AbstractString, path::AbstractString)::String
    isempty(path) && return ""
    try
        ap_key = _norm_path_key(path)
        ar_key = _norm_path_key(app_root)
        sep = Base.Filesystem.path_separator
        prefix = endswith(ar_key, sep) ? ar_key : ar_key * sep
        if ap_key == ar_key || startswith(ap_key, prefix)
            rel = relpath(normpath(abspath(String(path))), normpath(abspath(String(app_root))))
            return replace(rel, "\\" => "/")
        end
        return basename(String(path))
    catch
        return basename(String(path))
    end
end

"""
Construct a structured `DevError` from a Julia exception and backtrace.
"""
function make_dev_error(
    kind::AbstractString,
    target::AbstractString,
    e,
    bt = nothing;
    app_root::AbstractString = pwd(),
    file::AbstractString = "",
    line::Int = 0,
)::DevError
    msg = try
        sprint(showerror, e)
    catch
        string(e)
    end

    eff_file = String(file)
    eff_line = line
    if isempty(eff_file) && e isa LoadError
        eff_file = string(e.file)
        eff_line = Int(e.line)
    end

    st_str = ""
    if bt !== nothing
        frames = try
            Base.stacktrace(bt)
        catch
            StackTraces.StackFrame[]
        end
        ar_key = _norm_path_key(app_root)
        sep = Base.Filesystem.path_separator
        ar_prefix = endswith(ar_key, sep) ? ar_key : ar_key * sep
        lines = String[]
        max_frames = min(length(frames), 20)
        for i in 1:max_frames
            fr = frames[i]
            f_str = string(fr.file)
            rel_f = isempty(f_str) ? "" : _rel_dev_path(app_root, f_str)
            if isempty(eff_file) && !isempty(f_str) && startswith(_norm_path_key(f_str), ar_prefix)
                eff_file = f_str
                eff_line = Int(fr.line)
            end
            push!(lines, "  [$i] $(fr.func) at $(rel_f):$(fr.line)")
        end
        st_str = join(lines, "\n")
    end

    return DevError(
        String(kind),
        String(target),
        _rel_dev_path(app_root, eff_file),
        eff_line,
        msg,
        st_str,
        time(),
    )
end

function dev_error_to_dict(err::DevError)::Dict{String, Any}
    return Dict{String, Any}(
        "kind" => err.kind,
        "target" => err.target,
        "file" => err.file,
        "line" => err.line,
        "message" => err.message,
        "stacktrace" => err.stacktrace,
        "timestamp" => err.timestamp,
    )
end

"""
Return the current immutable `ServerSnapshot` (lock-protected single reference read).
"""
function current_snapshot(state::DevState)::ServerSnapshot
    lock(state.lock) do
        return state.snapshot
    end
end

"""
Atomically update the `ServerSnapshot` inside `DevState`.
"""
function set_snapshot!(state::DevState, snap::ServerSnapshot)
    lock(state.lock) do
        state.snapshot = snap
    end
    return snap
end

"""
Mark the start of a rebuild cycle.
"""
function dev_begin_rebuild!(state::DevState; event::Union{Nothing, Dict{String, Any}} = nothing)
    lock(state.lock) do
        state.rebuilding = true
        if event !== nothing
            state.last_event = event
        end
    end
    return nothing
end

"""
Mark the end of a rebuild cycle, increment `build_id`, and wake any `/_therapy/wait` waiters.
"""
function dev_end_rebuild!(state::DevState; bump_id::Bool = true)
    lock(state.lock) do
        state.rebuilding = false
        if bump_id
            state.build_id += 1
        end
        notify(state.build_cond; all = true)
    end
    return nothing
end

"""
Record a browser-reported WASM or client runtime error in `DevState`.
"""
function record_runtime_error!(
    state::DevState,
    island::AbstractString,
    message::AbstractString,
    stack::AbstractString = "",
)
    err = DevError(
        "wasm_runtime",
        String(island),
        "",
        0,
        String(message),
        String(stack),
        time(),
    )
    lock(state.lock) do
        push!(state.runtime_errors, err)
        if length(state.runtime_errors) > _MAX_DEV_RUNTIME_ERRORS
            deleteat!(state.runtime_errors, 1:(length(state.runtime_errors) - _MAX_DEV_RUNTIME_ERRORS))
        end
        state.build_id += 1
        notify(state.build_cond; all = true)
    end
    return err
end

"""
Return all active build/compile/CSS/config errors as JSON-ready dicts.
"""
function active_dev_errors(state::DevState)::Vector{Dict{String, Any}}
    lock(state.lock) do
        return _active_dev_errors_unlocked(state)
    end
end

function _active_dev_errors_unlocked(state::DevState)::Vector{Dict{String, Any}}
    errs = Dict{String, Any}[]
    if state.css.error !== nothing
        push!(errs, dev_error_to_dict(state.css.error))
    end
    if state.config_error !== nothing
        push!(errs, dev_error_to_dict(state.config_error))
    end
    for k in sort(collect(keys(state.reload_errors)))
        push!(errs, dev_error_to_dict(state.reload_errors[k]))
    end
    for k in sort(collect(keys(state.islands)))
        ist = state.islands[k]
        if ist.error !== nothing
            push!(errs, dev_error_to_dict(ist.error))
        end
    end
    for k in sort(collect(keys(state.ssr_errors)))
        push!(errs, dev_error_to_dict(state.ssr_errors[k]))
    end
    return errs
end

"""
Serialize the full `DevState` into a clean JSON-ready dictionary for `GET /_therapy/status`.
"""
function dev_state_to_dict(state::DevState)::Dict{String, Any}
    lock(state.lock) do
        islands_dict = Dict{String, Any}()
        all_ready = true
        for k in sort(collect(keys(state.islands)))
            ist = state.islands[k]
            if ist.status != :ready
                all_ready = false
            end
            islands_dict[ist.name] = Dict{String, Any}(
                "name" => ist.name,
                "key" => ist.key,
                "source_file" => ist.source_file,
                "status" => string(ist.status),
                "from_cache" => ist.from_cache,
                "cache_tier" => ist.cache_tier,
                "wasm_bytes" => ist.wasm_bytes,
                "duration_ms" => round(ist.duration_ms; digits = 1),
                "cache_key" => ist.cache_key,
                "updated_at" => ist.updated_at,
                "error" => ist.error === nothing ? nothing : dev_error_to_dict(ist.error),
            )
        end

        active_errs = _active_dev_errors_unlocked(state)
        any_compiling = any(ist -> ist.status in (:pending, :compiling), values(state.islands))

        css_dict = Dict{String, Any}(
            "status" => string(state.css.status),
            "hash" => state.css.hash,
            "version" => state.css.version,
            "size_bytes" => state.css.size_bytes,
            "duration_ms" => round(state.css.duration_ms; digits = 1),
            "updated_at" => state.css.updated_at,
            "error" => state.css.error === nothing ? nothing : dev_error_to_dict(state.css.error),
        )

        return Dict{String, Any}(
            "ok" => isempty(active_errs) && state.ready,
            "ready" => state.ready,
            "rebuilding" => state.rebuilding || any_compiling,
            "islands_ready" => all_ready,
            "build_id" => state.build_id,
            "uptime_s" => round(time() - state.started_at; digits = 2),
            "ws_clients" => state.ws_count_fn(),
            "config_changed" => state.config_changed,
            "config_changed_files" => copy(state.config_changed_files),
            "css" => css_dict,
            "islands" => islands_dict,
            "routes" => String[r.first for r in state.snapshot.routes],
            "active_errors" => active_errs,
            "runtime_errors" => [dev_error_to_dict(e) for e in state.runtime_errors],
            "static_updated_at" => state.static_updated_at,
            "last_event" => state.last_event,
        )
    end
end

"""
Long-poll until `state.build_id > since && !state.rebuilding` (and optionally until
all islands finish compiling), or until `timeout` seconds elapse.
Returns the status dict plus `"timed_out" => Bool`.
"""
function wait_for_dev_build(
    state::DevState;
    since::Int = 0,
    timeout::Float64 = 30.0,
    wait_islands::Bool = false,
)::Dict{String, Any}
    deadline = time() + max(0.05, min(timeout, 120.0))
    timed_out = false

    # Wake condition when deadline expires so wait() never hangs indefinitely
    wake_timer = Timer(max(0.05, deadline - time())) do _
        lock(state.lock) do
            notify(state.build_cond; all = true)
        end
    end

    try
        lock(state.lock) do
            while true
                islands_busy = wait_islands && any(
                    ist -> ist.status in (:pending, :compiling),
                    values(state.islands),
                )
                done = state.build_id > since && !state.rebuilding && !islands_busy
                done && break
                if time() >= deadline
                    timed_out = true
                    break
                end
                wait(state.build_cond)
            end
        end
    finally
        close(wake_timer)
    end

    result = dev_state_to_dict(state)
    result["timed_out"] = timed_out
    return result
end

"""
Record project-local file dependencies for an island so editing a shared helper
invalidates only the islands that depend on it.
"""
function register_island_deps!(
    state::DevState,
    island_key::AbstractString,
    dep_files::AbstractVector{<:AbstractString},
)
    k = lowercase(String(island_key))
    lock(state.lock) do
        # Remove previous entries for this island
        for s in values(state.file_to_islands)
            delete!(s, k)
        end
        for f in dep_files
            isempty(f) && continue
            ap = _norm_path_key(f)
            s = get!(state.file_to_islands, ap, Set{String}())
            push!(s, k)
        end
    end
    return nothing
end

"""
Look up all registered islands affected by changes to `filepath`.
"""
function islands_for_file(state::DevState, filepath::AbstractString)::Vector{String}
    ap = _norm_path_key(filepath)
    lock(state.lock) do
        s = get(state.file_to_islands, ap, nothing)
        s === nothing && return String[]
        return sort!(collect(s))
    end
end
