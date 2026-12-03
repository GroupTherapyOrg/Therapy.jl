# SnapshotNotebook.jl - Native embedding helpers for Snapshot.jl Pluto notebooks.
#
# Snapshot.jl compiles reactive Pluto.jl notebooks into static HTML fragments
# plus compact WasmGC islands. `SnapshotNotebook` embeds those fragments inline
# inside any Therapy.jl route or dashboard component with zero iframes, shared
# CSS theme tokens, and full ClientRouter View Transition compatibility.

import JSON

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

    raw_html = read(fragment_path, String)
    clean_base = rstrip(String(assets_base), '/')
    rewritten = replace(raw_html, placeholder => clean_base)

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
