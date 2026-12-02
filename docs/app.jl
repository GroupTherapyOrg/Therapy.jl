#!/usr/bin/env julia
# Therapy.jl Documentation Site
#
# Usage (from Therapy.jl root directory, Julia 1.12 or 1.13):
#   julia --project=docs docs/app.jl dev                 # Development server with surgical HMR
#   julia --project=docs docs/app.jl run                 # Full-stack Julia server (SSR + API + WebSockets)
#   julia --project=docs docs/app.jl build               # Build standalone interactive web app to docs/dist
#   julia --project=docs docs/app.jl preview --port 4175 # Serve built docs/dist locally over HTTP
#
# Dogfoods Therapy.jl's App framework with:
# - File-based routing from src/routes/
# - Automatic component loading from src/components/
# - Interactive @island components compiled to WasmGC via WasmTarget.jl
# - External streaming .wasm assets & first-class App <head> metadata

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
const IS_BUILT_MODE = !isempty(ARGS) && ARGS[1] in ("build", "preview")
ENV["THERAPY_BASE"] = get(ENV, "THERAPY_BASE", IS_BUILT_MODE ? "/Therapy.jl" : "")

const DOCS_FAVICON = "data:image/svg+xml,%3Csvg%20xmlns%3D%27http%3A%2F%2Fwww.w3.org%2F2000%2Fsvg%27%20viewBox%3D%270%200%20100%20100%27%3E%3Ccircle%20cx%3D%2771%27%20cy%3D%2727%27%20r%3D%2711.5%27%20fill%3D%27%23FBF8F1%27%20stroke%3D%27%23211C16%27%20stroke-width%3D%275%27%2F%3E%3Cpath%20d%3D%27M21%2067%20A26%2026%200%200%201%2073%2067%20Z%27%20fill%3D%27%234aa34e%27%20stroke%3D%27%23211C16%27%20stroke-width%3D%275%27%20stroke-linejoin%3D%27round%27%2F%3E%3Crect%20x%3D%2713%27%20y%3D%2763%27%20width%3D%2774%27%20height%3D%2718%27%20rx%3D%279%27%20fill%3D%27%23FBF8F1%27%20stroke%3D%27%23211C16%27%20stroke-width%3D%275%27%2F%3E%3C%2Fsvg%3E"

const DOCS_HEAD_EXTRA = """<link href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&display=swap" rel="stylesheet">
    <script>document.addEventListener('DOMContentLoaded',function(){if(window.Prism&&Prism.languages&&Prism.languages.bash){Prism.languages.insertBefore('bash','function',{'cli-cmd':{pattern:/(^|[\\s;|&])julia(?=[\\s;|&]|\$)/,lookbehind:true,alias:'function'},'cli-subcmd':{pattern:/(\\bapp\\.jl\\s+)(?:dev|run|build|preview)\\b/,lookbehind:true,alias:'keyword'}});Prism.highlightAll();}});</script>"""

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
    favicon = DOCS_FAVICON,
    head_extra = DOCS_HEAD_EXTRA,
    prism_languages = ["julia", "bash"],
)

# =============================================================================
# Run - dev, run, build, or preview based on args
# =============================================================================

Therapy.run(app)

# =============================================================================
# Post-build: version the generated stylesheet URL so browsers never pair a
# cached stylesheet with newly deployed HTML. No-op in dev/preview modes.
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
