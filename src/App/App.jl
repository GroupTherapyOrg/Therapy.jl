# App.jl - Application framework for Therapy.jl
#
# Provides a clean API for building Therapy.jl applications with:
# - File-based routing (Next.js style)
# - `dev(app)` - Development server with HMR via Revise.jl
# - `build(app)` - Static site generation
#
# Example app.jl:
#   using Therapy
#
#   app = App(
#       routes_dir = "src/routes",
#       components_dir = "src/components",
#       interactive = [
#           "InteractiveCounter" => "#counter-demo",
#       ],
#       title = "My App"
#   )
#
#   # Run with: julia app.jl dev|build
#   Therapy.run(app)

using HTTP
using Sockets
using FileWatching
using TOML
using SHA

"""
Interactive component configuration.
Specifies where to inject compiled interactive components.
"""
struct InteractiveComponent
    name::String # Component name (file name without .jl)
    container_selector::String
    component::Union{Function, Nothing} # Loaded component function
end

"""
Application configuration.
"""
mutable struct App
    routes_dir::String
    components_dir::String
    routes::Vector{Pair{String, Function}} # Discovered routes
    # Static file mounts registered via staticfiles() / dynamicfiles().
    # Single source of truth used by BOTH the dev-server route handler
    # and the SSG build step (`copy_static_mounts!`). Checked AFTER
    # app.routes so any explicit page route wins a conflict — matches
    # Oxygen's HTTP.Router semantics where explicit registrations take
    # precedence.
    static_mounts::Vector{StaticMount}
    # Directory roots for live disk-backed static serving and file watching in dev mode
    static_mount_roots::Vector{StaticMountRoot}
    interactive::Vector{InteractiveComponent}
    title::String
    layout::Union{Function, Nothing}
    layout_name::Union{Symbol, Nothing} # Deferred layout resolution (for SPA)
    output_dir::String
    tailwind::Bool
    dark_mode::Bool
    view_transitions::Bool # Enable Astro-style View Transitions & soft navigation (opt out via view_transitions=false)
    base_path::String # Base path for deployment (e.g., "/Therapy.jl" for GitHub Pages)
    middleware::Vector{Function} # Application-level middleware (Oxygen pattern)
    # Optional directory of pre-baked @island WASM/JS bundles. When set
    # and a matching `<name>.js` + manifest entry exists,
    # `compile_interactive_components` loads those bytes instead of
    # invoking WasmTarget — skips seconds-to-minutes of compile work on
    # every app boot. See `load_prebaked_island`.
    prebaked_dir::Union{Nothing, String}
    favicon::Union{Nothing, String} # Optional favicon URL or data URI
    head_extra::String              # Extra raw HTML injected before </head>
    prism_languages::Vector{String} # PrismJS language grammars to load
    config_file::Union{Nothing, String} # Optional declarative therapy.toml path (live hot-reloaded in dev)
    google_fonts::Bool              # Load EB Garamond from Google Fonts (default true)
    hash_assets::Bool               # Emit content-hashed CSS/WASM filenames in build/serve (default false)
    api_routes::Vector{Pair{String, Any}} # Explicit or routes/api/*.jl REST handlers
    _loaded::Bool                   # Whether components/routes have been loaded
    _tailwind_css_built::Bool       # Whether Tailwind CSS was compiled (for build mode)
    _route_files::Dict{String, String}          # route_path => abspath(source_file)
    _api_route_files::Dict{String, String}      # abspath(source_file) => route_path
    _dir_layouts::Dict{String, Function}        # normpath(dir) => _layout.jl function
    _route_catch_all_params::Dict{String, Symbol} # route_path => catch-all param name
    _css_asset_path::String                     # Built CSS path (e.g. "/styles.css" or "/styles.<hash>.css")
    _static_mount_index::Dict{String, StaticMount} # O(1) mountpath => StaticMount index
    _static_mount_synced_len::Int                  # Number of app.static_mounts indexed so far
    _static_mount_lock::ReentrantLock              # Guards concurrent static_mounts and index access

    function App(;
        routes_dir::String = "src/routes",
        components_dir::String = "src/components",
        routes::Vector = Pair{String, Function}[],
        interactive::Vector = [],
        title::String = "Therapy.jl App",
        layout::Union{Function, Symbol, Nothing} = nothing,
        output_dir::String = "dist",
        tailwind::Bool = true,
        dark_mode::Bool = true,
        view_transitions::Bool = true,
        base_path::String = "",
        middleware::Vector = Function[],
        prebaked_dir::Union{Nothing, String} = nothing,
        favicon::Union{Nothing, String} = nothing,
        head_extra::String = "",
        prism_languages::AbstractVector{<:AbstractString} = String["julia", "bash"],
        config_file::Union{Nothing, String} = nothing,
        google_fonts::Bool = true,
        hash_assets::Bool = false,
        api_routes::Vector = Pair{String, Any}[],
    )
        # Convert interactive to InteractiveComponent if needed
        ic = InteractiveComponent[]
        for item in interactive
            if item isa InteractiveComponent
                push!(ic, item)
            elseif item isa Pair
                push!(ic, InteractiveComponent(string(item.first), item.second, nothing))
            end
        end
        # Support both Function and Symbol for layout
        # Symbol is resolved after components are loaded
        layout_fn = layout isa Function ? layout : nothing
        layout_sym = layout isa Symbol ? layout : nothing
        api_pairs = Pair{String, Any}[String(p.first) => p.second for p in api_routes]
        app = new(
            routes_dir,
            components_dir,
            routes,
            StaticMount[],
            StaticMountRoot[],
            ic,
            title,
            layout_fn,
            layout_sym,
            output_dir,
            tailwind,
            dark_mode,
            view_transitions,
            rstrip(base_path, '/'),
            Function[mw for mw in middleware],
            prebaked_dir,
            favicon,
            head_extra,
            String[String(lang) for lang in prism_languages],
            config_file,
            google_fonts,
            hash_assets,
            api_pairs,
            false,
            false,
            Dict{String, String}(),
            Dict{String, String}(),
            Dict{String, Function}(),
            Dict{String, Symbol}(),
            "/styles.css",
            Dict{String, StaticMount}(),
            0,
            ReentrantLock(),
        )
        if config_file !== nothing && isfile(config_file)
            apply_config_file!(app, config_file)
        end
        return app
    end
end

"""
    apply_config_file!(app::App, path::AbstractString) -> Bool

Apply pure declarative metadata fields from a TOML configuration file (such as
`therapy.toml`) onto `app`. Safe for live hot-reload in `dev` mode because it
never executes arbitrary Julia code or mutates routing/middleware graphs.

Supported keys (top-level or under `[app]`):
`title`, `favicon`, `head_extra`, `prism_languages`, `dark_mode`,
`view_transitions`, `tailwind`, `base_path`.
"""
function apply_config_file!(app::App, path::AbstractString)::Bool
    isfile(path) || return false
    raw = TOML.parsefile(String(path))
    tbl = haskey(raw, "app") && raw["app"] isa AbstractDict ? raw["app"] : raw

    if haskey(tbl, "title")
        app.title = String(tbl["title"])
    end
    if haskey(tbl, "favicon")
        v = tbl["favicon"]
        app.favicon = (v === nothing || isempty(String(v))) ? nothing : String(v)
    end
    if haskey(tbl, "head_extra")
        app.head_extra = String(tbl["head_extra"])
    end
    if haskey(tbl, "prism_languages")
        langs = tbl["prism_languages"]
        if langs isa AbstractVector
            app.prism_languages = String[String(x) for x in langs]
        end
    end
    if haskey(tbl, "dark_mode")
        app.dark_mode = Bool(tbl["dark_mode"])
    end
    if haskey(tbl, "view_transitions")
        app.view_transitions = Bool(tbl["view_transitions"])
    end
    if haskey(tbl, "tailwind")
        app.tailwind = Bool(tbl["tailwind"])
    end
    if haskey(tbl, "base_path")
        app.base_path = rstrip(String(tbl["base_path"]), '/')
    end
    if haskey(tbl, "google_fonts")
        app.google_fonts = Bool(tbl["google_fonts"])
    end
    if haskey(tbl, "hash_assets")
        app.hash_assets = Bool(tbl["hash_assets"])
    end
    return true
end

"""
    load_prebaked_island(prebaked_dir, name, source_file) -> Union{IslandJSOutput, Nothing}

Attempt to load a pre-baked island loader + manifest entry from
`prebaked_dir`. Returns a synthetic `IslandJSOutput` matching what
`compile_island` would have produced, or `nothing` if:

- `prebaked_dir` or the required files don't exist,
- the manifest has no entry for `name`,
- the source SHA-256 in the manifest doesn't match the current
  on-disk source (island has drifted since bake).

Callers should fall back to `compile_island(name; …)` on a `nothing`
result so dev iteration (editing an @island file) still works.
"""
function load_prebaked_island(
    prebaked_dir::AbstractString,
    name::AbstractString,
    source_file::Union{Nothing, AbstractString},
)
    manifest_path = joinpath(prebaked_dir, "manifest.toml")
    js_path = joinpath(prebaked_dir, "$(name).js")
    (isfile(manifest_path) && isfile(js_path)) || return nothing

    manifest = try
        TOML.parsefile(manifest_path)
    catch
        return nothing
    end
    islands = get(manifest, "islands", nothing)
    islands isa AbstractDict || return nothing
    entry = get(islands, name, nothing)
    entry isa AbstractDict || return nothing

    # Verify source hasn't drifted since bake. If we can't locate the
    # live source file, trust the baked bytes rather than fall through
    # — the bake step is authoritative.
    if source_file !== nothing && isfile(source_file)
        live_sha = bytes2hex(SHA.sha256(read(source_file)))
        baked_sha = get(entry, "source_sha256", "")
        if baked_sha != live_sha
            @warn "Pre-baked island is stale vs current source; falling back to live compile" island = name source = source_file
            return nothing
        end
    end

    js = read(js_path, String)
    wasm_path = joinpath(prebaked_dir, "$(name).wasm")
    wasm_bytes = isfile(wasm_path) ? read(wasm_path) : UInt8[]
    return IslandJSOutput(
        js,
        name,
        Int(get(entry, "n_signals", 0)),
        Int(get(entry, "n_handlers", 0)),
        isempty(wasm_bytes) ? Int(get(entry, "wasm_size", 0)) : length(wasm_bytes),
        wasm_bytes,
    )
end

"""
Compiled interactive component with JS hydration.
"""
struct CompiledInteractive
    component::InteractiveComponent
    compiled::Any # IslandJSOutput
    html::String
    js::String # Inline JavaScript for hydration
end

include("DevState.jl")

# =============================================================================
# File-based Route Discovery
# =============================================================================

"""
Discover routes from the routes directory.
Returns vector of (path, file_path) pairs.
"""
function discover_routes(routes_dir::String)::Vector{Tuple{String, String}}
    routes = Tuple{String, String}[]

    if !isdir(routes_dir)
        return routes
    end

    scan_routes_dir!(routes, routes_dir, routes_dir)

    # Sort: specific routes before dynamic, index files last in their directory
    sort!(routes, by = r -> route_sort_key(r[1]))

    return routes
end

"""
Recursively scan directory for route files.
Excludes _layout.jl files which are used for nested layouts, not routes.
"""
function scan_routes_dir!(
    routes::Vector{Tuple{String, String}},
    base_dir::String,
    current_dir::String,
)
    for entry in readdir(current_dir)
        full_path = joinpath(current_dir, entry)

        if isdir(full_path)
            scan_routes_dir!(routes, base_dir, full_path)
        elseif endswith(entry, ".jl") && entry != "_layout.jl"
            # Skip _layout.jl files - they're handled by the router for nested layouts
            route_path = file_to_route_path(base_dir, full_path)
            push!(routes, (route_path, full_path))
        end
    end
end

"""
Convert file path to route path.
"""
function file_to_route_path(base_dir::String, file_path::String)::String
    rel = relpath(file_path, base_dir)
    rel = replace(rel, r"\.jl$" => "")

    # Handle index files
    if endswith(rel, "index")
        rel = replace(rel, r"/?index$" => "")
    end

    parts = split(rel, ['/', '\\'])
    route_parts = String[]

    for part in parts
        isempty(part) && continue

        if startswith(part, "[...") && endswith(part, "]")
            # Catch-all: [...slug] -> *
            push!(route_parts, "*")
        elseif startswith(part, "[") && endswith(part, "]")
            # Dynamic: [id] -> :id
            param = part[2:end - 1]
            push!(route_parts, ":" * param)
        else
            push!(route_parts, part)
        end
    end

    path = "/" * join(route_parts, "/")
    return path == "/" ? "/" : rstrip(path, '/')
end

"""
Sort key for routes (static before dynamic before catch-all, most literals first).
"""
function route_sort_key(path::String)
    is_catch_all = contains(path, "*") ? 1 : 0
    n_params = count(':', path)
    segs = split(path, '/'; keepempty = false)
    n_segs = length(segs)
    n_literals = count(s -> s != "*" && !startswith(s, ":"), segs)
    static_prefix = 0
    for s in segs
        (s == "*" || startswith(s, ":")) && break
        static_prefix += 1
    end
    return (is_catch_all, n_params > 0 ? 1 : 0, n_params, -n_literals, -static_prefix, -n_segs, path)
end

function _extract_catch_all_param(base_dir::AbstractString, file_path::AbstractString)::Union{Symbol, Nothing}
    rel = relpath(String(file_path), String(base_dir))
    rel = replace(rel, r"\.jl$" => "")
    for part in split(rel, ['/', '\\'])
        if startswith(part, "[...") && endswith(part, "]") && length(part) > 5
            return Symbol(part[5:(end - 1)])
        end
    end
    return nothing
end

function _normalize_req_path(path::AbstractString)::String
    p = String(path)
    isempty(p) && return "/"
    startswith(p, "/") || (p = "/" * p)
    length(p) > 1 && (p = String(rstrip(p, '/')))
    return isempty(p) ? "/" : p
end

function _match_route_pattern(
    pattern::AbstractString,
    req_path::AbstractString;
    catch_all_param::Symbol = :slug,
)::Union{Dict{Symbol, String}, Nothing}
    norm_pat = _normalize_req_path(pattern)
    norm_req = _normalize_req_path(req_path)
    if !contains(norm_pat, ':') && !contains(norm_pat, '*')
        return norm_pat == norm_req ? Dict{Symbol, String}() : nothing
    end

    route_parts = split(norm_pat, "/"; keepempty = false)
    path_parts = split(norm_req, "/"; keepempty = false)
    if isempty(route_parts) && isempty(path_parts)
        return Dict{Symbol, String}()
    end

    params = Dict{Symbol, String}()
    has_catch_all = false
    for (i, rp) in enumerate(route_parts)
        if rp == "*"
            has_catch_all = true
            raw_rest = join(path_parts[i:end], "/")
            params[catch_all_param] = decode_uri_component(raw_rest)
            return params
        elseif startswith(rp, ":")
            i > length(path_parts) && return nothing
            params[Symbol(rp[2:end])] = decode_uri_component(String(path_parts[i]))
        else
            (i > length(path_parts) || path_parts[i] != rp) && return nothing
        end
    end

    !has_catch_all && length(path_parts) != length(route_parts) && return nothing
    return params
end

function _match_app_route(
    routes::Vector{Pair{String, Function}},
    req_path::AbstractString,
    catch_all_params::Dict{String, Symbol} = Dict{String, Symbol}(),
)
    norm_req = _normalize_req_path(req_path)
    # Static exact match pass first (also covers caller-mutated app.routes inserted out of sorted order)
    for (pattern, component_fn) in routes
        if !contains(pattern, ':') && !contains(pattern, '*')
            if _normalize_req_path(pattern) == norm_req
                return (pattern, component_fn, Dict{Symbol, String}())
            end
        end
    end
    # Sorted dynamic & catch-all match pass
    ordered = sort(routes, by = r -> route_sort_key(r.first))
    for (pattern, component_fn) in ordered
        (contains(pattern, ':') || contains(pattern, '*')) || continue
        cap = get(catch_all_params, pattern, :slug)
        params = _match_route_pattern(pattern, norm_req; catch_all_param = cap)
        if params !== nothing
            return (pattern, component_fn, params)
        end
    end
    return nothing
end

function _invoke_route_fn(component_fn::Function, params::Dict{Symbol, String})
    if !isempty(params) && Base.invokelatest(hasmethod, component_fn, Tuple{Dict{Symbol, String}})
        return Base.invokelatest(component_fn, params)
    elseif Base.invokelatest(hasmethod, component_fn, Tuple{AbstractDict})
        return Base.invokelatest(component_fn, params)
    elseif Base.invokelatest(hasmethod, component_fn, Tuple{})
        return Base.invokelatest(component_fn)
    elseif Base.invokelatest(hasmethod, component_fn, Tuple{Dict{Symbol, String}})
        return Base.invokelatest(component_fn, params)
    else
        return Base.invokelatest(component_fn)
    end
