# StaticFiles.jl - O(1) static file serving with ETag/304, HTTP Range/206, and asset_url
#
# Direct port of Oxygen.jl's staticfiles / dynamicfiles helpers, enhanced with:
#   - O(1) Dict mount lookup via `find_static_mount(app, path)`
#   - ETag generation (mtime + size weak ETag, or content SHA-256 for loadfile)
#     and RFC 9110 `If-None-Match` -> `304 Not Modified` handling
#   - `Accept-Ranges: bytes` and RFC 9110 `Range: bytes=start-end` -> `206 Partial Content`
#     (with direct disk seek+read for uncached large binary assets and `416` on unsatisfiable ranges)
#   - `asset_url` helper for cache-busted asset paths
#
# Precedence: app.routes is checked BEFORE app.static_mounts so any explicit
# page route wins a conflict (matching Oxygen's HTTP.Router semantics).

using HTTP
using MIMEs
using SHA

# --- Internal helpers (ported from Oxygen) -----------------------------------

"""
    _sf_getfiles(folder::String) -> Vector{String}

Return all files inside a folder (searches nested folders).
Direct port of Oxygen.jl/src/utilities/fileutil.jl `getfiles`.
"""
function _sf_getfiles(folder::String)
    target_files::Array{String} = []
    for (root, _, files) in walkdir(folder)
        for f in files
            push!(target_files, joinpath(root, f))
        end
    end
    return target_files
end

"""
    _sf_iteratefiles(func::Function, folder::String)

Walk through all files in a directory and apply a function to each file.
Direct port of Oxygen.jl/src/utilities/fileutil.jl `iteratefiles`.
"""
function _sf_iteratefiles(func::Function, folder::String)
    for filepath in _sf_getfiles(folder)
        func(filepath)
    end
end

"""
Helper that returns everything before a designated substring.
Direct port of Oxygen.jl/src/utilities/fileutil.jl `getbefore`.
"""
function _sf_getbefore(input::String, target)::String
    result = findfirst(target, input)
    index = first(result) - 1
    return input[begin:index]
end

"""
    mountfolder(folder::String, mountdir::String, addroute)

Discover files under `folder` and register each one under `mountdir`
via the user-supplied `addroute(currentroute, filepath)` callback.
Index.html files are also registered at the bare directory path
(e.g. `docs/index.html` -> `/docs` AND `/docs/index.html`).

Direct port of Oxygen.jl/src/utilities/fileutil.jl `mountfolder`.
"""
function mountfolder(folder::String, mountdir::String, addroute)
    separator = Base.Filesystem.path_separator

    # track all registered paths
    paths = Dict{String, Bool}()

    _sf_iteratefiles(folder) do filepath
        # remove the first occurrence of the root folder from the filepath before "mounting"
        cleanedmountpath = replace(filepath, "$(folder)$(separator)" => "", count = 1)

        # make sure to replace any system path separator with "/"
        cleanedmountpath = replace(cleanedmountpath, separator => "/")

        # generate the path to mount the file to
        mountpath = mountdir == "/" ||
            isnothing(mountdir) ||
            isempty(mountdir) ||
            all(isspace, mountdir) ?
            "/$cleanedmountpath" :
            "/$mountdir/$cleanedmountpath"

        paths[mountpath] = true
        # register the file route
        addroute(mountpath, filepath)

        # also register file to the root of each subpath if this file is an index.html
        if endswith(mountpath, "/index.html")
            # add the route without the trailing "/index.html"
            bare_path = _sf_getbefore(mountpath, "/index.html")
            paths[bare_path] = true
            addroute(bare_path, filepath)
        end
    end
end

# --- ETag and HTTP Range helpers (RFC 9110) ----------------------------------

function _to_byte_vector(data)::Vector{UInt8}
    if data isa Vector{UInt8}
        return data
    elseif data isa AbstractVector{UInt8}
        return Vector{UInt8}(data)
    elseif data isa AbstractString
        return Vector{UInt8}(codeunits(String(data)))
    else
        return Vector{UInt8}(codeunits(string(data)))
    end
