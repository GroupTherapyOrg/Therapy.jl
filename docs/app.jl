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
# - Declarative hot-reloadable metadata from therapy.toml
# - Interactive @island components compiled to WasmGC via WasmTarget.jl
# - External streaming .wasm assets & live Tailwind CSS HMR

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

# Resolve relative THERAPY_CACHE_DIR against the caller's cwd (e.g. repo root in CI)
# before switching into docs/, so actions/cache finds .therapy-cache at repo root.
if haskey(ENV, "THERAPY_CACHE_DIR") && !isempty(strip(ENV["THERAPY_CACHE_DIR"]))
    ENV["THERAPY_CACHE_DIR"] = abspath(ENV["THERAPY_CACHE_DIR"])
end

cd(@__DIR__)

const IS_BUILD = !isempty(ARGS) && ARGS[1] == "build"
const IS_BUILT_MODE = !isempty(ARGS) && ARGS[1] in ("build", "preview")
ENV["THERAPY_BASE"] = get(ENV, "THERAPY_BASE", IS_BUILT_MODE ? "/Therapy.jl" : "")

const DOCS_HEAD_EXTRA = raw"""<link href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&display=swap" rel="stylesheet">
    <link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.css" crossorigin="anonymous">
    <script defer src="https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.js" crossorigin="anonymous"></script>
    <script defer src="https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/contrib/auto-render.min.js" crossorigin="anonymous"></script>
    <script>(function(){function highlightAndMath(){if(window.Prism&&Prism.languages&&Prism.languages.bash&&!Prism.languages.bash['cli-cmd']){Prism.languages.insertBefore('bash','function',{'cli-cmd':{pattern:/(^|[\s;|&])julia(?=[\s;|&]|$)/,lookbehind:true,alias:'function'},'cli-subcmd':{pattern:/(\bapp\.jl\s+)(?:dev|run|build|preview)\b/,lookbehind:true,alias:'keyword'}});}if(window.Prism)Prism.highlightAll();if(window.renderMathInElement){var root=document.getElementById('page-content')||document.body;window.renderMathInElement(root,{delimiters:[{left:'$$',right:'$$',display:true},{left:'$',right:'$',display:false}],ignoredClasses:['snap-notebook','tex','katex'],throwOnError:false});}}document.addEventListener('DOMContentLoaded',highlightAndMath);window.addEventListener('load',highlightAndMath);window.addEventListener('therapy:router:loaded',highlightAndMath);})();</script>"""

# =============================================================================
# App Configuration
# =============================================================================

app = App(
    routes_dir = "src/routes",
    components_dir = "src/components",
    output_dir = "dist",
    base_path = ENV["THERAPY_BASE"],
    layout = :Layout,
    head_extra = DOCS_HEAD_EXTRA,
    config_file = "therapy.toml",
)

# =============================================================================
# Run - dev, run, build, or preview based on args
# =============================================================================

notebooks_dir = joinpath(@__DIR__, "notebooks-static")
if isdir(notebooks_dir)
    Therapy.staticfiles(app, notebooks_dir, "notebooks-static")
end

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