end

function _with_route_context(
    f::Function,
    path::AbstractString,
    params::Dict{Symbol, String},
    query::Dict{Symbol, String} = Dict{Symbol, String}(),
)
    state = _reactive_task_state()
    prev_params = state.route_params
    prev_query = state.route_query
    prev_path = state.route_path
    set_route_params!(params)
    set_route_query!(query)
    set_route_path!(String(path))
    try
        return f()
    finally
        state.route_params = prev_params
        state.route_query = prev_query
        state.route_path = prev_path
    end
end

function _discover_dir_layouts!(app::App, mod::Module)
    empty!(app._dir_layouts)
    isdir(app.routes_dir) || return
    for (root, _, files) in walkdir(app.routes_dir)
        for file in files
            file == "_layout.jl" || continue
            full_path = abspath(joinpath(root, file))
            res = Base.include(mod, full_path)
            if res isa Function
                app._dir_layouts[_norm_path_key(dirname(full_path))] = res
            else
                @warn "Layout file $full_path should return a Function, got $(typeof(res))"
            end
        end
    end
end

function _resolve_route_layouts(app::App, route_file::AbstractString; include_root::Bool = true)::Vector{Function}
    isempty(app._dir_layouts) && return Function[]
    abs_routes = _norm_path_key(app.routes_dir)
    abs_dir = _norm_path_key(dirname(abspath(String(route_file))))
    _path_is_within(abs_dir, abs_routes) || return Function[]

    chain = Function[]
    rel = abs_dir == abs_routes ? "" : relpath(abs_dir, abs_routes)
    if include_root && haskey(app._dir_layouts, abs_routes)
        push!(chain, app._dir_layouts[abs_routes])
    end
    if !isempty(rel) && rel != "."
        cur = abs_routes
        for seg in split(rel, ['/', '\\']; keepempty = false)
            cur = joinpath(cur, seg)
            key = _norm_path_key(cur)
            if haskey(app._dir_layouts, key)
                push!(chain, app._dir_layouts[key])
            end
        end
    end
    return chain
end

function _compute_route_layouts_map(app::App; include_root::Bool = true)::Dict{String, Vector{Function}}
    result = Dict{String, Vector{Function}}()
    for (route_path, _) in app.routes
        rf = get(app._route_files, route_path, nothing)
        rf === nothing && continue
        layouts = _resolve_route_layouts(app, rf; include_root = include_root)
        isempty(layouts) || (result[route_path] = layouts)
    end
    return result
end

function _wrap_route_with_layouts(
    page_node,
    layout_fns::Vector{Function},
    params::Dict{Symbol, String},
)
    isempty(layout_fns) && return page_node
    cur = page_node
    for i in length(layout_fns):-1:1
        lfn = layout_fns[i]
        inner = cur
        cur = with_outlet_context(params) do
            set_outlet_child!(inner)
            node = if Base.invokelatest(hasmethod, lfn, Tuple{Dict{Symbol, String}})
                Base.invokelatest(lfn, params)
            else
                Base.invokelatest(lfn)
            end
            RawHtml(render_to_string(node))
        end
    end
    return cur
end

# =============================================================================
# Component Loading
# =============================================================================

"""
Discover islands from the global registry.
Called after loading component files which register islands via island().
"""
function discover_islands()
    islands = InteractiveComponent[]
    for def in get_islands()
        # Use therapy-island element as container - no manual IDs needed!
        selector = "therapy-island[data-component=\"" * lowercase(string(def.name)) * "\"]"
        push!(islands, InteractiveComponent(string(def.name), selector, def.render_fn))
    end
    return islands
end

"""
    app_module(app)

Get or create the application module where all components and routes are evaluated.
This ensures components are always in scope when route files load — both during
initial load_app! and HMR reload. Equivalent to Vite's module graph: every file
can reference any other loaded component without explicit imports.
"""
function app_module(app::App)
    mod_name = :TherapyApp
    if Base.invokelatest(isdefined, Main, mod_name)
        return Base.invokelatest(getfield, Main, mod_name)
    end
    # Create the module in Main with Therapy re-exported
    mod = Core.eval(
        Main,
        :(
            module $mod_name
            using Therapy
            end
        ),
    )
    return mod
end

"""
Load all components and routes for the app.
"""
function load_app!(app::App)
    app._loaded && return

    println("Loading app...")
    mod = app_module(app)

    # Load components first (they may be used by routes)
    # This also registers islands via island() calls.
    #
    # Walks the components directory recursively so nested
    # organisational folders (e.g. `components/notebooks/*.jl`,
    # `components/widgets/*.jl`) are picked up automatically —
    # authors don't have to flatten their file layout just to get
    # component auto-discovery. Subdirectory files are reported
    # with their relative path so the load log stays legible.
    if isdir(app.components_dir)
        println("  Loading components from $(app.components_dir)/")
        for (root, dirs, files) in walkdir(app.components_dir)
            sort!(files)
            for file in files
                endswith(file, ".jl") || continue
                path = joinpath(root, file)
                rel = relpath(path, app.components_dir)
                println("    - $rel")
                Base.include(mod, path)
            end
        end
    end

    # Auto-discover islands from registry (registered via island() calls)
    discovered_islands = discover_islands()
    if !isempty(discovered_islands)
        println("  Discovered $(length(discovered_islands)) islands")
        # Merge with any manually specified interactive components
        # Manual config takes precedence (allows custom selectors)
        existing_names = Set(ic.name for ic in app.interactive)
        for island in discovered_islands
            if island.name ∉ existing_names
                push!(app.interactive, island)
            end
        end
    end

    # Resolve layout_name Symbol to actual function
    # Components are loaded into the app module
    if app.layout === nothing && app.layout_name !== nothing
        try
            app.layout = Base.invokelatest(getfield, mod, app.layout_name)
            println("  Resolved layout: $(app.layout_name)")
        catch e
            @warn "Could not resolve layout: $(app.layout_name)" exception = e
        end
    end

    # Load interactive component functions for manually specified components
    # (Islands auto-discovered already have their render_fn set)
    for (i, ic) in enumerate(app.interactive)
        if ic.component === nothing
            # Try to find the function by name
            component_file = joinpath(app.components_dir, "$(ic.name).jl")
            if isfile(component_file)
                fn = Base.invokelatest(getfield, mod, Symbol(ic.name))
                app.interactive[i] = InteractiveComponent(
                    ic.name,
                    ic.container_selector,
                    fn,
                )
            else
                @warn "Interactive component not found: $(ic.name) at $component_file"
            end
        end
    end

    # Discover and load _layout.jl hierarchy + page/API routes
    if isdir(app.routes_dir)
        _discover_dir_layouts!(app, mod)
    end

    if isdir(app.routes_dir) && isempty(app.routes)
        println("  Discovering routes from $(app.routes_dir)/")
        discovered = discover_routes(app.routes_dir)

        for (route_path, file_path) in discovered
            println("    $route_path -> $(relpath(file_path, app.routes_dir))")
            # Load the route file into the app module (components in scope)
            route_val = Base.include(mod, file_path)
            abs_fp = abspath(file_path)
            if route_val isa Function
                push!(app.routes, route_path => route_val)
                app._route_files[route_path] = abs_fp
                cap = _extract_catch_all_param(app.routes_dir, file_path)
                cap !== nothing && (app._route_catch_all_params[route_path] = cap)
            elseif route_val isa AbstractDict
                idx = findfirst(p -> p.first == route_path, app.api_routes)
                if idx !== nothing
                    app.api_routes[idx] = route_path => route_val
                else
                    push!(app.api_routes, route_path => route_val)
                end
                app._api_route_files[_norm_path_key(abs_fp)] = route_path
            else
                @warn "Route file $file_path should return a Function or API Dict, got $(typeof(route_val))"
            end
        end
        sort!(app.routes, by = r -> route_sort_key(r.first))
    end

    app._loaded = true
    println(
        "  Loaded $(length(app.routes)) routes, $(length(app.interactive)) interactive components",
    )
end

"""
Sync `app.interactive` with the global `ISLAND_REGISTRY` so newly added or
redefined `@island` components (including multi-island files or filenames that
differ from the island name) stay up to date without restarting the server.
"""
function _sync_interactive_from_registry!(app::App)
    by_name = Dict{String, Int}(lowercase(ic.name) => i for (i, ic) in enumerate(app.interactive))
    for def in get_islands()
        dname = String(def.name)
        key = lowercase(dname)
        selector = "therapy-island[data-component=\"$key\"]"
        idx = get(by_name, key, nothing)
        if idx !== nothing
            existing = app.interactive[idx]
            app.interactive[idx] = InteractiveComponent(
                existing.name,
                existing.container_selector,
                def.render_fn,
            )
        else
            push!(app.interactive, InteractiveComponent(dname, selector, def.render_fn))
            by_name[key] = length(app.interactive)
        end
    end
    return nothing
end

function _path_is_within(file_path::AbstractString, dir_path::AbstractString)::Bool
    isempty(dir_path) && return false
    ap_file = _norm_path_key(file_path)
    ap_dir = _norm_path_key(dir_path)
    sep = Base.Filesystem.path_separator
    prefix = endswith(ap_dir, sep) ? ap_dir : ap_dir * sep
    return ap_file == ap_dir || startswith(ap_file, prefix)
end

"""
Reload a specific `.jl` file (for HMR) and return `(ok, error, backtrace)`.
Handles component reloads (updating `ISLAND_REGISTRY`, `app.interactive`, and
`app.layout`), route updates/additions (re-sorting `app.routes`), and route
deletions.
"""
function reload_file_detailed!(app::App, file_path::String)
    abs_file = abspath(file_path)
    abs_routes = isdir(app.routes_dir) ? abspath(app.routes_dir) : abspath(app.routes_dir)
    abs_comps = abspath(app.components_dir)

    # Handle deleted route / layout file cleanly without calling Base.include
    if !isfile(abs_file)
        if _path_is_within(abs_file, abs_routes) && endswith(abs_file, ".jl")
            if basename(abs_file) == "_layout.jl"
                delete!(app._dir_layouts, _norm_path_key(dirname(abs_file)))
                println("  Removed deleted layout: $abs_file")
            else
                fp_key = _norm_path_key(abs_file)
                api_rp = pop!(app._api_route_files, fp_key, nothing)
                if api_rp !== nothing
                    filter!(r -> r.first != api_rp, app.api_routes)
                end
                route_path = file_to_route_path(abs_routes, abs_file)
                filter!(r -> r.first != route_path, app.routes)
                delete!(app._route_files, route_path)
                delete!(app._route_catch_all_params, route_path)
                sort!(app.routes, by = r -> route_sort_key(r.first))
                println("  Removed deleted route: $route_path")
            end
            return (ok = true, error = nothing, bt = nothing)
        end
        return (ok = true, error = nothing, bt = nothing)
    end

    # Only Julia source files can be included
    endswith(abs_file, ".jl") || return (ok = true, error = nothing, bt = nothing)

    println("  Reloading: $file_path")

    try
        mod = app_module(app)
        result = Base.include(mod, abs_file)

        # Route or _layout.jl file update or creation
        if _path_is_within(abs_file, abs_routes)
            if basename(abs_file) == "_layout.jl"
                if result isa Function
                    app._dir_layouts[_norm_path_key(dirname(abs_file))] = result
                end
            else
                route_path = file_to_route_path(abs_routes, abs_file)
                fp_key = _norm_path_key(abs_file)
                if result isa Function
                    old_api = pop!(app._api_route_files, fp_key, nothing)
                    old_api !== nothing && filter!(r -> r.first != old_api, app.api_routes)
                    idx = findfirst(r -> r.first == route_path, app.routes)
                    if idx !== nothing
                        app.routes[idx] = route_path => result
                    else
                        push!(app.routes, route_path => result)
                    end
                    app._route_files[route_path] = abs_file
                    cap = _extract_catch_all_param(abs_routes, abs_file)
                    if cap !== nothing
                        app._route_catch_all_params[route_path] = cap
                    else
                        delete!(app._route_catch_all_params, route_path)
                    end
                    sort!(app.routes, by = r -> route_sort_key(r.first))
                elseif result isa AbstractDict
                    filter!(r -> r.first != route_path, app.routes)
                    delete!(app._route_files, route_path)
                    delete!(app._route_catch_all_params, route_path)
                    idx = findfirst(r -> r.first == route_path, app.api_routes)
                    if idx !== nothing
                        app.api_routes[idx] = route_path => result
                    else
                        push!(app.api_routes, route_path => result)
                    end
                    app._api_route_files[fp_key] = route_path
                end
            end
        end

        # Component file update: sync islands + manual interactive components + layout
        if _path_is_within(abs_file, abs_comps)
            _sync_interactive_from_registry!(app)

            component_name = replace(basename(abs_file), ".jl" => "")
            for (i, ic) in enumerate(app.interactive)
                if ic.name == component_name && result isa Function && !is_island(Symbol(ic.name))
                    app.interactive[i] = InteractiveComponent(
                        ic.name,
                        ic.container_selector,
                        result,
                    )
                end
            end

            if app.layout_name !== nothing && isdefined(mod, app.layout_name)
                try
                    app.layout = Base.invokelatest(getfield, mod, app.layout_name)
                catch
                end
            end
        end

        return (ok = true, error = nothing, bt = nothing)
    catch e
        bt = catch_backtrace()
        @error "Error reloading $file_path" exception = (e, bt)
        return (ok = false, error = e, bt = bt)
    end
end

"""
Reload a specific file (for HMR).
"""
function reload_file!(app::App, file_path::String)
    return reload_file_detailed!(app, file_path).ok
end

"""
Resolve the Julia module that originally loaded a `HostExtension` `.jl` source
file by inspecting callback method locations across active host extensions,
falling back to `Main`.
"""
function _resolve_host_extension_reload_module(fp::AbstractString)::Module
    fp_key = _norm_path_key(abspath(fp))
    fallback_mod = nothing
    for ext in active_host_extensions()
        ext_mod = nothing
        for fn in (ext.phase2_exprs, ext.runtime_js, ext.hydrate_js)
            try
                for m in Base.invokelatest(methods, fn)
                    m.module === (@__MODULE__) && continue
                    ext_mod === nothing && (ext_mod = m.module)
                    mf = String(m.file)
                    if !isempty(mf) && isfile(mf) && _norm_path_key(abspath(mf)) == fp_key
                        return m.module
                    end
                end
            catch
            end
        end
        if ext_mod !== nothing && fallback_mod === nothing
            for wp in ext.watch_files
                isempty(wp) && continue
                awp = abspath(wp)
                if _norm_path_key(awp) == fp_key || (isdir(awp) && _path_is_within(abspath(fp), awp))
                    fallback_mod = ext_mod
                    break
                end
            end
        end
    end
    return fallback_mod === nothing ? Main : fallback_mod
end

"""
Attempt to hot-reload a Julia source file watched by a `HostExtension`.
Returns `(status = :ok | :restart_required | :error, error, bt)`.
Non-`.jl` files return `:ok` immediately because callbacks read them directly
from disk on recompile.
"""
function _reload_host_extension_file(mod::Module, fp::AbstractString)
    (endswith(fp, ".jl") && isfile(fp)) || return (status = :ok, error = nothing, bt = nothing)
    try
        Base.include(mod, abspath(fp))
        return (status = :ok, error = nothing, bt = nothing)
    catch e
        bt = catch_backtrace()
        msg = sprint(showerror, e)
        if occursin("invalid redefinition of constant", msg) ||
           occursin("invalid assignment to constant", msg) ||
           occursin("cannot assign a value to imported variable", msg) ||
           occursin("cannot assign variables in other modules", msg) ||
           occursin("Evaluation into the closed module", msg) ||
           occursin("cannot eval", msg)
            return (status = :restart_required, error = e, bt = bt)
        end
        return (status = :error, error = e, bt = bt)
    end
end

# =============================================================================
# Component Compilation
# =============================================================================

"""Render static routes once to discover deterministic island prop specializations."""
function discover_island_prop_variants!(app::App)
    clear_island_prop_variants!()
    empty_params = Dict{Symbol, String}()
    empty_query = Dict{Symbol, String}()
    route_layouts = _compute_route_layouts_map(app)
    for (route_path, component_fn) in app.routes
        (contains(route_path, ":") || contains(route_path, "*")) && continue
        _with_route_context(route_path, empty_params, empty_query) do
            page_vnode = _invoke_route_fn(component_fn, empty_params)
            layouts = get(route_layouts, route_path, Function[])
            if !isempty(layouts)
                page_vnode = _wrap_route_with_layouts(page_vnode, layouts, empty_params)
            end
            rendered = render_to_string(page_vnode)
            if app.layout !== nothing
                render_to_string(Base.invokelatest(app.layout, RawHtml(rendered)))
            end
        end
    end
    return nothing
end