end

"""
Compute a deterministic weak ETag from file size and modification timestamp
(`W/"<hex-size>-<hex-mtime-ms>"`), or a strong SHA-256 ETag when transformed
bytes are provided without a direct disk mapping.
"""
function _compute_etag(
    filepath::AbstractString;
    content_bytes::Union{Nothing, Vector{UInt8}} = nothing,
    strong_from_bytes::Bool = false,
)::String
    if !strong_from_bytes && isfile(filepath)
        st = stat(filepath)
        mtime_ms = round(Int64, st.mtime * 1000.0)
        return "W/\"$(string(st.size; base = 16))-$(string(mtime_ms; base = 16))\""
    end
    if content_bytes !== nothing
        digest = bytes2hex(sha256(content_bytes))
        return "\"$(digest[1:16])\""
    end
    return "W/\"0-0\""
end

function _strip_weak_etag(tag::AbstractString)::String
    s = strip(String(tag))
    if startswith(s, "W/") || startswith(s, "w/")
        return strip(s[3:end])
    end
    return s
end

"""
Weak ETag comparison per RFC 9110 Section 13.1.2 for `If-None-Match` on GET/HEAD.
Supports wildcard `*` and comma-separated ETag lists.
"""
function _etag_matches(if_none_match::AbstractString, etag::AbstractString)::Bool
    raw = strip(String(if_none_match))
    isempty(raw) && return false
    raw == "*" && return true
    target = _strip_weak_etag(etag)
    isempty(target) && return false
    for part in split(raw, ',')
        if _strip_weak_etag(part) == target
            return true
        end
    end
    return false
end

function _is_strong_etag(tag::AbstractString)::Bool
    s = strip(String(tag))
    length(s) >= 2 || return false
    (first(s) == '"' && last(s) == '"') || return false
    inner = SubString(s, nextind(s, firstindex(s)), prevind(s, lastindex(s)))
    return !occursin('"', inner)
end

"""
Strong ETag comparison per RFC 9110 Section 8.8.3.2 and Section 13.1.5 for
`If-Range`. Both validators must be strong entity-tags (quoted, without a `W/`
prefix) and match byte-for-byte. Rejects weak ETags (`W/...`), `*`, and lists.
"""
function _etag_strong_matches(if_range::AbstractString, etag::AbstractString)::Bool
    a = strip(String(if_range))
    b = strip(String(etag))
    (_is_strong_etag(a) && _is_strong_etag(b)) || return false
    return a == b
end

"""
Parse a single RFC 9110 `Range: bytes=...` header value against `total_len`.
Returns:
- `(start_byte::Int, end_byte::Int)` (0-indexed inclusive) for a satisfiable byte range
- `:unsatisfiable` when the byte range cannot be satisfied (respond with 416)
- `nothing` when the header is missing, non-byte, or multi-range (serve full 200)
"""
function _parse_byte_range(
    range_header::AbstractString,
    total_len::Int,
)::Union{Tuple{Int, Int}, Symbol, Nothing}
    raw = strip(String(range_header))
    isempty(raw) && return nothing
    length(raw) < 6 && return nothing
    lowercase(raw[1:6]) == "bytes=" || return nothing
    spec = strip(raw[7:end])
    isempty(spec) && return nothing
    # Multi-range requests (comma-separated) fall back to full 200 response per RFC 9110
    occursin(',', spec) && return nothing
    dash = findfirst('-', spec)
    dash === nothing && return nothing

    start_str = strip(spec[1:(dash - 1)])
    end_str = strip(spec[(dash + 1):end])

    if isempty(start_str) && isempty(end_str)
        return :unsatisfiable
    end

    if total_len <= 0
        return :unsatisfiable
    end

    if isempty(start_str)
        # Suffix byte range: bytes=-N (last N bytes)
        suffix = tryparse(Int, end_str)
        (suffix === nothing || suffix <= 0) && return :unsatisfiable
        start_b = max(0, total_len - suffix)
        end_b = total_len - 1
        return (start_b, end_b)
    end

    start_b = tryparse(Int, start_str)
    (start_b === nothing || start_b < 0) && return :unsatisfiable
    start_b >= total_len && return :unsatisfiable

    if isempty(end_str)
        # Open-ended byte range: bytes=start-
        return (start_b, total_len - 1)
    end

    end_b = tryparse(Int, end_str)
    (end_b === nothing || end_b < start_b) && return :unsatisfiable
    end_b = min(end_b, total_len - 1)
    return (start_b, end_b)
