#!/usr/bin/env julia
# Therapy.jl Documentation Site
#
# Usage (from Therapy.jl root directory, Julia 1.12 or 1.13):
#   julia --project=docs docs/app.jl dev    # Development server with HMR
#   julia --project=docs docs/app.jl build  # Build static site to docs/dist
#
# Dogfoods Therapy.jl's App framework with:
# - File-based routing from src/routes/
# - Automatic component loading from src/components/
# - Interactive @island components compiled to WasmGC via WasmTarget.jl v0.6

if !haskey(ENV, "JULIA_PROJECT")
    using Pkg
    Pkg.activate(@__DIR__)
end

using Therapy
using WasmMakie

# Register WasmMakie as the canvas provider so @island plots compile against its
# Canvas2D import surface and pages embed its replayer glue.
Therapy.register_canvas_provider!(
    name = "WasmMakie",
    import_specs = WasmMakie.import_specs,
    js_glue = WasmMakie.js_glue,
)

cd(@__DIR__)

const IS_BUILD = !isempty(ARGS) && ARGS[1] == "build"
ENV["THERAPY_BASE"] = get(ENV, "THERAPY_BASE", IS_BUILD ? "/Therapy.jl" : "")

# =============================================================================
# App Configuration
# =============================================================================

app = App(
    routes_dir = "src/routes",
    components_dir = "src/components",
    title = "Therapy.jl",
    output_dir = "dist",
    base_path = ENV["THERAPY_BASE"],
    layout = :Layout,
)

# =============================================================================
# Run - dev or build based on args
# =============================================================================

Therapy.run(app)

# =============================================================================
# Post-build: version the generated stylesheet URL so browsers never pair a
# cached stylesheet with newly deployed HTML. No-op in dev mode.
# =============================================================================

if IS_BUILD && isdir(app.output_dir)
    asset_version = get(ENV, "GITHUB_RUN_ID", get(ENV, "GITHUB_SHA", "local"))
    base = rstrip(ENV["THERAPY_BASE"], '/')
    stylesheet_href = isempty(base) ? "/styles.css" : "$(base)/styles.css"
    versioned_href = "$(stylesheet_href)?v=$(asset_version)"
    for (root, _, files) in walkdir(app.output_dir)
        for f in files
            endswith(f, ".html") || continue
            path = joinpath(root, f)
            content = read(path, String)
            if occursin("href=\"$(stylesheet_href)\"", content)
                content = replace(
                    content,
                    "href=\"$(stylesheet_href)\"" => "href=\"$(versioned_href)\"";
                    count = 1,
                )
                write(path, content)
            end
        end
    end
end
