# SnapshotNotebook.jl - Native embedding helpers for Snapshot.jl Pluto notebooks.
#
# Snapshot.jl compiles reactive Pluto.jl notebooks into static HTML fragments
# plus compact WasmGC islands. `SnapshotNotebook` embeds those fragments inline
# inside any Therapy.jl route or dashboard component with zero iframes, shared
# CSS theme tokens, and full ClientRouter View Transition compatibility.

import JSON

const _SNAPSHOT_CACHE_LOCK = ReentrantLock()
const _SNAPSHOT_HTML_CACHE = Dict{Tuple{String, Float64, String, String}, String}()

"""
    SnapshotNotebook(fragment_path::AbstractString;
                     assets_base::AbstractString = "/notebooks-static",
                     class::AbstractString = "",
                     placeholder::AbstractString = "__PI_ASSETS_BASE__") -> VNode

Embed an exported `Snapshot.jl` notebook fragment (`.fragment.html`) directly
into a Therapy.jl view tree without an `<iframe>`.

Export the notebook once using `Snapshot.export_notebook`:

```julia
using Snapshot
Snapshot.export_notebook(
    "analysis.jl";
    output_dir = "notebooks-static",
    theme_picker = false,
    fragment = true,
    fragment_dependencies = :host,
    assets_base = "__PI_ASSETS_BASE__",
)
```

Mount the directory on your `App` with `staticfiles(app, "notebooks-static", "notebooks-static")`
and render the notebook anywhere inside a route:

```julia
SnapshotNotebook(
    joinpath(@__DIR__, "..", "..", "notebooks-static", "analysis.fragment.html");
    assets_base = "/notebooks-static",
)
```
"""
function SnapshotNotebook(
    fragment_path::AbstractString;
    assets_base::AbstractString = "/notebooks-static",
    class::AbstractString = "",
    placeholder::AbstractString = "__PI_ASSETS_BASE__",
)
    slug = replace(basename(String(fragment_path)), ".fragment.html" => "", ".html" => "")
    wrapper_class = isempty(strip(class)) ?
        "therapy-snapshot-notebook w-full" :
        "therapy-snapshot-notebook w-full $(strip(class))"

    if !isfile(fragment_path)
        return Div(
            :class => wrapper_class,
            Symbol("data-snapshot-notebook") => slug,
            Symbol("data-snapshot-missing") => "true",
            P(
                :class => "text-sm opacity-75 p-4 border rounded-lg",
                "Snapshot notebook fragment not found: ",
                Code(String(fragment_path)),
            ),
        )
    end

    abs_path = abspath(String(fragment_path))
    file_mtime = Float64(mtime(abs_path))
    clean_base = String(rstrip(String(assets_base), '/'))
    ph_str = String(placeholder)
    cache_key = (abs_path, file_mtime, clean_base, ph_str)
    rewritten = lock(_SNAPSHOT_CACHE_LOCK) do
        cached = get(_SNAPSHOT_HTML_CACHE, cache_key, nothing)
        cached !== nothing && return cached
        # Evict stale entries for the same file before storing new mtime version
        for k in collect(keys(_SNAPSHOT_HTML_CACHE))
            if k[1] == abs_path && k != cache_key
                delete!(_SNAPSHOT_HTML_CACHE, k)
            end
        end
        raw_html = read(abs_path, String)
        res = replace(raw_html, ph_str => clean_base)
        _SNAPSHOT_HTML_CACHE[cache_key] = res
        return res
    end

    return Div(
        :class => wrapper_class,
        Symbol("data-snapshot-notebook") => slug,
        RawHtml(rewritten),
    )
end

"""
    load_snapshot_notebooks(dir::AbstractString; index_file::AbstractString = "index.json") -> Vector{Dict{String, Any}}

Load a `Snapshot.jl` notebook catalog (`index.json`) from `dir`. Returns an
empty vector if the index file is absent.
"""
function load_snapshot_notebooks(
    dir::AbstractString;
    index_file::AbstractString = "index.json",
)::Vector{Dict{String, Any}}
    path = joinpath(dir, index_file)
    isfile(path) || return Dict{String, Any}[]
    parsed = JSON.parsefile(path)
    parsed isa AbstractVector || return Dict{String, Any}[]
    return Dict{String, Any}[Dict{String, Any}(String(k) => v for (k, v) in pairs(entry)) for entry in parsed]
end