end

function _read_file_slice(filepath::AbstractString, start_b::Int, len::Int)::Vector{UInt8}
    len <= 0 && return UInt8[]
    open(filepath, "r") do io
        seek(io, start_b)
        return read(io, len)
    end
end

function _copy_headers(headers)::Vector{Pair{String, String}}
    return Pair{String, String}[
        Pair{String, String}(string(p[1]), string(p[2]))
        for p in headers
    ]
end

"""
    file(filepath::String; loadfile=nothing, status=200, headers=[]) -> HTTP.Response

Read a file and return an `HTTP.Response`. `Content-Type` is inferred from
the path extension via MIMEs.jl (defaults to `application/octet-stream`).
Includes `Content-Length`, `Accept-Ranges: bytes`, and `ETag` headers.
"""
function file(
    filepath::String;
    loadfile = nothing,
    status::Int = 200,
    headers = [],
)::HTTP.Response
    has_loadfile = !isnothing(loadfile)
    bytes = has_loadfile ? _to_byte_vector(loadfile(filepath)) : read(filepath)
    content_length = string(length(bytes))
    content_type = mime_from_path(filepath, MIME"application/octet-stream"()) |>
        contenttype_from_mime
    etag = _compute_etag(filepath; content_bytes = bytes, strong_from_bytes = has_loadfile)
    response = HTTP.Response(status, _copy_headers(headers), body = bytes)
    HTTP.setheader(response, "Content-Type" => content_type)
    HTTP.setheader(response, "Content-Length" => content_length)
    HTTP.setheader(response, "Accept-Ranges" => "bytes")
    HTTP.setheader(response, "ETag" => etag)
    return response
end