"""
Compile all interactive island components to WASM via WasmTarget.jl.
"""
function compile_interactive_components(
    app::App;
    for_build::Bool = false,
    optimize_wasm::Bool = false,
    opt_level::Symbol = :Os,
)::Vector{CompiledInteractive}
    compiled = CompiledInteractive[]

    discover_island_prop_variants!(app)

    for ic in app.interactive
        if ic.component === nothing
            @warn "Skipping unloaded component: $(ic.name)"
            continue
        end

        island_name = Symbol(ic.name)
        cn = lowercase(ic.name)
        wasm_out_path = (for_build && !app.hash_assets) ?
            joinpath(app.output_dir, "_therapy", "islands", "$(cn).wasm") :
            nothing
        wasm_url = if for_build && !isempty(app.base_path)
            "$(app.base_path)/_therapy/islands/$(cn).wasm"
        else
            "/_therapy/islands/$(cn).wasm"
        end

        # ── Pre-bake fast path ──
        prebaked = nothing
        if app.prebaked_dir !== nothing
            src = _locate_island_source(app.components_dir, ic.name)
            prebaked = load_prebaked_island(app.prebaked_dir, ic.name, src)
        end

        local result
        if prebaked !== nothing
            println("  Loaded pre-baked $(ic.name)")
            result = prebaked
            if for_build && wasm_out_path !== nothing && !isempty(result.wasm_bytes)
                mkpath(dirname(wasm_out_path))
                write(wasm_out_path, result.wasm_bytes)
            end
        else
            println("  Compiling $(ic.name)...")
            try
                result = Base.invokelatest(
                    compile_island,
                    island_name;
                    optimize_wasm = optimize_wasm,
                    opt_level = opt_level,
                    wasm_out_path = wasm_out_path,
                    wasm_url = wasm_url,
                )
            catch e
                # A production build must never publish SSR-only shells for
                # islands whose WASM failed to compile.  Development can keep
                # serving the rest of the app while reporting the warning, but
                # static generation is a release gate and therefore fail-closed.
                for_build && rethrow()
                @warn "Failed to compile $(ic.name), skipping" exception = (
                    e,
                    catch_backtrace(),
                )
                continue
            end
        end

        if for_build && app.hash_assets && !isempty(result.wasm_bytes)
            h8 = bytes2hex(sha256(result.wasm_bytes))[1:8]
            hashed_file = "$(cn).$(h8).wasm"
            hashed_out = joinpath(app.output_dir, "_therapy", "islands", hashed_file)
            mkpath(dirname(hashed_out))
            write(hashed_out, result.wasm_bytes)
            new_url = (for_build && !isempty(app.base_path)) ?
                "$(app.base_path)/_therapy/islands/$(hashed_file)" :
                "/_therapy/islands/$(hashed_file)"
            new_js = replace(result.js, wasm_url => new_url)
            result = IslandJSOutput(
                new_js,
                result.component_name,
                result.n_signals,
                result.n_handlers,
                result.wasm_size,
                result.wasm_bytes,
            )
        end

        push!(
            compiled,
            CompiledInteractive(
                ic,
                result,
                "",        # html: SSR renders directly via therapy-island
                result.js, # inline JS IIFE
            ),
        )

        wasm_kb = round(result.wasm_size / 1024; digits = 1)
        println(
            "    WASM: $(wasm_kb) KB, $(result.n_signals) signals, $(result.n_handlers) handlers",
        )
    end

    return compiled
end

"""
Return the .jl source file that defines `@island <name>(...)`. Checks
`IslandDef.source_file` first, then falls back to filename match and grep.
"""
function _locate_island_source(components_dir::AbstractString, name::AbstractString)
    def = get(ISLAND_REGISTRY, Symbol(name), nothing)
    if def !== nothing && !isempty(def.source_file) && isfile(def.source_file)
        return def.source_file
    end
    isdir(components_dir) || return nothing
    target = lowercase(String(name))
    for (root, _, files) in walkdir(components_dir)
        for f in files
            endswith(f, ".jl") || continue
            lowercase(splitext(f)[1]) == target && return joinpath(root, f)
        end
    end
    needle_fn = "@island function $(name)("
    needle_bare = "@island $(name)("
    for (root, _, files) in walkdir(components_dir)
        for f in files
            endswith(f, ".jl") || continue
            path = joinpath(root, f)
            src = read(path, String)
            (occursin(needle_fn, src) || occursin(needle_bare, src)) && return path
        end
    end
    return nothing
end

"""
Compile a SINGLE interactive island component by name (for surgical HMR).
Returns the CompiledInteractive or nothing on failure.
"""
function compile_single_island(
    app::App,
    island_name::String;
    optimize_wasm::Bool = false,
    opt_level::Symbol = :Os,
    wasm_url::Union{String, Nothing} = nothing,
    use_preanalysis_cache::Bool = false,
    telemetry::Union{Nothing, Ref{Any}} = nothing,
)::Union{CompiledInteractive, Nothing}
    # Find the InteractiveComponent by name (case-insensitive)
    ic = nothing
    for c in app.interactive
        if lowercase(c.name) == lowercase(island_name)
            ic = c
            break
        end
    end

    if ic === nothing || ic.component === nothing
        @warn "Island not found or not loaded: $island_name"
        return nothing
    end

    cn = lowercase(ic.name)
    effective_url = wasm_url === nothing ? "/_therapy/islands/$(cn).wasm" : wasm_url

    t0 = time()
    local result
    try
        result = Base.invokelatest(
            compile_island,
            Symbol(ic.name);
            optimize_wasm = optimize_wasm,
            opt_level = opt_level,
            wasm_url = effective_url,
            use_preanalysis_cache = use_preanalysis_cache,
            telemetry = telemetry,
        )
    catch e
        @warn "Failed to compile $island_name" exception = (e, catch_backtrace())
        return nothing
    end

    elapsed = round((time() - t0) * 1000; digits = 0)
    wasm_kb = round(result.wasm_size / 1024; digits = 1)
    println("    $(ic.name): $(wasm_kb) KB, $(elapsed)ms")

    return CompiledInteractive(ic, result, "", result.js)
end

# =============================================================================
# HTML Generation
# =============================================================================

"""
Generate full HTML page or partial content with injected components.

If `partial=true`, returns just the page content area (for SPA navigation).
The page content is what goes inside #page-content, NOT the full Layout.

For true SPA behavior:
- Full page: Layout wraps route content
- Partial: Just the route content (swaps into #page-content)
"""
function generate_page(
    app::App,
    route_path::String,
    component_fn::Function,
    compiled_components::Vector{CompiledInteractive};
    for_build::Bool = false,
    partial::Bool = false,
    dev_mode::Bool = false,
    css_version::Int = 0,
    tailwind_built::Bool = app._tailwind_css_built,
    registered_island_names::Set{String} = Set{String}(),
    route_params::Dict{Symbol, String} = Dict{Symbol, String}(),
    layout_fns::Vector{Function} = Function[],
    css_asset_path::String = app._css_asset_path,
)
    # Render the route component (passing params when the route function accepts them)
    # Islands render directly as <therapy-island> elements via SSR
    page_node = _invoke_route_fn(component_fn, route_params)
    if !isempty(layout_fns)
        eff_layouts = partial && app.layout === nothing && length(layout_fns) > 1 ?
            layout_fns[2:end] :
            layout_fns
        page_node = _wrap_route_with_layouts(page_node, eff_layouts, route_params)
    end
    page_content = render_to_string(page_node)

    # For partial requests (SPA navigation), return just the page content
    # This swaps into #page-content, so we don't include Layout
    if partial
        # Find islands in page content
        islands_used = Set{String}()
        for cc in compiled_components
            selector = cc.component.container_selector
            component_name = lowercase(cc.component.name)
            if startswith(selector, "therapy-island")
                if contains(
                        page_content,
                        "therapy-island data-component=\"$component_name\"",
                    )
                    push!(islands_used, cc.component.name)
                end
            end
        end

        has_pending_island = dev_mode && (
            occursin("therapy-island data-component=\"", page_content) ||
            any(
                name -> contains(page_content, "therapy-island data-component=\"$name\""),
                registered_island_names,
            )
        )

        # Include hydration JS for islands in this page
        all_js = join(
            [cc.js for cc in compiled_components if cc.component.name in islands_used],
            "\n\n",
        )

        partial_html = page_content
        if !isempty(all_js) || has_pending_island
            # Signal runtime must load before island scripts (cross-island pub/sub)
            # In dev mode, emit it even while an island is still compiling in the background
            # so subsequent HMR island_update pushes always find window.__therapy and window.__tw.
            partial_html *= render_to_string(signal_runtime_script())
            if !isempty(all_js)
                partial_html *= """
<script>
$(all_js)
</script>
"""
            end
        end
        return partial_html
    end

    # For full page renders, apply Layout if configured
    if app.layout !== nothing
        content = render_to_string(Base.invokelatest(app.layout, RawHtml(page_content)))
    else
        content = page_content
    end

    # For therapy-island selectors, the content is already rendered by SSR
    # For legacy #id selectors, inject compiled HTML into placeholder containers
    # Track which islands are actually used on this page
    islands_used = Set{String}()

    for cc in compiled_components
        selector = cc.component.container_selector
        component_name = lowercase(cc.component.name)

        if startswith(selector, "therapy-island")
            # Check if this island is actually in the rendered content
            if contains(content, "therapy-island data-component=\"$component_name\"")
                push!(islands_used, cc.component.name)
            end
        else
            # Legacy: inject into placeholder div with ID
            id = lstrip(selector, '#')
            pattern = Regex("<div[^>]*id=\"$id\"[^>]*>.*?</div>", "s")
            if contains(content, "id=\"$id\"")
                replacement = "<div id=\"$id\">$(cc.html)</div>"
                content = replace(content, pattern => replacement)
                push!(islands_used, cc.component.name)
            end
        end
    end

    has_pending_island = dev_mode && (
        occursin("therapy-island data-component=\"", content) ||
        any(
            name -> contains(content, "therapy-island data-component=\"$name\""),
            registered_island_names,
        )
    )

    # Only include hydration JS for islands actually used on this page
    all_js = join(
        [cc.js for cc in compiled_components if cc.component.name in islands_used],
        "\n\n",
    )

    # Generate page title
    page_title = if route_path == "/"
        app.title
    else
        "$(titlecase(replace(strip(route_path, '/'), "-" => " "))) - $(app.title)"
    end

    # Build HTML document
    # No <base href> tag — it breaks #hash anchor links (same issue as Astro/Vue/Next.js).
    # Instead, all URLs are prefixed with base_path at build time.
    effective_base_path = for_build ? app.base_path : ""
    html = """
<!DOCTYPE html>
<html lang="en" data-base-path="$(effective_base_path)">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>$(escape_html(page_title))</title>
"""

    fav_tag = _favicon_tag(app, for_build)
    if !isempty(fav_tag)
        html *= "    $(fav_tag)\n"
    end

    if app.dark_mode
        html *= """
    <script>
        (function() {
            try {
                var bp = document.documentElement.getAttribute('data-base-path') || '';
                var sk = bp ? 'therapy-theme:' + bp : 'therapy-theme';
                var tk = bp ? 'suite-active-theme:' + bp : 'suite-active-theme';
                var s = localStorage.getItem(sk);
                var isDark = s === 'dark' || (!s && window.matchMedia('(prefers-color-scheme: dark)').matches);
                if (isDark) {
                    document.documentElement.classList.add('dark');
                }
                document.documentElement.style.colorScheme = isDark ? 'dark' : 'light';
                var t = localStorage.getItem(tk);
                if (t && t !== 'default') {
                    document.documentElement.setAttribute('data-theme', t);
                }
            } catch (e) {}
        })();
    </script>
"""
    end

    if app.tailwind
        if tailwind_built
            # Use compiled CSS (both dev and build modes)
            css_path = if for_build && !isempty(app.base_path)
                "$(app.base_path)$(css_asset_path)"
            elseif dev_mode && css_version > 0
                "/styles.css?v=$(css_version)"
            else
                css_asset_path
            end
            html *= """
    <link rel="stylesheet" href="$css_path">
"""
        else
            # Fallback: CDN (only if Tailwind CLI unavailable)
            html *= """
    <script src="https://cdn.tailwindcss.com"></script>
    <script>
        tailwind.config = {
            darkMode: 'class',
            theme: {
                extend: {
                    fontFamily: {
                        sans: ['Optima', 'Palatino Linotype', 'Book Antiqua', 'EB Garamond', 'serif'],
                        serif: ['EB Garamond', 'Palatino Linotype', 'Book Antiqua', 'Georgia', 'serif'],
                    }
                }
            }
        }
    </script>
"""
        end
    end

    prism_css = isempty(app.prism_languages) ?
        "" :
        "\n    <link rel=\"stylesheet\" href=\"https://cdnjs.cloudflare.com/ajax/libs/prism/1.29.0/themes/prism-tomorrow.min.css\">"
    head_extra_block = isempty(app.head_extra) ? "" : "\n    $(app.head_extra)"

    prism_scripts = if isempty(app.prism_languages)
        ""
    else
        lang_tags = join(
            [
                "    <script src=\"https://cdnjs.cloudflare.com/ajax/libs/prism/1.29.0/components/prism-$(lang).min.js\"></script>"
                for lang in app.prism_languages
            ],
            "\n",
        )
        "    <script src=\"https://cdnjs.cloudflare.com/ajax/libs/prism/1.29.0/prism.min.js\"></script>\n$(lang_tags)\n"
    end

    fonts_block = app.google_fonts ? """
    <link rel="preconnect" href="https://fonts.googleapis.com">
    <link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
    <link href="https://fonts.googleapis.com/css2?family=EB+Garamond:ital,wght@0,400;0,500;0,600;0,700;1,400&display=swap" rel="stylesheet">""" : ""

    html *= """$(fonts_block)$(prism_css)
    <style>
        html { scroll-behavior: smooth; }
        @media (prefers-reduced-motion: reduce) { html { scroll-behavior: auto; } }
        h2[id], h3[id], section[id] { scroll-margin-top: 5.5rem; }
        pre code { font-family: 'JuliaMono', 'Fira Code', 'JetBrains Mono', monospace; }
    </style>$(head_extra_block)
</head>
<body class="antialiased">
<div id="therapy-content">
$(content)
</div>
$(prism_scripts)"""

    if !isempty(all_js) || has_pending_island
        # Signal runtime must load before island scripts (cross-island pub/sub & __tw DOM host)
        html *= render_to_string(signal_runtime_script())
        if !isempty(all_js)
            html *= """
    <script>
$(all_js)
    </script>
"""
        end
    end

    # Include client-side router script for View Transitions / soft navigation
    # Enabled by default; opt out via App(view_transitions = false) or per-link data-therapy-reload.
    # IMPORTANT: Only use base_path in build mode. In dev mode, use empty string so
    # relative paths like "./book/" resolve correctly to "/book/" (not "/Therapy.jl/book/")
    if app.view_transitions
        router_base_path = for_build ? app.base_path : ""
        router_js = render_to_string(client_router_script(
            content_selector = "#page-content",
            base_path = router_base_path,
        ))
        html *= router_js
    end

    # Include WebSocket client script only for live server (not static SSG builds,
    # where no /ws endpoint exists and reconnect loops would spam browser console 404s).
    # Production `serve` passes dev_mode = false so HMR eval and dev overlays are omitted.
    if !for_build
        ws_js = render_to_string(websocket_client_script(; enable_hmr = dev_mode))
        html *= ws_js
    end

    html *= """
</body>
</html>
"""

    return html
end

# =============================================================================
# Development Server with HMR
# =============================================================================

# HMR change types — defined at module top level (required for @enum)
@enum HMRChangeType HMR_COMPONENT HMR_ROUTE HMR_CSS HMR_STATIC HMR_TOML_CONFIG HMR_APP_CONFIG HMR_HOST_EXT

struct HMREvent
    change_type::HMRChangeType
    file_path::String
end

"""
Handle returned by `dev(app; async = true)` or `serve(app; async = true)`.
Call `close(handle)` to cleanly stop the HTTP server, file watchers, and background workers.
"""
mutable struct DevServerHandle
    server::Any
    port::Int
    host::String
    state::Union{Nothing, DevState}
    _close_fn::Function
end

Base.close(h::DevServerHandle) = h._close_fn()
Base.isopen(h::DevServerHandle) = h.server !== nothing && isopen(h.server)

# Editor temp / swap / OS metadata files to ignore in file watchers
function _is_ignored_watch_filename(filename::AbstractString)::Bool
    isempty(filename) && return true
    (startswith(filename, ".") || startswith(filename, "#") || endswith(filename, "~")) && return true
    (endswith(filename, ".swp") || endswith(filename, ".swo") || endswith(filename, ".tmp")) && return true
    return false
end