function _serve_file_response(
    filepath::String,
    req::Union{HTTP.Request, Nothing};
    loadfile = nothing,
    headers = Pair{String, String}[],
    cached_bytes::Union{Nothing, Vector{UInt8}} = nothing,
    cached_etag::Union{Nothing, String} = nothing,
    cached_content_type::Union{Nothing, String} = nothing,
)::HTTP.Response
    has_loadfile = !isnothing(loadfile)
    is_head = req !== nothing && uppercase(String(req.method)) == "HEAD"

    content_type = if cached_content_type !== nothing && !isempty(cached_content_type)
        cached_content_type
    else
        mime_from_path(filepath, MIME"application/octet-stream"()) |> contenttype_from_mime
    end

    # Obtain total size & ETag without reading full disk file when possible
    bytes = cached_bytes
    total_len = 0
    etag = ""

    if bytes !== nothing
        total_len = length(bytes)
        etag = (cached_etag !== nothing && !isempty(cached_etag)) ?
            cached_etag :
            _compute_etag(filepath; content_bytes = bytes, strong_from_bytes = has_loadfile)
    elseif has_loadfile
        bytes = _to_byte_vector(loadfile(filepath))
        total_len = length(bytes)
        etag = _compute_etag(filepath; content_bytes = bytes, strong_from_bytes = true)
    else
        st = stat(filepath)
        total_len = Int(st.size)
        etag = _compute_etag(filepath; strong_from_bytes = false)
    end

    # Conditional GET / HEAD: If-None-Match -> 304 Not Modified
    if req !== nothing
        inm = HTTP.header(req, "If-None-Match", "")
        if !isempty(inm) && _etag_matches(inm, etag)
            resp = HTTP.Response(304, _copy_headers(headers), body = UInt8[])
            HTTP.setheader(resp, "ETag" => etag)
            HTTP.setheader(resp, "Accept-Ranges" => "bytes")
            return resp
        end
    end

    # HTTP Byte Range request: Range: bytes=start-end -> 206 Partial Content
    if req !== nothing
        range_hdr = HTTP.header(req, "Range", "")
        if !isempty(range_hdr)
            # Honor optional If-Range precondition per RFC 9110 Section 13.1.5
            # (requires strong comparison; weak W/ ETags and * fall back to 200 OK)
            if_range = strip(HTTP.header(req, "If-Range", ""))
            range_allowed = isempty(if_range) || _etag_strong_matches(if_range, etag)
            if range_allowed
                parsed = _parse_byte_range(range_hdr, total_len)
                if parsed === :unsatisfiable
                    resp = HTTP.Response(416, _copy_headers(headers), body = UInt8[])
                    HTTP.setheader(resp, "Content-Range" => "bytes */$(total_len)")
                    HTTP.setheader(resp, "Accept-Ranges" => "bytes")
                    HTTP.setheader(resp, "ETag" => etag)
                    HTTP.setheader(resp, "Content-Length" => "0")
                    return resp
                elseif parsed isa Tuple{Int, Int}
                    start_b, end_b = parsed
                    slice_len = end_b - start_b + 1
                    body = if is_head
                        UInt8[]
                    elseif bytes !== nothing
                        bytes[(start_b + 1):(end_b + 1)]
                    else
                        _read_file_slice(filepath, start_b, slice_len)
                    end
                    actual_slice_len = is_head ? slice_len : length(body)
                    resp = HTTP.Response(206, _copy_headers(headers), body = body)
                    HTTP.setheader(resp, "Content-Type" => content_type)
                    HTTP.setheader(resp, "Accept-Ranges" => "bytes")
                    HTTP.setheader(resp, "Content-Range" => "bytes $(start_b)-$(end_b)/$(total_len)")
                    HTTP.setheader(resp, "Content-Length" => string(actual_slice_len))
                    HTTP.setheader(resp, "ETag" => etag)
                    return resp
                end
            end
        end
    end

    # Full 200 OK response (copy cached bytes so callers doing String(resp.body) never mutate cache)
    body = if is_head
        UInt8[]
    elseif cached_bytes !== nothing
        copy(cached_bytes)
    elseif bytes !== nothing
        bytes
    else
        read(filepath)
    end
    content_length = is_head ? total_len : length(body)
    resp = HTTP.Response(200, _copy_headers(headers), body = body)
    HTTP.setheader(resp, "Content-Type" => content_type)
    HTTP.setheader(resp, "Content-Length" => string(content_length))
    HTTP.setheader(resp, "Accept-Ranges" => "bytes")
    HTTP.setheader(resp, "ETag" => etag)
    return resp
end

# --- Therapy-side bookkeeping ------------------------------------------------
#
# A `StaticMount` is the single source of truth for one mounted file:
# the server route handler and the SSG `build` step both read from it,
# so a user only declares `staticfiles(app, ...)` once.

mutable struct StaticMount
    mountpath::String # URL path (e.g. "/static/app.js")
    filepath::String  # Disk path
    headers::Vector{Pair{String, String}}
    loadfile::Union{Function, Nothing}
    cached::Bool # true = staticfiles, false = dynamicfiles
    cached_response::Union{HTTP.Response, Nothing} # populated for cached mounts
end

"""
Directory-level record of a `staticfiles`/`dynamicfiles` mount, used in `dev`
mode to serve live disk changes (including newly created files and Snapshot.jl
notebook re-exports) and attach file watchers without restarting the server.
"""
struct StaticMountRoot
    folder::String
    mountdir::String # Normalized mount prefix without leading/trailing '/' ("" for root)
    headers::Vector{Pair{String, String}}
    loadfile::Union{Function, Nothing}
end

"""
    find_static_mount(app, path::AbstractString) -> Union{StaticMount, Nothing}

O(1) dictionary lookup of a registered `StaticMount` by URL path.
Automatically syncs `app._static_mount_index` if mounts were appended manually.
"""
function find_static_mount(app, path::AbstractString)::Union{StaticMount, Nothing}
    return lock(app._static_mount_lock) do
        idx = app._static_mount_index
        mounts = app.static_mounts
        n = length(mounts)
        synced = app._static_mount_synced_len
        if synced != n
            if n > synced
                for i in (synced + 1):n
                    m = mounts[i]
                    if !haskey(idx, m.mountpath)
                        idx[m.mountpath] = m
                    end
                end
            else
                empty!(idx)
                for m in mounts
                    if !haskey(idx, m.mountpath)
                        idx[m.mountpath] = m
                    end
                end
            end
            app._static_mount_synced_len = n
        end
        return get(idx, String(path), nothing)
    end
end

"""
    serve_mount(mount::StaticMount, req::HTTP.Request) -> HTTP.Response

Serve a `StaticMount` with full `ETag` / `If-None-Match` (304), `Accept-Ranges` /
`Range` (206 / 416), and `HEAD` support. Uses cached bytes for `staticfiles`
mounts and live disk reads (with direct seek+read for byte ranges) for
`dynamicfiles` mounts.
"""
function serve_mount(mount::StaticMount, req::HTTP.Request)::HTTP.Response
    if mount.cached && mount.cached_response !== nothing
        cached = mount.cached_response
        return _serve_file_response(
            mount.filepath,
            req;
            loadfile = mount.loadfile,
            headers = mount.headers,
            cached_bytes = cached.body,
            cached_etag = HTTP.header(cached, "ETag", ""),
            cached_content_type = HTTP.header(cached, "Content-Type", ""),
        )
    end
    return _serve_file_response(
        mount.filepath,
        req;
        loadfile = mount.loadfile,
        headers = mount.headers,
    )
end

function _resolve_static_disk_target(
    app,
    req_path::AbstractString,
)::Union{Tuple{String, StaticMountRoot}, Symbol, Nothing}
    isempty(app.static_mount_roots) && return nothing

    decoded = try
        HTTP.URIs.unescapeuri(String(req_path))
    catch
        String(req_path)
    end
    sep = Base.Filesystem.path_separator

    for root in app.static_mount_roots
        isdir(root.folder) || continue
        rel = if isempty(root.mountdir)
            lstrip(decoded, '/')
        else
            prefix = "/" * root.mountdir
            if decoded == prefix || decoded == prefix * "/"
                ""
            elseif startswith(decoded, prefix * "/")
                decoded[(length(prefix) + 2):end]
            else
                continue
            end
        end

        parts = split(rel, '/'; keepempty = false)
        if any(
            p -> p == ".." || p == "." || occursin('\\', p) || occursin('\0', p) ||
                 (Sys.iswindows() && occursin(':', p)),
            parts,
        )
            return :forbidden
        end

        root_norm = normpath(abspath(root.folder))
        while length(root_norm) > 1 && (endswith(root_norm, "/") || endswith(root_norm, "\\"))
            Sys.iswindows() && length(root_norm) == 3 && root_norm[2] == ':' && break
            root_norm = root_norm[1:(prevind(root_norm, lastindex(root_norm)))]
        end

        candidate = isempty(parts) ?
            joinpath(root_norm, "index.html") :
            joinpath(root_norm, parts...)
        resolved = normpath(abspath(candidate))
        r_cmp = Sys.iswindows() ? lowercase(resolved) : resolved
        f_cmp = Sys.iswindows() ? lowercase(root_norm) : root_norm
        f_prefix = endswith(f_cmp, sep) ? f_cmp : f_cmp * sep
        if !(r_cmp == f_cmp || startswith(r_cmp, f_prefix))
            return :forbidden
        end

        target = if isdir(resolved)
            idx = joinpath(resolved, "index.html")
            isfile(idx) ? idx : nothing
        elseif isfile(resolved)
            resolved
        else
            nothing
        end
        target === nothing && continue
        return (target, root)
    end
    return nothing