"""
Parse query string parameters from a raw HTTP request target (e.g. `/_therapy/wait?since=2&timeout=5`).
"""
function _parse_query_params_simple(target::AbstractString)::Dict{String, String}
    params = Dict{String, String}()
    q = HTTP.URI(String(target)).query
    isempty(q) && return params
    for pair in split(q, '&'; keepempty = false)
        kv = split(pair, '='; limit = 2)
        k = try
            HTTP.URIs.unescapeuri(kv[1])
        catch
            String(kv[1])
        end
        v = length(kv) == 2 ? (
            try
                HTTP.URIs.unescapeuri(kv[2])
            catch
                String(kv[2])
            end
        ) : ""
        params[k] = v
    end
    return params
end

"""
Derive the project root directory for an `App` (used for relative error paths and
config/Tailwind discovery).
"""
function _resolve_app_root(app::App)::String
    if app.config_file !== nothing && !isempty(app.config_file)
        return dirname(abspath(app.config_file))
    end
    for dir in (app.routes_dir, app.components_dir)
        isempty(dir) && continue
        ap = abspath(dir)
        parent = dirname(ap)
        if basename(parent) == "src"
            return dirname(parent)
        end
        return parent
    end
    return abspath(".")
end

"""
Locate the Tailwind root directory (`input.css` location) and relative `@source` globs
for an `App`, preferring the app's own directory tree over `pwd()` so isolated apps
and tests never touch unrelated directories.
"""
function _find_tailwind_root(app::App)::Tuple{String, Vector{String}}
    app_root = _resolve_app_root(app)
    candidates = String[]
    for d in (
        app_root,
        dirname(abspath(app.routes_dir)),
        dirname(abspath(app.components_dir)),
        abspath("."),
    )
        isempty(d) && continue
        d in candidates || push!(candidates, d)
    end

    docs_dir = app_root
    found_existing = false
    for dir in candidates
        if isfile(joinpath(dir, "input.css"))
            docs_dir = dir
            found_existing = true
            break
        end
    end
    if !found_existing && !isdir(docs_dir)
        docs_dir = abspath(".")
    end

    routes_rel = replace(relpath(abspath(app.routes_dir), abspath(docs_dir)), "\\" => "/")
    components_rel = replace(relpath(abspath(app.components_dir), abspath(docs_dir)), "\\" => "/")
    source_paths = String[
        "./$(routes_rel)/**/*.jl",
        "./$(components_rel)/**/*.jl",
    ]
    return (docs_dir, source_paths)
end

"""
Render a standalone GroupTherapyOrg-styled 500 dev error page with HMR WebSocket
auto-reload so fixing the file immediately recovers the browser tab.
"""
function _render_dev_error_page(err::DevError)::String
    loc = isempty(err.file) ? err.target :
        (err.line > 0 ? "$(err.file):$(err.line)" : err.file)
    ws_js = render_to_string(websocket_client_script(; enable_hmr = true))
    stack_html = isempty(err.stacktrace) ? "" :
        "<pre class=\"stack\">$(escape_html(err.stacktrace))</pre>"
    return """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>Therapy Dev Error — $(escape_html(err.kind))</title>
<style>
  :root { color-scheme: light dark; }
  body { margin: 0; min-height: 100vh; background: #f8f7f4; color: #1a1a18; font-family: "EB Garamond", Georgia, serif; display: flex; justify-content: center; padding: 48px 20px; box-sizing: border-box; }
  @media (prefers-color-scheme: dark) {
    body { background: #0e0e0d; color: #efece6; }
    .card { background: #161614 !important; border-color: rgba(239,236,230,0.14) !important; border-top-color: #C45B5B !important; }
    .hdr { background: #0e0e0d !important; border-bottom-color: rgba(239,236,230,0.12) !important; }
    .stack { background: #0e0e0d !important; border-color: rgba(239,236,230,0.12) !important; color: #a8a49c !important; }
    .loc { color: #C45B5B !important; }
  }
  .card { width: 100%; max-width: 780px; align-self: flex-start; background: #ffffff; border: 1px solid rgba(26,26,24,0.12); border-top: 3px solid #A64B4B; border-radius: 10px; box-shadow: 0 18px 42px rgba(0,0,0,0.12); overflow: hidden; }
  .hdr { padding: 14px 20px; background: #f8f7f4; border-bottom: 1px solid rgba(26,26,24,0.10); display: flex; align-items: center; gap: 10px; }
  .badge { font-family: ui-monospace, "JuliaMono", Menlo, monospace; font-size: 11px; text-transform: uppercase; letter-spacing: 0.04em; padding: 3px 8px; border-radius: 999px; background: rgba(166,75,75,0.10); color: #A64B4B; border: 1px solid #A64B4B; }
  .body { padding: 20px; }
  .loc { font-family: ui-monospace, "JuliaMono", Menlo, monospace; font-size: 12.5px; color: #A64B4B; font-weight: 600; margin-bottom: 10px; }
  .msg { font-family: ui-monospace, "JuliaMono", Menlo, monospace; font-size: 13.5px; line-height: 1.55; white-space: pre-wrap; word-break: break-word; margin: 0; }
  .stack { margin-top: 14px; padding: 12px 14px; border-radius: 6px; background: #f8f7f4; border: 1px solid rgba(26,26,24,0.10); font-family: ui-monospace, "JuliaMono", Menlo, monospace; font-size: 12px; line-height: 1.45; color: #63615b; white-space: pre-wrap; overflow-x: auto; }
</style>
</head>
<body>
  <div class="card">
    <div class="hdr">
      <span class="badge">$(escape_html(err.kind))</span>
      <strong>Therapy Dev Error</strong>
    </div>
    <div class="body">
      <div class="loc">$(escape_html(loc))</div>
      <pre class="msg">$(escape_html(err.message))</pre>
      $(stack_html)
    </div>
  </div>
  $(ws_js)
</body>
</html>"""
end

"""
Render static routes once to populate `ISLAND_PROP_VARIANTS` and compute per-island
SSR markup hashes (used by HMR to decide whether an island needs an SSR DOM refresh
before WASM re-hydration). In `dev` mode, captures route SSR errors into `dev_state`
instead of swallowing them silently.
"""
function _discover_and_hash_routes!(
    app::App,
    dev_state::Union{Nothing, DevState},
    app_root::String,
)::Dict{String, String}
    clear_island_prop_variants!()
    rendered_routes = Pair{String, String}[]
    empty_params = Dict{Symbol, String}()
    empty_query = Dict{Symbol, String}()
    route_layouts = _compute_route_layouts_map(app)

    for (route_path, component_fn) in app.routes
        (contains(route_path, ":") || contains(route_path, "*")) && continue
        try
            html = _with_route_context(route_path, empty_params, empty_query) do
                node = _invoke_route_fn(component_fn, empty_params)
                layouts = get(route_layouts, route_path, Function[])
                isempty(layouts) || (node = _wrap_route_with_layouts(node, layouts, empty_params))
                s = render_to_string(node)
                if app.layout !== nothing
                    s = render_to_string(Base.invokelatest(app.layout, RawHtml(s)))
                end
                return s
            end
            push!(rendered_routes, route_path => html)
            if dev_state !== nothing
                lock(dev_state.lock) do
                    delete!(dev_state.ssr_errors, route_path)
                end
            end
        catch e
            bt = catch_backtrace()
            if dev_state !== nothing
                err = make_dev_error("ssr", route_path, e, bt; app_root = app_root)
                lock(dev_state.lock) do
                    dev_state.ssr_errors[route_path] = err
                end
            end
        end
    end

    hashes = Dict{String, String}()
    for ic in app.interactive
        cn = lowercase(ic.name)
        needle = "data-component=\"$(cn)\""
        io = IOBuffer()
        for (rp, html) in rendered_routes
            if occursin(needle, html)
                println(io, rp)
                println(io, html)
            end
        end
        hashes[cn] = bytes2hex(sha256(take!(io)))
    end
    return hashes
end

"""
Find an available TCP port starting at `start_port`.
"""
function _find_available_port(host::String, start_port::Int, max_attempts::Int = 10)::Int
    for attempt in 0:(max_attempts - 1)
        test_port = start_port + attempt
        try
            srv = Sockets.listen(Sockets.IPv4(host), test_port)
            close(srv)
            return test_port
        catch
            if attempt == max_attempts - 1
                error(
                    "Could not find available port (tried $start_port-$(start_port + max_attempts - 1))",
                )
            end
        end
    end
    return start_port
end