end

"""
    resolve_static_dev(app, req_path::String, req::Union{HTTP.Request, Nothing}=nothing) -> Union{HTTP.Response, Nothing}

Live disk-backed static file resolver for `dev_mode = true`. Resolves `req_path`
against `app.static_mount_roots` directly from disk so edits, deletions, and newly
created files (e.g. Snapshot.jl notebook re-exports) are served immediately with
`Cache-Control: no-store`, `ETag` / `304`, and `Range` / `206` support.
"""
function resolve_static_dev(
    app,
    req_path::String,
    req::Union{HTTP.Request, Nothing} = nothing,
)::Union{HTTP.Response, Nothing}
    res = _resolve_static_disk_target(app, req_path)
    res === nothing && return nothing
    if res === :forbidden
        return HTTP.Response(
            403,
            ["Content-Type" => "text/plain; charset=utf-8"],
            body = "Forbidden",
        )
    end
    target, root = res
    resp = _serve_file_response(
        target,
        req;
        loadfile = root.loadfile,
        headers = root.headers,
    )
    HTTP.setheader(resp, "Cache-Control" => "no-store")
    return resp
end

# --- Cache-busted asset URL helper -------------------------------------------

const _ASSET_HASH_LOCK = ReentrantLock()
const _ASSET_HASH_CACHE = Dict{Tuple{String, Float64, Int64}, String}()

function _short_file_hash(filepath::AbstractString)::String
    ap = abspath(String(filepath))
    isfile(ap) || return ""
    st = stat(ap)
    key = (ap, st.mtime, Int64(st.size))
    return lock(_ASSET_HASH_LOCK) do
        get!(_ASSET_HASH_CACHE, key) do
            bytes2hex(sha256(read(ap)))[1:8]
        end
    end
end

function _append_version_query(url::String, hash::String)::String
    isempty(hash) && return url
    sep = occursin('?', url) ? "&" : "?"
    return "$(url)$(sep)v=$(hash)"
end

"""
    asset_url(path::AbstractString; file=nothing, base_path="") -> String
    asset_url(app, path::AbstractString) -> String

Return a cache-busted URL for a static asset (e.g. `"/static/app.js?v=a1b2c3d4"`).
When given an `App` (or explicit `file` path), hashes the resolved file's contents
(cached by `(abspath, mtime, size)`) and appends `?v=<8-char-sha256>`, honoring
`app.base_path` when set. If the asset cannot be resolved on disk, returns the
normalized path unchanged.
"""
function asset_url(
    path::AbstractString;
    file::Union{AbstractString, Nothing} = nothing,
    base_path::AbstractString = "",
)::String
    raw = String(path)
    norm = startswith(raw, "/") ? raw : "/" * raw
    bp = rstrip(String(base_path), '/')
    full_url = isempty(bp) ? norm : bp * norm
    if file !== nothing && isfile(file)
        return _append_version_query(full_url, _short_file_hash(file))
    end
    return full_url
end

function asset_url(app, path::AbstractString)::String
    raw = String(path)
    qidx = findfirst('?', raw)
    path_only = qidx === nothing ? raw : raw[1:(qidx - 1)]
    norm_path = startswith(path_only, "/") ? path_only : "/" * path_only
    norm_full = startswith(raw, "/") ? raw : "/" * raw
    bp = hasproperty(app, :base_path) ? rstrip(String(app.base_path), '/') : ""
    full_url = isempty(bp) ? norm_full : bp * norm_full

    disk_file = nothing
    m = find_static_mount(app, norm_path)
    if m !== nothing && isfile(m.filepath)
        disk_file = m.filepath
    else
        res = _resolve_static_disk_target(app, norm_path)
        if res isa Tuple{String, StaticMountRoot}
            disk_file = res[1]
        end
    end

    if disk_file !== nothing
        return _append_version_query(full_url, _short_file_hash(disk_file))
    end
    return full_url