"""
Shared HTTP server implementation for `dev` (`dev_mode = true`) and `serve` (`dev_mode = false`).

In `dev_mode = true`:
- Instant HTTP startup with background + on-demand WasmGC island compilation
- Two-tier content-addressed island caching (Tier-1 pre-analysis + Tier-2 WASM)
- Hash-diffed 50ms Tailwind CSS HMR (`<link>` swap, `Cache-Control: no-store`)
- Live disk-backed static serving with 350ms trailing-edge debounce (clean Snapshot.jl boundary)
- Declarative `therapy.toml` hot-reload and non-destructive `config_changed` notice
- Agent-first JSON endpoints: `/_therapy/health`, `/_therapy/status`, `/_therapy/wait`, `/_therapy/rebuild`
- Loud structured errors in `/_therapy/status` and Shadow-DOM browser overlay

In `dev_mode = false` (`serve`):
- Eager fail-closed island compilation
- Zero file watchers, zero `/_therapy/status|wait|health|rebuild` endpoints, `enable_hmr = false`
- Cached `serve_mount` static serving and sanitized 500 responses
"""
function _serve(
    app::App;
    port::Int = 8080,
    host::String = "127.0.0.1",
    optimize_wasm::Bool = false,
    opt_level::Symbol = :Os,
    dev_mode::Bool = true,
    eager::Bool = false,
    async::Bool = false,
    watch_app_file::Bool = true,
)
    app_root = _resolve_app_root(app)
    compiler_lock = ReentrantLock()
    css_lock = ReentrantLock()

    if dev_mode
        println("\n━━━ Therapy.jl Dev Server ━━━")
        println("Hot Module Replacement enabled (near-zero-restart mode)")
    else
        println("\n━━━ Therapy.jl Server ━━━")
    end

    # Resolve declarative therapy.toml if configured or present at project root
    toml_path = if app.config_file !== nothing && !isempty(app.config_file)
        abspath(app.config_file)
    else
        candidate = joinpath(app_root, "therapy.toml")
        isfile(candidate) ? candidate : nothing
    end

    dev_state = dev_mode ? DevState(app_root; tailwind_enabled = app.tailwind) : nothing
    prod_snapshot = Ref{ServerSnapshot}(ServerSnapshot())

    # Apply declarative therapy.toml before loading routes/components
    if toml_path !== nothing && isfile(toml_path)
        lock(compiler_lock) do
            try
                apply_config_file!(app, toml_path)
            catch e
                bt = catch_backtrace()
                if dev_mode
                    err = make_dev_error("config", "therapy.toml", e, bt; app_root = app_root, file = toml_path)
                    lock(dev_state.lock) do
                        dev_state.config_error = err
                    end
                    @error "Error reading therapy.toml" exception = (e, bt)
                else
                    rethrow()
                end
            end
        end
    end

    # Initial app load (components, routes, layout)
    lock(compiler_lock) do
        load_app!(app)
    end

    # Mutable asset registries protected by compiler_lock / css_lock; HTTP handlers only
    # ever read immutable `ServerSnapshot` references.
    compiled_map = Dict{String, CompiledInteractive}()
    wasm_map = Dict{String, Vector{UInt8}}()
    css_bytes_ref = Ref{Vector{UInt8}}(UInt8[])
    css_version_ref = Ref{Int}(0)
    css_hash_ref = Ref{String}("")
    tailwind_built_ref = Ref{Bool}(false)

    function _publish_snapshot!()
        ordered = CompiledInteractive[]
        island_names = Set{String}()
        for ic in app.interactive
            cn = lowercase(ic.name)
            push!(island_names, cn)
            cc = get(compiled_map, cn, nothing)
            if cc !== nothing
                push!(ordered, cc)
            end
        end
        css_asset = (!dev_mode && app.hash_assets && !isempty(css_hash_ref[])) ?
            "/styles.$(css_hash_ref[][1:8]).css" :
            "/styles.css"
        app._css_asset_path = css_asset
        wasm_urls = Dict{String, String}()
        for (cn, wb) in wasm_map
            if !dev_mode && app.hash_assets && !isempty(wb)
                h8 = bytes2hex(sha256(wb))[1:8]
                wasm_urls[cn] = "/_therapy/islands/$(cn).$(h8).wasm"
            else
                wasm_urls[cn] = "/_therapy/islands/$(cn).wasm"
            end
        end
        snap = ServerSnapshot(
            copy(app.routes),
            ordered,
            copy(wasm_map),
            copy(css_bytes_ref[]),
            css_version_ref[],
            tailwind_built_ref[],
            island_names,
            _compile_api_routes(app.api_routes),
            _compute_route_layouts_map(app),
            copy(app._route_catch_all_params),
            css_asset,
            wasm_urls,
        )
        if dev_state !== nothing
            set_snapshot!(dev_state, snap)
        else
            prod_snapshot[] = snap
        end
        return snap
    end

    # ── Tailwind CSS build / hash-diffed HMR ──
    function rebuild_css!(; broadcast::Bool = true, force_push::Bool = false)::Bool
        if !app.tailwind
            if dev_state !== nothing
                lock(dev_state.lock) do
                    dev_state.css.status = :disabled
                    dev_state.css.error = nothing
                end
            end
            return false
        end

        return lock(css_lock) do
            docs_dir, source_paths = _find_tailwind_root(app)
            input_path = ensure_tailwind_input(docs_dir; source_paths = source_paths)
            css_output = tempname() * ".css"

            if dev_state !== nothing
                lock(dev_state.lock) do
                    dev_state.css.status = :building
                end
            end

            res = build_tailwind_css_detailed(
                input_css = input_path,
                output_file = css_output,
                minify = !dev_mode,
                cwd = docs_dir,
            )

            if res.ok && isfile(css_output)
                new_bytes = read(css_output)
                rm(css_output, force = true)
                new_hash = bytes2hex(sha256(new_bytes))
                changed = (new_hash != css_hash_ref[]) || force_push

                css_bytes_ref[] = new_bytes
                css_hash_ref[] = new_hash
                tailwind_built_ref[] = true
                app._tailwind_css_built = true
                if changed || css_version_ref[] == 0
                    css_version_ref[] += 1
                end

                ver = css_version_ref[]
                if dev_state !== nothing
                    lock(dev_state.lock) do
                        dev_state.css.status = :ok
                        dev_state.css.hash = new_hash
                        dev_state.css.version = ver
                        dev_state.css.size_bytes = length(new_bytes)
                        dev_state.css.duration_ms = res.duration_ms
                        dev_state.css.error = nothing
                        dev_state.css.updated_at = time()
                    end
                end

                _publish_snapshot!()

                if dev_mode && broadcast
                    broadcast_all(Dict(
                        "type" => "hmr",
                        "event" => "clear_error",
                        "kind" => "css",
                        "target" => "tailwind",
                    ))
                    if changed
                        broadcast_all(Dict(
                            "type" => "hmr",
                            "event" => "css_update",
                            "href" => "/styles.css?v=$(ver)",
                            "version" => ver,
                        ))
                        println(
                            "  CSS HMR: /styles.css?v=$(ver) ($(round(length(new_bytes) / 1024; digits = 1)) KB, $(round(res.duration_ms; digits = 0))ms) → $(ws_connection_count()) clients",
                        )
                    end
                end
                return changed
            else
                rm(css_output, force = true)
                # Preserve last-known-good `css_bytes_ref[]` so page stays styled while error is shown
                if dev_state !== nothing
                    css_err = DevError(
                        "css",
                        "tailwind",
                        _rel_dev_path(app_root, input_path),
                        0,
                        res.error,
                        "",
                        time(),
                    )
                    lock(dev_state.lock) do
                        dev_state.css.status = :error
                        dev_state.css.duration_ms = res.duration_ms
                        dev_state.css.error = css_err
                        dev_state.css.updated_at = time()
                    end
                    if broadcast
                        broadcast_all(Dict(
                            "type" => "hmr",
                            "event" => "error",
                            "error" => dev_error_to_dict(css_err),
                        ))
                    end
                end
                @warn "Tailwind CSS build failed: $(res.error)"
                return false
            end
        end
    end

    if app.tailwind
        println("\nBuilding Tailwind CSS...")
        rebuild_css!(; broadcast = false)
        if tailwind_built_ref[]
            println("  Built: $(round(length(css_bytes_ref[]) / 1024; digits = 1)) KB")
        end
    end

    # ── Production mode (`serve`): eager fail-closed compile, zero watchers ──
    if !dev_mode
        println("\nCompiling interactive components (fail-closed)...")
        compiled_list = lock(compiler_lock) do
            compile_interactive_components(
                app;
                for_build = true,
                optimize_wasm = optimize_wasm,
                opt_level = opt_level,
            )
        end
        for cc in compiled_list
            cn = lowercase(cc.component.name)
            compiled_map[cn] = cc
            if !isempty(cc.compiled.wasm_bytes)
                wasm_map[cn] = cc.compiled.wasm_bytes
            end
        end
        _publish_snapshot!()

        actual_port = _find_available_port(host, port)
        if actual_port != port
            println("\nNote: Port $port in use, using port $actual_port instead")
        end
        println("\nStarting production server on http://$host:$actual_port")

        function prod_route_handler(req::HTTP.Request)
            uri = HTTP.URI(req.target)
            path = uri.path == "" ? "/" : String(uri.path)
            is_partial = any(
                h -> lowercase(String(h.first)) == "x-therapy-partial" &&
                    String(h.second) == "1",
                req.headers,
            )
            snap = prod_snapshot[]
            matched = _match_app_route(snap.routes, path, snap.route_catch_all_params)
            if matched !== nothing
                route_pattern, component_fn, params = matched
                q = isempty(uri.query) ? Dict{Symbol, String}() : parse_query_string(String(uri.query))
                layouts = get(snap.route_layouts, route_pattern, Function[])
                try
                    html = with_suppressed_prop_recording() do
                        _with_route_context(path, params, q) do
                            Base.invokelatest(
                                generate_page,
                                app,
                                path,
                                component_fn,
                                snap.compiled_components;
                                partial = is_partial,
                                dev_mode = false,
                                css_version = snap.css_version,
                                tailwind_built = snap.tailwind_built,
                                registered_island_names = snap.island_names,
                                route_params = params,
                                layout_fns = layouts,
                                css_asset_path = snap.css_asset_path,
                            )
                        end
                    end
                    return HTTP.Response(
                        200,
                        ["Content-Type" => "text/html; charset=utf-8"],
                        body = html,
                    )
                catch e
                    @error "Error rendering page $path" exception = (e, catch_backtrace())
                    return HTTP.Response(
                        500,
                        ["Content-Type" => "text/plain; charset=utf-8"],
                        body = "Internal Server Error",
                    )
                end
            end

            if !isempty(snap.api_routes)
                try
                    api_resp = _dispatch_api_routes(snap.api_routes, req)
                    api_resp !== nothing && return api_resp
                catch e
                    @error "Error handling API route $path" exception = (e, catch_backtrace())
                    return HTTP.Response(
                        500,
                        ["Content-Type" => "text/plain; charset=utf-8"],
                        body = "Internal Server Error",
                    )
                end
            end

            mount = find_static_mount(app, String(path))
            if mount !== nothing
                try
                    return serve_mount(mount, req)
                catch e
                    @error "Error serving static file $path" exception = (e, catch_backtrace())
                    return HTTP.Response(
                        500,
                        ["Content-Type" => "text/plain; charset=utf-8"],
                        body = "Internal Server Error",
                    )
                end
            end

            return HTTP.Response(
                404,
                ["Content-Type" => "text/plain; charset=utf-8"],
                body = "Not Found",
            )
        end

        composed_prod = compose_middleware(prod_route_handler, app.middleware)

        function prod_stream_handler(stream::HTTP.Stream)
            request = stream.message
            path = HTTP.URI(request.target).path
            path = path == "" ? "/" : path

            if handle_ws_upgrade(stream)
                return
            end

            snap = prod_snapshot[]
            if (path == "/styles.css" || path == snap.css_asset_path) && !isempty(snap.css_bytes)
                cc_hdr = (app.hash_assets && path == snap.css_asset_path && path != "/styles.css") ?
                    "public, max-age=31536000, immutable" :
                    "public, max-age=3600"
                css = HTTP.Response(
                    200,
                    [
                        "Content-Type" => "text/css; charset=utf-8",
                        "Cache-Control" => cc_hdr,
                    ];
                    body = snap.css_bytes,
                )
                return HTTP.streamhandler(_ -> css)(stream)
            end

            if startswith(path, "/_therapy/islands/") && endswith(path, ".wasm")
                raw_cn = replace(basename(path), r"(?:\.[0-9a-f]{8})?\.wasm$" => "")
                wbytes = get(snap.wasm_bytes, raw_cn, nothing)
                if wbytes !== nothing
                    cc_hdr = app.hash_assets ?
                        "public, max-age=31536000, immutable" :
                        "public, max-age=3600"
                    resp = HTTP.Response(
                        200,
                        [
                            "Content-Type" => "application/wasm",
                            "Cache-Control" => cc_hdr,
                        ];
                        body = wbytes,
                    )
                    return HTTP.streamhandler(_ -> resp)(stream)
                end
            end

            HTTP.streamhandler(composed_prod)(stream)
        end

        server = HTTP.listen!(prod_stream_handler, host, actual_port)
        closed = Threads.Atomic{Bool}(false)
        close_prod = function ()
            Threads.atomic_xchg!(closed, true) && return nothing
            try
                close(server)
            catch
            end
            return nothing
        end
        handle = DevServerHandle(server, actual_port, host, nothing, close_prod)
        async && return handle

        try
            wait(server)
        catch e
            if e isa InterruptException
                println("\nShutting down server...")
                close(handle)
            else
                rethrow(e)
            end
        end
        return handle
    end

    # =========================================================================
    # Development Mode (`dev_mode = true`)
    # =========================================================================

    running = Threads.Atomic{Bool}(true)
    hmr_channel = Channel{HMREvent}(128)
    watcher_lock = ReentrantLock()
    watched_dirs = Set{Tuple{String, Symbol}}()
    watcher_tasks = Task[]
    host_ext_watch_files = Set{String}()
    host_ext_watch_dirs = Set{String}()
    stale_host_ext_files = Set{String}()
    island_queue = String[]
    island_queue_cond = Threads.Condition(dev_state.lock)

    # Dynamic helper to attach watchers to newly discovered directories (and helper dirs)
    function _watch_dir_loop!(dir::String, mode::Symbol)
        isdir(dir) || return false
        ap = abspath(dir)
        should_start = lock(watcher_lock) do
            key = (ap, mode)
            if key in watched_dirs
                false
            else
                push!(watched_dirs, key)
                true
            end
        end
        should_start || return false

        t = @async begin
            while running[] && isopen(hmr_channel)
                try
                    (filename, _events) = FileWatching.watch_folder(ap, 0.25)
                    (!running[] || !isopen(hmr_channel)) && break
                    _is_ignored_watch_filename(filename) && continue

                    filepath = joinpath(ap, filename)

                    # Dynamically watch newly created subdirectories
                    if isdir(filepath)
                        if mode in (:components, :routes, :static)
                            _watch_tree!(filepath, mode)
                            if mode == :routes
                                for (r, _, fs) in walkdir(filepath)
                                    for f in fs
                                        endswith(f, ".jl") || continue
                                        isopen(hmr_channel) && put!(hmr_channel, HMREvent(HMR_ROUTE, joinpath(r, f)))
                                    end
                                end
                            elseif mode == :static
                                isopen(hmr_channel) && put!(hmr_channel, HMREvent(HMR_STATIC, filepath))
                            end
                        elseif mode == :host_ext
                            in_watched_dir = lock(watcher_lock) do
                                _norm_path_key(ap) in host_ext_watch_dirs
                            end
                            if in_watched_dir
                                lock(watcher_lock) do
                                    push!(host_ext_watch_dirs, _norm_path_key(filepath))
                                end
                                _watch_tree!(filepath, :host_ext)
                            end
                        end
                        continue
                    end

                    if mode == :components
                        if endswith(filename, ".jl")
                            put!(hmr_channel, HMREvent(HMR_COMPONENT, filepath))
                        elseif endswith(filename, ".css")
                            put!(hmr_channel, HMREvent(HMR_CSS, filepath))
                        end
                    elseif mode == :routes
                        if endswith(filename, ".jl")
                            put!(hmr_channel, HMREvent(HMR_ROUTE, filepath))
                        elseif endswith(filename, ".css")
                            put!(hmr_channel, HMREvent(HMR_CSS, filepath))
                        end
                    elseif mode == :static
                        put!(hmr_channel, HMREvent(HMR_STATIC, filepath))
                    elseif mode == :host_ext
                        should_fire = lock(watcher_lock) do
                            (_norm_path_key(ap) in host_ext_watch_dirs) ||
                                (_norm_path_key(filepath) in host_ext_watch_files)
                        end
                        if should_fire
                            put!(hmr_channel, HMREvent(HMR_HOST_EXT, filepath))
                        end
                    elseif mode == :root_meta
                        if filename == "therapy.toml" || (toml_path !== nothing && _norm_path_key(filepath) == _norm_path_key(toml_path))
                            put!(hmr_channel, HMREvent(HMR_TOML_CONFIG, filepath))
                        elseif endswith(filename, ".css")
                            put!(hmr_channel, HMREvent(HMR_CSS, filepath))
                        elseif watch_app_file && (
                            filename == "Project.toml" ||
                            filename == "Manifest.toml" ||
                            (!isempty(PROGRAM_FILE) && isfile(PROGRAM_FILE) && _norm_path_key(filepath) == _norm_path_key(PROGRAM_FILE))
                        )
                            put!(hmr_channel, HMREvent(HMR_APP_CONFIG, filepath))
                        end
                    end
                catch e
                    e isa InvalidStateException && break
                    e isa InterruptException && break
                    !running[] && break
                    @error "HMR watcher error in $ap" exception = (e, catch_backtrace())
                    sleep(0.25)
                end
            end
        end
        lock(watcher_lock) do
            push!(watcher_tasks, t)
        end
        return true
    end

    function _watch_tree!(dir::String, mode::Symbol)::Int
        isdir(dir) || return 0
        count = 0
        if _watch_dir_loop!(dir, mode)
            count += 1
        end
        for (root, subdirs, _) in walkdir(dir)
            for sd in subdirs
                startswith(sd, ".") && continue
                if _watch_dir_loop!(joinpath(root, sd), mode)
                    count += 1
                end
            end
        end
        return count
    end

    function _sync_host_ext_watchers!()::Int
        added = 0
        for ext in active_host_extensions()
            for p in ext.watch_files
                isempty(p) && continue
                ap = abspath(p)
                if isdir(ap)
                    lock(watcher_lock) do
                        push!(host_ext_watch_dirs, _norm_path_key(ap))
                        for (root, subdirs, _) in walkdir(ap)
                            filter!(d -> !startswith(d, ".") && d != "node_modules", subdirs)
                            for sd in subdirs
                                push!(host_ext_watch_dirs, _norm_path_key(joinpath(root, sd)))
                            end
                        end
                    end
                    added += _watch_tree!(ap, :host_ext)
                else
                    lock(watcher_lock) do
                        push!(host_ext_watch_files, _norm_path_key(ap))
                    end
                    parent_dir = dirname(ap)
                    if isdir(parent_dir) && _watch_dir_loop!(parent_dir, :host_ext)
                        added += 1
                    end
                end
            end
        end
        return added
    end

    # Ensure island state entries exist for every registered `app.interactive` component
    function _sync_dev_island_entries!(ssr_hashes::Dict{String, String} = Dict{String, String}())
        lock(dev_state.lock) do
            for ic in app.interactive
                cn = lowercase(ic.name)
                src = something(_locate_island_source(app.components_dir, ic.name), "")
                ist = get(dev_state.islands, cn, nothing)
                if ist === nothing
                    ist = IslandBuildState(ic.name, _rel_dev_path(app_root, src))
                    dev_state.islands[cn] = ist
                elseif !isempty(src)
                    ist.source_file = _rel_dev_path(app_root, src)
                end
                if haskey(ssr_hashes, cn) && isempty(ist.ssr_hash)
                    ist.ssr_hash = ssr_hashes[cn]
                end
            end
        end
        for ic in app.interactive
            cn = lowercase(ic.name)
            src = _locate_island_source(app.components_dir, ic.name)
            if src !== nothing && isfile(src)
                register_island_deps!(dev_state, cn, [src])
            end
        end
    end

    # Compile a single island under `compiler_lock`, updating `DevState`, `ServerSnapshot`,
    # transitive `file_to_islands`, and broadcasting HMR events when requested.
    function _compile_one_island!(
        cn::String;
        broadcast::Bool = true,
        ssr_changed::Bool = false,
        wasm_ver::Int = 0,
    )::Bool
        # Locate InteractiveComponent
        ic = lock(compiler_lock) do
            for c in app.interactive
                if lowercase(c.name) == cn
                    return c
                end
            end
            return nothing
        end
        (ic === nothing || ic.component === nothing) && return false

        src_path = _locate_island_source(app.components_dir, ic.name)
        rel_src = src_path === nothing ? "" : _rel_dev_path(app_root, src_path)

        lock(dev_state.lock) do
            ist = get!(dev_state.islands, cn) do
                IslandBuildState(ic.name, rel_src)
            end
            if !isempty(rel_src)
                ist.source_file = rel_src
            end
            ist.status = :compiling
            ist.error = nothing
        end

        if broadcast
            broadcast_all(Dict(
                "type" => "hmr",
                "event" => "compiling",
                "island" => cn,
                "label" => "Compiling $(ic.name)...",
            ))
        end

        wasm_url = wasm_ver > 0 ?
            "/_therapy/islands/$(cn).wasm?v=$(wasm_ver)" :
            "/_therapy/islands/$(cn).wasm"

        t0 = time()
        telemetry_ref = Ref{Any}(nothing)
        compiled_res = nothing
        compile_err = nothing
        compile_bt = nothing

        lock(compiler_lock) do
            # Check prebaked_dir first on initial (non-versioned) load
            if wasm_ver == 0 && app.prebaked_dir !== nothing
                pb = load_prebaked_island(app.prebaked_dir, ic.name, src_path)
                if pb !== nothing
                    compiled_res = pb
                    telemetry_ref[] = (
                        from_cache = true,
                        cache_tier = "prebaked",
                        cache_key = "",
                        dep_files = src_path === nothing ? String[] : String[abspath(src_path)],
                    )
                end
            end

            if compiled_res === nothing
                try
                    host_ext_clean = isempty(stale_host_ext_files)
                    compiled_res = Base.invokelatest(
                        compile_island,
                        Symbol(ic.name);
                        optimize_wasm = optimize_wasm,
                        opt_level = opt_level,
                        wasm_url = wasm_url,
                        use_preanalysis_cache = host_ext_clean,
                        persist_cache = host_ext_clean,
                        telemetry = telemetry_ref,
                    )
                catch e
                    compile_err = e
                    compile_bt = catch_backtrace()
                end
            end

            if compiled_res !== nothing
                cc = CompiledInteractive(ic, compiled_res, "", compiled_res.js)
                compiled_map[cn] = cc
                if !isempty(compiled_res.wasm_bytes)
                    wasm_map[cn] = compiled_res.wasm_bytes
                end
                _publish_snapshot!()
            end
        end

        dur_ms = (time() - t0) * 1000.0

        if compiled_res !== nothing
            tel = telemetry_ref[]
            from_cache = if tel isa NamedTuple && hasproperty(tel, :from_cache)
                Bool(tel.from_cache)
            elseif tel isa AbstractDict
                Bool(get(tel, "from_cache", false))
            else
                false
            end
            cache_tier = if tel isa NamedTuple && hasproperty(tel, :cache_tier)
                String(tel.cache_tier)
            elseif tel isa AbstractDict
                String(get(tel, "cache_tier", "live"))
            else
                "live"
            end
            cache_key = if tel isa NamedTuple && hasproperty(tel, :cache_key)
                String(tel.cache_key)
            elseif tel isa AbstractDict
                String(get(tel, "cache_key", ""))
            else
                ""
            end
            raw_deps = if tel isa NamedTuple && hasproperty(tel, :dep_files)
                tel.dep_files
            elseif tel isa AbstractDict
                get(tel, "dep_files", String[])
            else
                String[]
            end
            dep_files = String[]
            if src_path !== nothing && isfile(src_path)
                push!(dep_files, abspath(src_path))
            end
            for df in raw_deps
                adf = abspath(String(df))
                adf in dep_files || push!(dep_files, adf)
            end
            register_island_deps!(dev_state, cn, dep_files)

            # Watch parent dirs of any project-local helper dependencies outside components_dir
            for df in dep_files
                if _path_is_within(df, app_root) &&
                   !_path_is_within(df, app.components_dir) &&
                   !_path_is_within(df, app.routes_dir)
                    _watch_dir_loop!(dirname(df), :components)
                end
            end

            lock(dev_state.lock) do
                ist = dev_state.islands[cn]
                ist.status = :ready
                ist.from_cache = from_cache
                ist.cache_tier = cache_tier
                ist.wasm_bytes = length(compiled_res.wasm_bytes)
                ist.duration_ms = dur_ms
                ist.cache_key = cache_key
                ist.error = nothing
                ist.updated_at = time()
                dev_state.build_id += 1
                notify(dev_state.island_cond; all = true)
                notify(dev_state.build_cond; all = true)
            end

            wasm_kb = round(length(compiled_res.wasm_bytes) / 1024; digits = 1)
            tier_tag = from_cache ? "cache:$cache_tier" : "live"
            println(
                "  Island $(ic.name): $(wasm_kb) KB ($(round(dur_ms; digits = 0))ms, $(tier_tag))",
            )

            if broadcast
                broadcast_all(Dict(
                    "type" => "hmr",
                    "event" => "island_update",
                    "island" => cn,
                    "wasm_js" => compiled_res.js,
                    "ssr_changed" => ssr_changed,
                ))
                any_busy = lock(dev_state.lock) do
                    any(ist -> ist.status in (:pending, :compiling), values(dev_state.islands))
                end
                if !any_busy
                    broadcast_all(Dict("type" => "hmr", "event" => "ready"))
                end
            end
            return true
        else
            err = make_dev_error(
                "island_compile",
                ic.name,
                compile_err,
                compile_bt;
                app_root = app_root,
                file = src_path === nothing ? "" : src_path,
            )
            lock(dev_state.lock) do
                ist = dev_state.islands[cn]
                ist.status = :error
                ist.duration_ms = dur_ms
                ist.error = err
                ist.updated_at = time()
                dev_state.build_id += 1
                notify(dev_state.island_cond; all = true)
                notify(dev_state.build_cond; all = true)
            end
            @warn "Failed to compile island $(ic.name)" exception = (compile_err, compile_bt)
            if broadcast
                broadcast_all(Dict(
                    "type" => "hmr",
                    "event" => "error",
                    "error" => dev_error_to_dict(err),
                ))
            end
            return false
        end
    end

    function _enqueue_island!(cn::String; front::Bool = false)
        lock(dev_state.lock) do
            idx = findfirst(==(cn), island_queue)
            if idx !== nothing
                if front && idx > 1
                    deleteat!(island_queue, idx)
                    pushfirst!(island_queue, cn)
                end
            else
                if front
                    pushfirst!(island_queue, cn)
                else
                    push!(island_queue, cn)
                end
            end
            notify(island_queue_cond; all = true)
        end
    end

    # Initial prop-variant discovery + SSR hash snapshot
    initial_hashes = lock(compiler_lock) do
        _discover_and_hash_routes!(app, dev_state, app_root)
    end
    _sync_dev_island_entries!(initial_hashes)
    _publish_snapshot!()

    if eager
        println("\nCompiling interactive components (eager)...")
        for ic in app.interactive
            _compile_one_island!(lowercase(ic.name); broadcast = false)
        end
    else
        # Instant boot: enqueue all islands for priority background compilation
        for ic in app.interactive
            _enqueue_island!(lowercase(ic.name))
        end
    end

    lock(dev_state.lock) do
        dev_state.ready = true
        dev_state.build_id += 1
        notify(dev_state.build_cond; all = true)
    end

    # Start OS-level file watchers (components, routes, static mounts, CSS/config roots)
    total_watched = 0
    total_watched += _watch_tree!(app.components_dir, :components)
    total_watched += _watch_tree!(app.routes_dir, :routes)
    for root in app.static_mount_roots
        total_watched += _watch_tree!(root.folder, :static)
    end

    meta_dirs = Set{String}([app_root])
    if app.tailwind
        tw_dir, _ = _find_tailwind_root(app)
        push!(meta_dirs, abspath(tw_dir))
    end
    if toml_path !== nothing
        push!(meta_dirs, dirname(toml_path))
    end
    if watch_app_file && !isempty(PROGRAM_FILE) && isfile(PROGRAM_FILE)
        push!(meta_dirs, dirname(abspath(PROGRAM_FILE)))
    end
    for d in meta_dirs
        if _watch_dir_loop!(d, :root_meta)
            total_watched += 1
        end
    end
    total_watched += _sync_host_ext_watchers!()
    println("  Watching $(total_watched) directories (OS-level, debounced)")

    # Trailing-edge 350ms quiet-window debounce for static-file mounts (clean Snapshot.jl boundary)
    static_timer_lock = ReentrantLock()
    static_debounce_timer = Ref{Union{Nothing, Timer}}(nothing)
    function _schedule_static_reload!(filepath::String)
        lock(static_timer_lock) do
            old = static_debounce_timer[]
            if old !== nothing
                try
                    close(old)
                catch
                end
            end
            static_debounce_timer[] = Timer(0.35) do _
                running[] || return
                lock(dev_state.lock) do
                    dev_state.static_updated_at = time()
                    dev_state.last_event = Dict{String, Any}(
                        "type" => "static",
                        "file" => _rel_dev_path(app_root, filepath),
                        "timestamp" => dev_state.static_updated_at,
                    )
                    dev_state.build_id += 1
                    notify(dev_state.build_cond; all = true)
                end
                broadcast_all(Dict(
                    "type" => "hmr",
                    "event" => "page_reload",
                    "reason" => "static_files",
                ))
            end
        end
    end

    # Full rebuild helper (also invoked by `POST /_therapy/rebuild`)
    function _full_rebuild!(; broadcast::Bool = true)
        dev_begin_rebuild!(
            dev_state;
            event = Dict{String, Any}("type" => "full_rebuild", "timestamp" => time()),
        )
        try
            lock(compiler_lock) do
                if toml_path !== nothing && isfile(toml_path)
                    try
                        apply_config_file!(app, toml_path)
                        lock(dev_state.lock) do
                            dev_state.config_error = nothing
                        end
                    catch e
                        bt = catch_backtrace()
                        err = make_dev_error("config", "therapy.toml", e, bt; app_root = app_root, file = toml_path)
                        lock(dev_state.lock) do
                            dev_state.config_error = err
                        end
                    end
                end
                load_app!(app)
                lock(dev_state.lock) do
                    empty!(dev_state.reload_errors)
                end
            end
            hashes = lock(compiler_lock) do
                _discover_and_hash_routes!(app, dev_state, app_root)
            end
            _sync_dev_island_entries!(hashes)
            if app.tailwind
                rebuild_css!(; broadcast = broadcast, force_push = true)
            end
            hmr_ver = round(Int, time() * 1000)
            for ic in app.interactive
                _compile_one_island!(
                    lowercase(ic.name);
                    broadcast = broadcast,
                    ssr_changed = true,
                    wasm_ver = hmr_ver,
                )
            end
            _publish_snapshot!()
        finally
            dev_end_rebuild!(dev_state)
        end
    end

    # Background HMR event processor with 60ms coalescing window
    hmr_processor = @async begin
        while running[] && isopen(hmr_channel)
            try
                first_ev = take!(hmr_channel)
                batch = HMREvent[first_ev]
                # Coalesce bursts (e.g. atomic save write+rename or multi-file edit)
                sleep(0.06)
                while isready(hmr_channel)
                    push!(batch, take!(hmr_channel))
                end

                # Deduplicate by (change_type, abspath)
                seen = Set{Tuple{HMRChangeType, String}}()
                deduped = HMREvent[]
                for ev in batch
                    key = (ev.change_type, abspath(ev.file_path))
                    if !(key in seen)
                        push!(seen, key)
                        push!(deduped, ev)
                    end
                end

                # Static file events use their own 350ms trailing-edge quiet window
                non_static = HMREvent[]
                for ev in deduped
                    if ev.change_type == HMR_STATIC
                        _schedule_static_reload!(ev.file_path)
                    else
                        push!(non_static, ev)
                    end
                end
                isempty(non_static) && continue

                ev_summary = Dict{String, Any}(
                    "type" => string(non_static[1].change_type),
                    "files" => [_rel_dev_path(app_root, e.file_path) for e in non_static],
                    "timestamp" => time(),
                )
                dev_begin_rebuild!(dev_state; event = ev_summary)

                need_css_check = false
                need_page_reload = false
                reload_reason = ""
                affected_islands = Set{String}()

                try
                    for ev in non_static
                        fp = abspath(ev.file_path)
                        rel_fp = _rel_dev_path(app_root, fp)

                        if ev.change_type == HMR_APP_CONFIG
                            lock(dev_state.lock) do
                                dev_state.config_changed = true
                                rel_fp in dev_state.config_changed_files ||
                                    push!(dev_state.config_changed_files, rel_fp)
                            end
                            broadcast_all(Dict(
                                "type" => "hmr",
                                "event" => "config_changed",
                                "files" => lock(dev_state.lock) do
                                    copy(dev_state.config_changed_files)
                                end,
                            ))
                            println("  Config changed ($(rel_fp)) — restart recommended for structural changes")

                        elseif ev.change_type == HMR_TOML_CONFIG
                            if isfile(fp)
                                prev_tw = app.tailwind
                                cfg_res = lock(compiler_lock) do
                                    try
                                        apply_config_file!(app, fp)
                                        (ok = true, error = nothing, bt = nothing)
                                    catch e
                                        (ok = false, error = e, bt = catch_backtrace())
                                    end
                                end
                                if cfg_res.ok
                                    lock(dev_state.lock) do
                                        dev_state.config_error = nothing
                                    end
                                    broadcast_all(Dict(
                                        "type" => "hmr",
                                        "event" => "clear_error",
                                        "kind" => "config",
                                        "target" => "therapy.toml",
                                    ))
                                    if app.tailwind != prev_tw && app.tailwind
                                        need_css_check = true
                                    end
                                    need_page_reload = true
                                    reload_reason = "therapy.toml"
                                    println("  Hot-reloaded therapy.toml")
                                else
                                    err = make_dev_error(
                                        "config",
                                        "therapy.toml",
                                        cfg_res.error,
                                        cfg_res.bt;
                                        app_root = app_root,
                                        file = fp,
                                    )
                                    lock(dev_state.lock) do
                                        dev_state.config_error = err
                                    end
                                    broadcast_all(Dict(
                                        "type" => "hmr",
                                        "event" => "error",
                                        "error" => dev_error_to_dict(err),
                                    ))
                                end
                            end

                        elseif ev.change_type == HMR_CSS
                            need_css_check = true

                        elseif ev.change_type == HMR_HOST_EXT
                            if endswith(fp, ".jl")
                                fp_key = _norm_path_key(fp)
                                if !isfile(fp)
                                    lock(compiler_lock) do
                                        delete!(stale_host_ext_files, fp_key)
                                    end
                                    lock(dev_state.lock) do
                                        delete!(dev_state.reload_errors, fp)
                                    end
                                    broadcast_all(Dict(
                                        "type" => "hmr",
                                        "event" => "clear_error",
                                        "kind" => "reload",
                                        "target" => rel_fp,
                                    ))
                                else
                                    ext_res = lock(compiler_lock) do
                                        reload_mod = _resolve_host_extension_reload_module(fp)
                                        res = _reload_host_extension_file(reload_mod, fp)
                                        if res.status == :restart_required || res.status == :error
                                            # Do not recompile islands with stale in-memory definitions,
                                            # which would poison the Tier-1/Tier-2 Wasm cache under the
                                            # new on-disk file hash.
                                            push!(stale_host_ext_files, fp_key)
                                        else
                                            delete!(stale_host_ext_files, fp_key)
                                        end
                                        res
                                    end
                                    if ext_res.status == :restart_required
                                        lock(dev_state.lock) do
                                            dev_state.config_changed = true
                                            rel_fp in dev_state.config_changed_files ||
                                                push!(dev_state.config_changed_files, rel_fp)
                                        end
                                        broadcast_all(Dict(
                                            "type" => "hmr",
                                            "event" => "config_changed",
                                            "files" => lock(dev_state.lock) do
                                                copy(dev_state.config_changed_files)
                                            end,
                                        ))
                                        println("  HostExtension file changed ($(rel_fp)) with struct/const updates; restart dev server to apply")
                                        continue
                                    elseif ext_res.status == :error
                                        err = make_dev_error(
                                            "reload",
                                            rel_fp,
                                            ext_res.error,
                                            ext_res.bt;
                                            app_root = app_root,
                                            file = fp,
                                        )
                                        lock(dev_state.lock) do
                                            dev_state.reload_errors[fp] = err
                                        end
                                        broadcast_all(Dict(
                                            "type" => "hmr",
                                            "event" => "error",
                                            "error" => dev_error_to_dict(err),
                                        ))
                                        println("  HostExtension reload error ($(rel_fp)): $(sprint(showerror, ext_res.error))")
                                        continue
                                    else
                                        lock(dev_state.lock) do
                                            delete!(dev_state.reload_errors, fp)
                                        end
                                        broadcast_all(Dict(
                                            "type" => "hmr",
                                            "event" => "clear_error",
                                            "kind" => "reload",
                                            "target" => rel_fp,
                                        ))
                                    end
                                end
                            end
                            _sync_host_ext_watchers!()
                            ext_islands = lock(compiler_lock) do
                                String[lowercase(ic.name) for ic in app.interactive]
                            end
                            if isempty(ext_islands)
                                lock(compiler_lock) do
                                    _publish_snapshot!()
                                end
                            else
                                union!(affected_islands, ext_islands)
                            end
                            need_page_reload = true
                            reload_reason = "host_extension"
                            println("  HostExtension file changed ($(rel_fp)) -> recompiling islands and reloading")

                        elseif ev.change_type == HMR_ROUTE
                            abs_routes = abspath(app.routes_dir)
                            if !isfile(fp)
                                # Deleted route file — remove from app.routes without restart
                                route_path = file_to_route_path(abs_routes, fp)
                                lock(compiler_lock) do
                                    filter!(r -> r.first != route_path, app.routes)
                                    _publish_snapshot!()
                                end
                                lock(dev_state.lock) do
                                    delete!(dev_state.reload_errors, fp)
                                    delete!(dev_state.ssr_errors, route_path)
                                end
                                broadcast_all(Dict(
                                    "type" => "hmr",
                                    "event" => "clear_error",
                                    "kind" => "reload",
                                    "target" => rel_fp,
                                ))
                                need_page_reload = true
                                reload_reason = "route_deleted"
                                need_css_check = true
                                println("  Route removed: $(route_path)")
                            else
                                res = lock(compiler_lock) do
                                    reload_file_detailed!(app, fp)
                                end
                                if res.ok
                                    lock(dev_state.lock) do
                                        delete!(dev_state.reload_errors, fp)
                                    end
                                    broadcast_all(Dict(
                                        "type" => "hmr",
                                        "event" => "clear_error",
                                        "kind" => "reload",
                                        "target" => rel_fp,
                                    ))
                                    lock(compiler_lock) do
                                        _discover_and_hash_routes!(app, dev_state, app_root)
                                        _publish_snapshot!()
                                    end
                                    need_page_reload = true
                                    reload_reason = "route_updated"
                                    need_css_check = true
                                    println("  Route reloaded: $(rel_fp)")
                                else
                                    err = make_dev_error(
                                        "reload",
                                        rel_fp,
                                        res.error,
                                        res.bt;
                                        app_root = app_root,
                                        file = fp,
                                    )
                                    lock(dev_state.lock) do
                                        dev_state.reload_errors[fp] = err
                                    end
                                    broadcast_all(Dict(
                                        "type" => "hmr",
                                        "event" => "error",
                                        "error" => dev_error_to_dict(err),
                                    ))
                                end
                            end

                        elseif ev.change_type == HMR_COMPONENT
                            if !isfile(fp)
                                lock(dev_state.lock) do
                                    delete!(dev_state.reload_errors, fp)
                                end
                                need_page_reload = true
                                reload_reason = "component_deleted"
                                continue
                            end

                            # Find affected islands BEFORE reload (catches renamed/moved helpers too)
                            pre_affected = islands_for_file(dev_state, fp)
                            res = lock(compiler_lock) do
                                reload_file_detailed!(app, fp)
                            end

                            if !res.ok
                                err = make_dev_error(
                                    "reload",
                                    rel_fp,
                                    res.error,
                                    res.bt;
                                    app_root = app_root,
                                    file = fp,
                                )
                                lock(dev_state.lock) do
                                    dev_state.reload_errors[fp] = err
                                end
                                broadcast_all(Dict(
                                    "type" => "hmr",
                                    "event" => "error",
                                    "error" => dev_error_to_dict(err),
                                ))
                                continue
                            end

                            lock(dev_state.lock) do
                                delete!(dev_state.reload_errors, fp)
                            end
                            broadcast_all(Dict(
                                "type" => "hmr",
                                "event" => "clear_error",
                                "kind" => "reload",
                                "target" => rel_fp,
                            ))

                            # Collect islands mapped by IslandDef.source_file (exact, handles mismatched filenames)
                            file_islands = Set{String}(pre_affected)
                            fp_key = _norm_path_key(fp)
                            for (sym, def) in ISLAND_REGISTRY
                                if !isempty(def.source_file) && _norm_path_key(def.source_file) == fp_key
                                    push!(file_islands, lowercase(String(sym)))
                                end
                            end

                            need_css_check = true

                            if isempty(file_islands)
                                # Non-island component (e.g. Layout.jl, Header.jl) → reload page
                                lock(compiler_lock) do
                                    _publish_snapshot!()
                                end
                                need_page_reload = true
                                reload_reason = "component_updated"
                                println("  Component reloaded: $(rel_fp) → page_reload")
                            else
                                union!(affected_islands, file_islands)
                            end
                        end
                    end

                    # Surgical single-island recompilation for all affected islands
                    if !isempty(affected_islands)
                        new_hashes = lock(compiler_lock) do
                            _discover_and_hash_routes!(app, dev_state, app_root)
                        end
                        _sync_dev_island_entries!(new_hashes)
                        hmr_ver = round(Int, time() * 1000)

                        for cn in sort!(collect(affected_islands))
                            prev_hash = lock(dev_state.lock) do
                                ist = get(dev_state.islands, cn, nothing)
                                ist === nothing ? "" : ist.ssr_hash
                            end
                            new_hash = get(new_hashes, cn, "")
                            ssr_changed = !isempty(prev_hash) && !isempty(new_hash) && (prev_hash != new_hash)
                            if !isempty(new_hash)
                                lock(dev_state.lock) do
                                    if haskey(dev_state.islands, cn)
                                        dev_state.islands[cn].ssr_hash = new_hash
                                    end
                                end
                            end
                            _compile_one_island!(
                                cn;
                                broadcast = true,
                                ssr_changed = ssr_changed,
                                wasm_ver = hmr_ver,
                            )
                        end
                    end

                    # Hash-diffed Tailwind CSS rebuild (on both .css and .jl edits)
                    if need_css_check && app.tailwind
                        rebuild_css!(; broadcast = true)
                    end

                    if need_page_reload
                        broadcast_all(Dict(
                            "type" => "hmr",
                            "event" => "page_reload",
                            "reason" => reload_reason,
                        ))
                    end
                finally
                    dev_end_rebuild!(dev_state)
                end
            catch e
                e isa InvalidStateException && break
                e isa InterruptException && break
                !running[] && break
                @error "HMR processor error" exception = (e, catch_backtrace())
            end
        end
    end

    # WebSocket hooks: replay active errors/banners on connect + ingest browser WASM runtime traps
    ws_connect_cb = function (conn)
        errs = active_dev_errors(dev_state)
        if !isempty(errs)
            send_ws_message(conn, Dict(
                "type" => "hmr",
                "event" => "error",
                "errors" => errs,
            ))
        end
        cfg_changed, cfg_files, compiling_name = lock(dev_state.lock) do
            cname = ""
            for ist in values(dev_state.islands)
                if ist.status in (:pending, :compiling)
                    cname = ist.name
                    break
                end
            end
            (dev_state.config_changed, copy(dev_state.config_changed_files), cname)
        end
        if cfg_changed
            send_ws_message(conn, Dict(
                "type" => "hmr",
                "event" => "config_changed",
                "files" => cfg_files,
            ))
        end
        if !isempty(compiling_name)
            send_ws_message(conn, Dict(
                "type" => "hmr",
                "event" => "compiling",
                "island" => lowercase(compiling_name),
                "label" => "Compiling $(compiling_name)...",
            ))
        end
    end

    ws_runtime_err_cb = function (_conn, island::String, message::String, stack::String)
        record_runtime_error!(dev_state, island, message, stack)
    end

    on_ws_connect(ws_connect_cb)
    on_dev_runtime_error(ws_runtime_err_cb)

    actual_port = _find_available_port(host, port)
    if actual_port != port
        println("\nNote: Port $port in use, using port $actual_port instead")
    end

    println("\nStarting dev server on http://$host:$actual_port")
    println("  Status:  http://$host:$actual_port/_therapy/status")
    println("  Wait:    http://$host:$actual_port/_therapy/wait?since=0")
    println("Press Ctrl+C to stop\n")

    # Route handler: reads immutable `ServerSnapshot` + suppresses prop recording
    function dev_route_handler(req::HTTP.Request)
        uri = HTTP.URI(req.target)
        path = uri.path == "" ? "/" : String(uri.path)

        is_partial = any(
            h -> lowercase(String(h.first)) == "x-therapy-partial" &&
                String(h.second) == "1",
            req.headers,
        )

        snap = current_snapshot(dev_state)

        matched = _match_app_route(snap.routes, path, snap.route_catch_all_params)
        if matched !== nothing
            route_pattern, component_fn, params = matched
            q = isempty(uri.query) ? Dict{Symbol, String}() : parse_query_string(String(uri.query))
            layouts = get(snap.route_layouts, route_pattern, Function[])
            try
                html = with_suppressed_prop_recording() do
                    _with_route_context(path, params, q) do
                        Base.invokelatest(
                            generate_page,
                            app,
                            path,
                            component_fn,
                            snap.compiled_components;
                            partial = is_partial,
                            dev_mode = true,
                            css_version = snap.css_version,
                            tailwind_built = snap.tailwind_built,
                            registered_island_names = snap.island_names,
                            route_params = params,
                            layout_fns = layouts,
                        )
                    end
                end
                lock(dev_state.lock) do
                    delete!(dev_state.ssr_errors, route_pattern)
                end
                return HTTP.Response(
                    200,
                    [
                        "Content-Type" => "text/html; charset=utf-8",
                        "Cache-Control" => "no-store",
                    ],
                    body = html,
                )
            catch e
                bt = catch_backtrace()
                @error "Error rendering page $path" exception = (e, bt)
                err = make_dev_error("ssr", path, e, bt; app_root = app_root)
                lock(dev_state.lock) do
                    dev_state.ssr_errors[route_pattern] = err
                end
                return HTTP.Response(
                    500,
                    [
                        "Content-Type" => "text/html; charset=utf-8",
                        "Cache-Control" => "no-store",
                    ],
                    body = _render_dev_error_page(err),
                )
            end
        end

        if !isempty(snap.api_routes)
            try
                api_resp = _dispatch_api_routes(snap.api_routes, req)
                if api_resp !== nothing
                    HTTP.setheader(api_resp, "Cache-Control" => "no-store")
                    return api_resp
                end
            catch e
                bt = catch_backtrace()
                @error "Error handling API route $path" exception = (e, bt)
                return HTTP.Response(
                    500,
                    [
                        "Content-Type" => "text/plain; charset=utf-8",
                        "Cache-Control" => "no-store",
                    ],
                    body = sprint(showerror, e),
                )
            end
        end

        # Live disk-backed static serving in dev mode (supports edits, deletions,
        # newly created files, ETag/304, and Range/206 with zero restarts).
        static_resp = resolve_static_dev(app, String(path), req)
        if static_resp !== nothing
            return static_resp
        end

        # O(1) fallback for any explicitly registered static mount without a root record
        mount = find_static_mount(app, String(path))
        if mount !== nothing
            try
                resp = _serve_file_response(
                    mount.filepath,
                    req;
                    loadfile = mount.loadfile,
                    headers = mount.headers,
                )
                HTTP.setheader(resp, "Cache-Control" => "no-store")
                return resp
            catch e
                @error "Error serving static file $path" exception = (e, catch_backtrace())
                return HTTP.Response(
                    500,
                    ["Content-Type" => "text/plain; charset=utf-8"],
                    body = "Error serving static file",
                )
            end
        end

        return HTTP.Response(
            404,
            ["Content-Type" => "text/plain; charset=utf-8"],
            body = "Not Found: $path",
        )
    end

    composed_dev = compose_middleware(dev_route_handler, app.middleware)

    function dev_stream_handler(stream::HTTP.Stream)
        request = stream.message
        path = HTTP.URI(request.target).path
        path = path == "" ? "/" : path

        # WebSocket upgrade (bypass middleware)
        if handle_ws_upgrade(stream)
            return
        end

        # ── Agent & dev-server introspection endpoints (dev_mode only) ──
        if path == "/_therapy/health"
            payload = lock(dev_state.lock) do
                JSON.json(Dict{String, Any}(
                    "status" => "ok",
                    "ready" => dev_state.ready,
                    "build_id" => dev_state.build_id,
                ))
            end
            resp = HTTP.Response(
                200,
                [
                    "Content-Type" => "application/json; charset=utf-8",
                    "Cache-Control" => "no-store",
                ];
                body = payload,
            )
            return HTTP.streamhandler(_ -> resp)(stream)
        end

        if path == "/_therapy/status"
            payload = JSON.json(dev_state_to_dict(dev_state))
            resp = HTTP.Response(
                200,
                [
                    "Content-Type" => "application/json; charset=utf-8",
                    "Cache-Control" => "no-store",
                ];
                body = payload,
            )
            return HTTP.streamhandler(_ -> resp)(stream)
        end

        if path == "/_therapy/wait"
            qp = _parse_query_params_simple(request.target)
            since = something(tryparse(Int, get(qp, "since", "0")), 0)
            timeout_s = something(tryparse(Float64, get(qp, "timeout", "30.0")), 30.0)
            wait_islands_val = lowercase(get(qp, "wait_islands", "false")) in ("1", "true", "yes")
            payload = JSON.json(
                wait_for_dev_build(
                    dev_state;
                    since = since,
                    timeout = timeout_s,
                    wait_islands = wait_islands_val,
                ),
            )
            resp = HTTP.Response(
                200,
                [
                    "Content-Type" => "application/json; charset=utf-8",
                    "Cache-Control" => "no-store",
                ];
                body = payload,
            )
            return HTTP.streamhandler(_ -> resp)(stream)
        end

        if path == "/_therapy/rebuild" && uppercase(String(request.method)) == "POST"
            _full_rebuild!(; broadcast = true)
            payload = JSON.json(dev_state_to_dict(dev_state))
            resp = HTTP.Response(
                200,
                [
                    "Content-Type" => "application/json; charset=utf-8",
                    "Cache-Control" => "no-store",
                ];
                body = payload,
            )
            return HTTP.streamhandler(_ -> resp)(stream)
        end

        snap = current_snapshot(dev_state)

        # Serve compiled Tailwind CSS (always `no-store` in dev)
        if path == "/styles.css" && !isempty(snap.css_bytes)
            css = HTTP.Response(
                200,
                [
                    "Content-Type" => "text/css; charset=utf-8",
                    "Cache-Control" => "no-store",
                ];
                body = snap.css_bytes,
            )
            return HTTP.streamhandler(_ -> css)(stream)
        end

        # Serve compiled island .wasm modules (with on-demand priority wait while compiling)
        if startswith(path, "/_therapy/islands/") && endswith(path, ".wasm")
            cn = lowercase(replace(basename(path), ".wasm" => ""))
            wbytes = get(snap.wasm_bytes, cn, nothing)

            if wbytes === nothing && cn in snap.island_names
                # Prioritize this island in the background worker and await completion
                _enqueue_island!(cn; front = true)
                deadline = time() + 60.0
                wake = Timer(60.0) do _
                    lock(dev_state.lock) do
                        notify(dev_state.island_cond; all = true)
                    end
                end
                try
                    lock(dev_state.lock) do
                        while running[] && time() < deadline
                            ist = get(dev_state.islands, cn, nothing)
                            (ist === nothing || ist.status in (:ready, :error)) && break
                            wait(dev_state.island_cond)
                        end
                    end
                finally
                    close(wake)
                end
                snap = current_snapshot(dev_state)
                wbytes = get(snap.wasm_bytes, cn, nothing)
            end

            if wbytes !== nothing
                resp = HTTP.Response(
                    200,
                    [
                        "Content-Type" => "application/wasm",
                        "Cache-Control" => "no-store",
                    ];
                    body = wbytes,
                )
                return HTTP.streamhandler(_ -> resp)(stream)
            end
        end

        HTTP.streamhandler(composed_dev)(stream)
    end

    server = HTTP.listen!(dev_stream_handler, host, actual_port)

    # Background island compiler worker — started AFTER HTTP.listen! so initial
    # `/_therapy/health` and SSR page requests respond immediately even on 1-thread Julia.
    island_worker_fn = function ()
        sleep(0.05)
        while running[]
            next_cn = lock(dev_state.lock) do
                while running[] && isempty(island_queue)
                    wait(island_queue_cond)
                end
                (!running[] || isempty(island_queue)) ? nothing : popfirst!(island_queue)
            end
            next_cn === nothing && break
            yield()
            try
                _compile_one_island!(next_cn; broadcast = true, ssr_changed = false)
            catch e
                e isa InterruptException && break
                @error "Background island worker error for $next_cn" exception = (e, catch_backtrace())
            end
            yield()
        end
    end
    island_worker = Threads.nthreads() > 1 ?
        Threads.@spawn(island_worker_fn()) :
        @async(island_worker_fn())

    closed = Threads.Atomic{Bool}(false)
    close_dev = function ()
        Threads.atomic_xchg!(closed, true) && return nothing
        running[] = false

        # Cancel any pending static debounce timer
        lock(static_timer_lock) do
            t = static_debounce_timer[]
            if t !== nothing
                try
                    close(t)
                catch
                end
                static_debounce_timer[] = nothing
            end
        end

        # Unregister WebSocket callbacks so repeated dev() runs never leak handlers
        off_ws_connect(ws_connect_cb)
        off_dev_runtime_error(ws_runtime_err_cb)

        # Wake all waiting conditions & close HMR channel
        try
            close(hmr_channel)
        catch
        end
        lock(dev_state.lock) do
            notify(island_queue_cond; all = true)
            notify(dev_state.island_cond; all = true)
            notify(dev_state.build_cond; all = true)
        end
        try
            close(server)
        catch
        end

        # Briefly wait for background tasks to exit cleanly (Aqua-safe shutdown)
        tasks_to_join = lock(watcher_lock) do
            vcat(copy(watcher_tasks), Task[hmr_processor, island_worker])
        end
        deadline = time() + 1.5
        for t in tasks_to_join
            istaskdone(t) && continue
            while !istaskdone(t) && time() < deadline
                sleep(0.02)
            end
        end
        return nothing
    end

    handle = DevServerHandle(server, actual_port, host, dev_state, close_dev)
    async && return handle

    try
        wait(server)
    catch e
        if e isa InterruptException
            println("\nShutting down server...")
            close(handle)
        else
            close(handle)
            rethrow(e)
        end
    end
    return handle
end

"""
    dev(app::App; port=8080, host="127.0.0.1", optimize_wasm=false, opt_level=:Os, eager=false, async=false, watch_app_file=true)

Start the development server with surgical HMR, instant startup, content-addressed
WasmGC island caching, hash-diffed Tailwind CSS hot reload, live disk-backed static
serving, and `/_therapy/status` + `/_therapy/wait` agent endpoints.

Pass `async = true` to return a `DevServerHandle` immediately without blocking.
"""
function dev(
    app::App;
    port::Int = 8080,
    host::String = "127.0.0.1",
    optimize_wasm::Bool = false,
    opt_level::Symbol = :Os,
    eager::Bool = false,
    async::Bool = false,
    watch_app_file::Bool = true,
    dotenv::Bool = true,
)
    if dotenv && isfile(".env")
        load_dotenv!(".env"; override = false)
    end
    return _serve(
        app;
        port = port,
        host = host,
        optimize_wasm = optimize_wasm,
        opt_level = opt_level,
        dev_mode = true,
        eager = eager,
        async = async,
        watch_app_file = watch_app_file,
    )
end

"""
    serve(app::App; port=8080, host="127.0.0.1", optimize_wasm=true, opt_level=:Os, async=false)

Start the full-stack production server (SSR + API routes + WebSockets + compiled
WasmGC islands) with fail-closed island compilation, zero file watchers, no dev
endpoints, and HMR client code stripped out.
"""
function serve(
    app::App;
    port::Int = 8080,
    host::String = "127.0.0.1",
    optimize_wasm::Bool = true,
    opt_level::Symbol = :Os,
    async::Bool = false,
)
    return _serve(
        app;
        port = port,
        host = host,
        optimize_wasm = optimize_wasm,
        opt_level = opt_level,
        dev_mode = false,
        eager = true,
        async = async,
        watch_app_file = false,
    )