end

"""
    copy_static_mounts!(app, output_dir::String)

Used by `build(app)`. Walks every registered `StaticMount` and
materialises the file under `output_dir` at its mounted path, so
the SSG output contains the same `/static/foo.css` URL the dev
server serves. Skips bare-directory aliases (e.g. `/docs` for
`/docs/index.html`): those URL aliases are dev-server-only; the
actual file already lives at `/docs/index.html`.

`loadfile` (if provided) is honoured: its return value is what
gets written to disk, matching dev-server behaviour.
"""
function copy_static_mounts!(app, output_dir::String)
    isempty(app.static_mounts) && return
    println("\nCopying static files...")
    seen_paths = Set{String}()
    for mount in app.static_mounts
        # Skip bare-directory aliases; the index.html they point to
        # has its own (canonical) entry that gets copied below.
        endswith(mount.filepath, "/index.html") &&
            !endswith(mount.mountpath, "/index.html") && continue
        mount.mountpath in seen_paths && continue
        push!(seen_paths, mount.mountpath)

        rel = lstrip(mount.mountpath, '/')
        out_path = joinpath(output_dir, rel)
        mkpath(dirname(out_path))
        if mount.loadfile === nothing
            cp(mount.filepath, out_path; force = true)
        else
            content = mount.loadfile(mount.filepath)
            write(out_path, content)
        end
        println("  $(mount.mountpath)")
    end
end

# --- Public API (1-1 port of Oxygen's staticfiles / dynamicfiles) ------------

function _mount!(
    app,
    folder::String,
    mountdir::String,
    headers::Vector,
    loadfile,
    cached::Bool,
)
    if !isempty(mountdir) && first(mountdir) == '/'
        mountdir = mountdir[2:end]
    end
    clean_mountdir = (mountdir == "/" || all(isspace, mountdir)) ? "" : String(strip(mountdir, '/'))
    hdrs = Pair{String, String}[
        Pair{String, String}(string(p[1]), string(p[2]))
        for p in headers
    ]
    lock(app._static_mount_lock) do
        push!(
            app.static_mount_roots,
            StaticMountRoot(abspath(folder), clean_mountdir, hdrs, loadfile),
        )
    end
    function addroute(currentroute, filepath)
        resp = cached ? file(filepath; loadfile = loadfile, headers = hdrs) : nothing
        m = StaticMount(currentroute, filepath, hdrs, loadfile, cached, resp)
        lock(app._static_mount_lock) do
            push!(app.static_mounts, m)
            if app._static_mount_synced_len == length(app.static_mounts) - 1
                if !haskey(app._static_mount_index, currentroute)
                    app._static_mount_index[currentroute] = m
                end
                app._static_mount_synced_len += 1
            end
        end
    end
    mountfolder(folder, mountdir, addroute)
end

"""
    staticfiles(app, folder::String, mountdir::String="static";
                headers=[], loadfile=nothing)

Mount every file under `folder` as a GET/HEAD route under `mountdir` with
O(1) lookup, ETag/304 conditional requests, and HTTP Range/206 partial content.
File content is read ONCE at registration and cached in the mount.
"""
staticfiles(
    app,
    folder::String,
    mountdir::String = "static";
    headers::Vector = [],
    loadfile::Union{Function, Nothing} = nothing,
) = _mount!(app, folder, mountdir, headers, loadfile, true)

"""
    dynamicfiles(app, folder::String, mountdir::String="static";
                 headers=[], loadfile=nothing)

Same as [`staticfiles`](@ref) but files are re-read on every request (with
live ETag/304 and disk-seeking Range/206 support), so changes on disk show up
without restarting the server.
"""
dynamicfiles(
    app,
    folder::String,
    mountdir::String = "static";
    headers::Vector = [],
    loadfile::Union{Function, Nothing} = nothing,
) = _mount!(app, folder, mountdir, headers, loadfile, false)