end


# =============================================================================
# Static Site Build
# =============================================================================

"""
    build(app::App; optimize_wasm::Bool = true, opt_level::Symbol = :Os)

Build a standalone interactive web app (HTML, CSS, and compiled WasmGC `@island`
modules) from a Therapy.jl application. Optimizes WasmGC bundles with Binaryen
`wasm-opt` by default (`opt_level = :Os`, or `:O3` / `:O2` / `:Oz`); pass
`optimize_wasm = false` (or `--no-optim` on the CLI) to skip optimization for
faster local builds.
"""
function build(
    app::App;
    optimize_wasm::Bool = true,
    opt_level::Symbol = :Os,
    fail_on_secret::Bool = true,
)
    println("\n━━━ Therapy.jl Standalone Build ━━━")
    println("Output: $(app.output_dir)")

    # Load app
    load_app!(app)

    # Clean and create output directory
    rm(app.output_dir, recursive = true, force = true)
    mkpath(app.output_dir)

    # Build Tailwind CSS (if enabled)
    if app.tailwind
        println("\nBuilding Tailwind CSS...")
        # Find input.css - check current directory first (after app changes to its dir),
        # then check routes/components parent directories
        candidate_dirs = [
            ".",                         # Current directory (e.g., docs/)
            dirname(app.routes_dir),     # Parent of routes (e.g., src/)
            dirname(app.components_dir), # Parent of components
        ]
        docs_dir = "." # Default
        for dir in candidate_dirs
            if isfile(joinpath(dir, "input.css"))
                docs_dir = dir
                break
            end
        end

        # Source paths relative to where input.css is located
        # These are used by @source directive in input.css (Tailwind v4)
        routes_rel = isempty(docs_dir) || docs_dir == "." ?
            app.routes_dir :
            relpath(app.routes_dir, docs_dir)
        components_rel = isempty(docs_dir) || docs_dir == "." ?
            app.components_dir :
            relpath(app.components_dir, docs_dir)
        source_paths = [
            joinpath(".", routes_rel, "**", "*.jl"),
            joinpath(".", components_rel, "**", "*.jl"),
        ]
        input_path = ensure_tailwind_input(docs_dir; source_paths = source_paths)
        output_path = joinpath(app.output_dir, "styles.css")

        # Try to build with CLI
        if build_tailwind_css(
                input_css = input_path,
                output_file = output_path,
                minify = true,
                cwd = docs_dir,
            )
            app._tailwind_css_built = true
            if app.hash_assets && isfile(output_path)
                css_h8 = bytes2hex(sha256(read(output_path)))[1:8]
                hashed_css_name = "styles.$(css_h8).css"
                hashed_css_path = joinpath(app.output_dir, hashed_css_name)
                mv(output_path, hashed_css_path; force = true)
                app._css_asset_path = "/$(hashed_css_name)"
                file_size = filesize(hashed_css_path)
                println("  Built: $(hashed_css_name) ($(round(file_size / 1024, digits = 1)) KB)")
            else
                app._css_asset_path = "/styles.css"
                file_size = filesize(output_path)
                println("  Built: styles.css ($(round(file_size / 1024, digits = 1)) KB)")
            end
        else
            app._tailwind_css_built = false
            println("  Using CDN fallback (install Tailwind CLI for optimized builds)")
        end
    end

    # Compile declarations once; each rendered instance hydrates from its own props.
    println("\nCompiling interactive components...")
    compiled_components = compile_interactive_components(
        app;
        for_build = true,
        optimize_wasm = optimize_wasm,
        opt_level = opt_level,
    )

    # Build pages
    println("\nBuilding pages...")
    route_layouts = _compute_route_layouts_map(app)
    empty_params = Dict{Symbol, String}()
    empty_query = Dict{Symbol, String}()
    for (route_path, component_fn) in app.routes
        # Skip dynamic routes for static build
        if contains(route_path, ":") || contains(route_path, "*")
            println("  Skipping dynamic route: $route_path")
            continue
        end

        println("  Building: $route_path")

        layouts = get(route_layouts, route_path, Function[])
        html = _with_route_context(route_path, empty_params, empty_query) do
            generate_page(
                app,
                route_path,
                component_fn,
                compiled_components;
                for_build = true,
                route_params = empty_params,
                layout_fns = layouts,
                css_asset_path = app._css_asset_path,
            )
        end

        # Determine output path
        if route_path == "/"
            output_path = joinpath(app.output_dir, "index.html")
        else
            route_dir = joinpath(app.output_dir, strip(route_path, '/'))
            mkpath(route_dir)
            output_path = joinpath(route_dir, "index.html")
        end

        write(output_path, html)
    end

    # Create 404 page
    tailwind_404 = if app.tailwind && app._tailwind_css_built
        css_path = isempty(app.base_path) ? app._css_asset_path : "$(app.base_path)$(app._css_asset_path)"
        "<link rel=\"stylesheet\" href=\"$css_path\">"
    elseif app.tailwind
        """<script src="https://cdn.tailwindcss.com"></script>
    <script>
        tailwind.config = {
            darkMode: 'class',
            theme: {
                extend: {
                    fontFamily: {
                        sans: ['Optima', 'Palatino Linotype', 'Book Antiqua', 'EB Garamond', 'serif'],
                        serif: ['EB Garamond', 'Palatino Linotype', 'Book Antiqua', 'Georgia', 'serif'],
                    }
                }
            }
        }
    </script>"""
    else
        ""
    end
    fav_404 = _favicon_tag(app, true)
    fav_404_line = isempty(fav_404) ? "" : "\n    $(fav_404)"
    extra_404_line = isempty(app.head_extra) ? "" : "\n    $(app.head_extra)"
    fonts_404_line = app.google_fonts ?
        "\n    <link href=\"https://fonts.googleapis.com/css2?family=EB+Garamond:ital,wght@0,400;0,500;0,600;0,700;1,400&display=swap\" rel=\"stylesheet\">" :
        ""
    write(
        joinpath(app.output_dir, "404.html"),
        """
<!DOCTYPE html>
<html data-base-path="$(app.base_path)">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>Page Not Found - $(escape_html(app.title))</title>$(fav_404_line)
    $(tailwind_404)$(fonts_404_line)
    <script>
        (function() {
            try {
                var bp = '$(app.base_path)';
                var sk = bp ? 'therapy-theme:' + bp : 'therapy-theme';
                var tk = bp ? 'suite-active-theme:' + bp : 'suite-active-theme';
                var s = localStorage.getItem(sk);
                if (s === 'dark' || (!s && window.matchMedia('(prefers-color-scheme: dark)').matches)) {
                    document.documentElement.classList.add('dark');
                }
                var t = localStorage.getItem(tk);
                if (t && t !== 'default') {
                    document.documentElement.setAttribute('data-theme', t);
                }
            } catch (e) {}
        })();
    </script>$(extra_404_line)
</head>
<body class="antialiased bg-warm-50 dark:bg-warm-950">
    <div class="min-h-screen flex items-center justify-center">
        <div class="text-center">
            <h1 class="text-6xl font-serif font-semibold text-warm-300 dark:text-warm-700">404</h1>
            <p class="text-xl text-warm-600 dark:text-warm-400 mt-4">Page not found</p>
            <a href="$(isempty(app.base_path) ? "/" : app.base_path * "/")" class="inline-block mt-6 px-6 py-3 bg-accent-700 dark:bg-accent-600 text-white rounded hover:bg-accent-800 dark:hover:bg-accent-500 transition">
                Go Home
            </a>
        </div>
    </div>
</body>
</html>
""",
    )

    # Materialise any staticfiles / dynamicfiles mounts under output_dir
    # so the SSG output mirrors what the dev server serves.
    copy_static_mounts!(app, app.output_dir)

    # Create .nojekyll for GitHub Pages
    write(joinpath(app.output_dir, ".nojekyll"), "")

    # Fail-closed secret scan over built static text assets
    secret_hits = scan_build_for_secrets(app.output_dir)
    if !isempty(secret_hits)
        summary = join(["$(h.file) ($(h.pattern))" for h in secret_hits], ", ")
        if fail_on_secret
            throw(SecretLeakError(
                "Build refused: potential secret token detected in static output: $(summary). " *
                "Remove server-only credentials from static pages and islands."
            ))
        else
            @warn "Potential secret token detected in static build output" findings = summary
        end
    end

    println("\n━━━ Build Complete! ━━━")
    println("Files:")
    for (root, dirs, files) in walkdir(app.output_dir)
        for file in files
            rel_path = relpath(joinpath(root, file), app.output_dir)
            println("  $rel_path")
        end
    end
end

# =============================================================================
# Head Helpers
# =============================================================================

function _favicon_tag(app::App, for_build::Bool)::String
    fav = app.favicon
    (fav === nothing || isempty(fav)) && return ""
    href = if for_build &&
            !isempty(app.base_path) &&
            startswith(fav, "/") &&
            !startswith(fav, "//") &&
            !startswith(fav, app.base_path * "/")
        app.base_path * fav
    else
        fav
    end
    lower = lowercase(href)
    type_attr = if endswith(lower, ".svg") || startswith(lower, "data:image/svg+xml")
        " type=\"image/svg+xml\""
    elseif endswith(lower, ".png") || startswith(lower, "data:image/png")
        " type=\"image/png\""
    elseif endswith(lower, ".ico")
        " type=\"image/x-icon\""
    else
        ""
    end
    return "<link rel=\"icon\"$(type_attr) href=\"$(escape_html(href))\">"
end

# =============================================================================
# Pure-Julia Static Build Preview Server
# =============================================================================

function _preview_mime_type(filepath::AbstractString)::String
    ext = lowercase(splitext(filepath)[2])
    ext == ".html" && return "text/html; charset=utf-8"
    ext == ".htm" && return "text/html; charset=utf-8"
    ext == ".css" && return "text/css; charset=utf-8"
    ext == ".js" && return "application/javascript; charset=utf-8"
    ext == ".mjs" && return "application/javascript; charset=utf-8"
    ext == ".wasm" && return "application/wasm"
    ext == ".json" && return "application/json; charset=utf-8"
    ext == ".map" && return "application/json; charset=utf-8"
    ext == ".svg" && return "image/svg+xml"
    ext == ".png" && return "image/png"
    ext == ".jpg" && return "image/jpeg"
    ext == ".jpeg" && return "image/jpeg"
    ext == ".webp" && return "image/webp"
    ext == ".gif" && return "image/gif"
    ext == ".ico" && return "image/x-icon"
    ext == ".woff2" && return "font/woff2"
    ext == ".woff" && return "font/woff"
    ext == ".ttf" && return "font/ttf"
    ext == ".txt" && return "text/plain; charset=utf-8"
    ext == ".md" && return "text/plain; charset=utf-8"
    ext == ".xml" && return "application/xml; charset=utf-8"
    return "application/octet-stream"
end

function _resolve_preview_file(
    root_dir::AbstractString,
    base_path::AbstractString,
    req_path::AbstractString,
)
    # Redirect bare root to base_path/ when app uses a base_path
    if !isempty(base_path)
        if req_path == "/" || req_path == base_path
            return (:redirect, base_path * "/")
        elseif startswith(req_path, base_path * "/")
            rel = req_path[(length(base_path) + 2):end]
        else
            return (:not_found, nothing)
        end
    else
        rel = lstrip(req_path, '/')
    end

    # Guard against path traversal
    parts = split(rel, '/'; keepempty = false)
    if any(p -> p == ".." || p == ".", parts)
        return (:forbidden, nothing)
    end

    candidate = isempty(parts) ?
        joinpath(root_dir, "index.html") :
        joinpath(root_dir, parts...)
    resolved = normpath(abspath(candidate))
    resolved_key = _norm_path_key(resolved)
    norm_root = _norm_path_key(root_dir)
    sep = Base.Filesystem.path_separator
    root_prefix = endswith(norm_root, sep) ? norm_root : norm_root * sep
    if !(resolved_key == norm_root || startswith(resolved_key, root_prefix))
        return (:forbidden, nothing)
    end
    if ispath(resolved)
        real_root = _norm_path_key(realpath(root_dir))
        real_prefix = endswith(real_root, sep) ? real_root : real_root * sep
        real_target = _norm_path_key(realpath(resolved))
        if !(real_target == real_root || startswith(real_target, real_prefix))
            return (:forbidden, nothing)
        end
    end

    if isdir(resolved)
        idx = joinpath(resolved, "index.html")
        isfile(idx) && return (:file, idx)
        return (:not_found, nothing)
    elseif isfile(resolved)
        return (:file, resolved)
    else
        idx = joinpath(resolved, "index.html")
        isfile(idx) && return (:file, idx)
        return (:not_found, nothing)
    end
end

"""
    preview(app::App; port::Int = 4174, host::String = "127.0.0.1", async::Bool = false)

Serve a built static site from `app.output_dir` using pure Julia (`HTTP.jl`).
Respects `app.base_path`, resolves directory `index.html` routes, and serves
`.wasm` assets with `Content-Type: application/wasm`.

When `async = true`, returns `(server, port)` without blocking.
"""
function preview(
    app::App;
    port::Int = 4174,
    host::String = "127.0.0.1",
    async::Bool = false,
)
    root_dir = abspath(app.output_dir)
    if !isdir(root_dir)
        error(
            "Build output directory `$(app.output_dir)` does not exist. Run `julia app.jl build` first.",
        )
    end

    base_path = app.base_path
    not_found_path = joinpath(root_dir, "404.html")

    function preview_handler(req::HTTP.Request)
        path = String(HTTP.URI(req.target).path)
        path = isempty(path) ? "/" : path
        status, target = _resolve_preview_file(root_dir, base_path, path)
        if status === :redirect
            return HTTP.Response(302, ["Location" => target::String])
        elseif status === :forbidden
            return HTTP.Response(
                403,
                ["Content-Type" => "text/plain; charset=utf-8"],
                body = "Forbidden",
            )
        elseif status === :file
            fp = target::String
            mime = _preview_mime_type(fp)
            return HTTP.Response(
                200,
                ["Content-Type" => mime, "Cache-Control" => "no-cache"],
                body = read(fp),
            )
        else
            if isfile(not_found_path)
                return HTTP.Response(
                    404,
                    ["Content-Type" => "text/html; charset=utf-8"],
                    body = read(not_found_path),
                )
            end
            return HTTP.Response(
                404,
                ["Content-Type" => "text/plain; charset=utf-8"],
                body = "Not Found: $path",
            )
        end
    end

    server = HTTP.listen!(HTTP.streamhandler(preview_handler), host, port)
    url = "http://$(host):$(port)" * (isempty(base_path) ? "/" : "$(base_path)/")
    println("\n━━━ Therapy.jl Preview Server ━━━")
    println("Serving $(root_dir)")
    println("Open $(url)")
    if async
        return (server, port)
    end
    println("Press Ctrl+C to stop\n")
    try
        wait(server)
    catch e
        if e isa InterruptException
            println("\nShutting down preview server...")
            close(server)
        else
            rethrow(e)
        end
    end
    return nothing
end

# =============================================================================
# CLI Entry Point
# =============================================================================

# Resolve whether a CLI build/run invocation should run wasm-opt.
# `build` optimizes by default; `--no-optim` opts out; `--optim` is accepted as a no-op.
_cli_build_optimize(args::AbstractVector{<:AbstractString}) = !("--no-optim" in args)

function _cli_parse_port(args::AbstractVector{<:AbstractString}, default::Int)::Int
    for i in eachindex(args)
        arg = args[i]
        if (arg == "--port" || arg == "-p") && i < length(args)
            parsed = tryparse(Int, args[i + 1])
            parsed !== nothing && return parsed
        elseif startswith(arg, "--port=")
            parsed = tryparse(Int, arg[8:end])
            parsed !== nothing && return parsed
        end
    end
    return default
end

function _cli_parse_host(args::AbstractVector{<:AbstractString}, default::String)::String
    for i in eachindex(args)
        arg = args[i]
        if arg == "--host" && i < length(args)
            return String(args[i + 1])
        elseif startswith(arg, "--host=")
            return String(arg[8:end])
        end
    end
    return default
end

"""
    run(app::App; args = ARGS)

Run the app based on command line arguments:
- `julia app.jl dev [--port <N>] [--host <H>]` - Start development server with surgical HMR
- `julia app.jl run [--port <N>] [--host <H>]` - Start full-stack Julia server (SSR + API routes + WebSockets)
- `julia app.jl build [--no-optim]` - Build standalone interactive web app (runs `wasm-opt` by default)
- `julia app.jl preview [--port <N>] [--host <H>]` - Serve the built static site from `app.output_dir`
"""
function run(app::App; args::AbstractVector{<:AbstractString} = ARGS)
    if isempty(args) || args[1] == "build"
        build(app; optimize_wasm = _cli_build_optimize(args))
    elseif args[1] == "dev"
        dev(
            app;
            port = _cli_parse_port(args, 8080),
            host = _cli_parse_host(args, "127.0.0.1"),
            optimize_wasm = "--optim" in args,
        )
    elseif args[1] == "run"
        serve(
            app;
            port = _cli_parse_port(args, 8080),
            host = _cli_parse_host(args, "127.0.0.1"),
            optimize_wasm = _cli_build_optimize(args),
        )
    elseif args[1] == "preview"
        preview(
            app;
            port = _cli_parse_port(args, 4174),
            host = _cli_parse_host(args, "127.0.0.1"),
        )
    else
        println(
            "Usage: julia app.jl [dev|run|build|preview] [--port <N>] [--host <H>] [--no-optim]",
        )
        println("  dev        - Start development server with surgical HMR")
        println(
            "  run        - Start full-stack Julia server (SSR + API routes + WebSockets)",
        )
        println("  build      - Build standalone interactive web app to $(app.output_dir)/")
        println("  preview    - Serve the built static site from $(app.output_dir)/")
        println("  --port <N> - Bind port (default: 8080 for dev/run, 4174 for preview)")
        println("  --host <H> - Bind host (default: 127.0.0.1)")
        println("  --no-optim - Skip Binaryen wasm-opt for faster local builds")
    end
end

"""
    run_app(app::App; args = ARGS)

Exported entrypoint equivalent to `Therapy.run(app; args = args)`.
Avoids shadowing `Base.run(::Cmd)`.
"""
run_app(app::App; args::AbstractVector{<:AbstractString} = ARGS) = run(app; args = args)
