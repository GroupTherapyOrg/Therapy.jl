# NotebookShowcase.jl - Shared page layout for the Therapy.jl /notebooks/ tab.
#
# Renders a live Snapshot.jl Pluto notebook directly inside Therapy.jl's DOM
# via `SnapshotNotebook` (no iframe), alongside a View-Transition switcher,
# scientific dashboard rationale, complete Julia embedding recipe, and
# WasmTarget / BinaryPlatforms architecture notes.

const _SHOWCASE_NOTEBOOKS = [
    (
        key = :surface3d_explorer,
        slug = "surface3d_explorer",
        href = "/notebooks/",
        label = "3D Surfaces & Chaos",
        badge = "WasmMakie Axis3 + Scoped ToC · WasmGC",
        summary = "Interactive 3D WasmMakie Axis3 wave interference surface and Lorenz strange attractor compiled from Pluto to WebAssembly, complete with a scoped sticky PlutoUI TableOfContents running inside Therapy's page shell.",
    ),
    (
        key = :svd_geometry,
        slug = "svd_geometry",
        href = "/notebooks/svd/",
        label = "Matrix Geometry & SVD",
        badge = "Linear Algebra · WasmGC",
        summary = "Interactive 2x2 matrix transformation and exact singular value decomposition rendered as live theme-reactive SVG in WebAssembly.",
    ),
    (
        key = :monte_carlo_clt,
        slug = "monte_carlo_clt",
        href = "/notebooks/monte-carlo/",
        label = "Monte Carlo & CLT Lab",
        badge = "Random.Xoshiro + Statistics · WasmGC",
        summary = "Live Julia Random.Xoshiro Monte Carlo sampler and Statistics mean/std converging onto the Central Limit Theorem Gaussian curve.",
    ),
    (
        key = :fractals,
        slug = "fractals",
        href = "/notebooks/fractals/",
        label = "Fractals & Julia Sets",
        badge = "PlutoUI + Scoped ToC · WasmGC",
        summary = "Interactive complex sequences, PlutoImageCoordinatePicker, TwoColumn controls, live WasmMakie Julia sets, and an embedded sticky PlutoUI table of contents.",
    ),
]

const _NOTEBOOK_EMBED_SNIPPET = """using Snapshot
using Therapy

# 1. Export a reactive Pluto notebook as an embeddable HTML fragment + WasmGC islands
Snapshot.export_notebook(
    "notebooks/svd_geometry.jl";
    output_dir = "notebooks-static",
    theme_picker = false,
    fragment = true,
    fragment_dependencies = :host,
    assets_base = "__PI_ASSETS_BASE__",
)

# 2. Mount the exported assets in app.jl
app = App(
    routes_dir = "src/routes",
    components_dir = "src/components",
    title = "Scientific Dashboard",
)
staticfiles(app, joinpath(@__DIR__, "notebooks-static"), "notebooks-static")

# 3. Render the notebook inside any route (src/routes/notebooks/index.jl)
() -> Div(
    H1("Matrix Geometry Lab"),
    SnapshotNotebook(
        joinpath(@__DIR__, "..", "..", "notebooks-static", "svd_geometry.fragment.html");
        assets_base = "/notebooks-static",
    ),
)"""

function NotebookShowcase(active_key::Symbol)
    active = first(filter(nb -> nb.key === active_key, _SHOWCASE_NOTEBOOKS))
    nb_dir = joinpath(dirname(dirname(@__DIR__)), "notebooks-static")
    frag_path = joinpath(nb_dir, "$(active.slug).fragment.html")
    assets_base = docs_href("/notebooks-static")

    sections = [
        ("live-notebook", "Live Notebook"),
        ("why-notebooks", "Why Pluto + Therapy"),
        ("embed-recipe", "Embed in 3 Steps"),
        ("future-wasm", "WasmTarget & BinaryPlatforms"),
    ]

    return PageWithTOC(
        sections,
        Div(
            :class => "space-y-14",
            # Header
            Div(
                :class => "max-w-3xl space-y-4",
                P(
                    :class => "tv-eyebrow",
                    "Pluto.jl · Snapshot.jl · WasmTarget.jl · Native Therapy Components",
                ),
                H1(
                    :class => "tv-display text-4xl sm:text-5xl",
                    "Interactive Notebooks as Components",
                ),
                P(
                    :class => "tv-lede",
                    "Many Julia workflows begin in a ",
                    A(
                        :href => "https://plutojl.org",
                        :target => "_blank",
                        :class => "tv-link",
                        "Pluto.jl",
                    ),
                    " notebook. With ",
                    A(
                        :href => "https://github.com/GroupTherapyOrg/Snapshot.jl",
                        :target => "_blank",
                        :class => "tv-link",
                        "Snapshot.jl",
                    ),
                    ", you can compile those reactive notebooks to WasmGC and embed them directly inside any Therapy.jl route alongside ",
                    Code(:class => "tv-code", "@island"),
                    " controls and ",
                    Code(:class => "tv-code", "WasmMakie"),
                    " plots. No iframes, no running Julia server.",
                ),
            ),

            # Live Notebook Stage
            Section(
                :id => "live-notebook",
                :class => "tv-divider pt-10 space-y-6 scroll-mt-24",
                Div(
                    :class => "flex flex-wrap items-center justify-between gap-4",
                    Div(
                        :class => "flex flex-wrap items-center gap-2",
                        [
                            A(
                                :href => docs_href(nb.href),
                                :class => nb.key === active_key ?
                                    "tv-pill tv-pill-accent" :
                                    "tv-pill",
                                nb.label,
                            )
                            for nb in _SHOWCASE_NOTEBOOKS
                        ]...,
                    ),
                    Span(:class => "tv-badge", active.badge),
                ),
                P(:class => "tv-body text-[15px] max-w-3xl", active.summary),
                Div(
                    :class => "tv-stage p-5 sm:p-8 overflow-x-clip",
                    SnapshotNotebook(frag_path; assets_base = assets_base),
                ),
                P(
                    :class => "text-xs tv-muted",
                    "Tip: toggle light and dark mode in the top bar. Because the notebook mounts natively into Therapy's DOM instead of an iframe, its CSS tokens and SVG diagrams reskin with the page, and switching notebook tabs above runs through Therapy's View Transitions router.",
                ),
            ),

            # Why Pluto + Therapy
            Section(
                :id => "why-notebooks",
                :class => "tv-divider pt-12 space-y-8 scroll-mt-24",
                Div(
                    :class => "max-w-2xl space-y-2.5",
                    H2(
                        :class => "tv-title text-2xl sm:text-3xl",
                        "Built for Scientific Julia Workflows",
                    ),
                    P(
                        :class => "tv-body text-[15px]",
                        "Explore data and models in Pluto, then publish them directly inside a real web application or documentation portal without rewriting your analysis in JavaScript.",
                    ),
                ),
                Div(
                    :class => "grid grid-cols-1 md:grid-cols-3 gap-8",
                    Div(
                        :class => "border-t border-[var(--hairline)] pt-5 space-y-2",
                        H3(:class => "tv-title text-lg", "One Component Tree"),
                        P(
                            :class => "tv-body text-[15px]",
                            "Compose ",
                            Code(:class => "tv-code", "SnapshotNotebook"),
                            " right next to Therapy navigation, authentication, ",
                            Code(:class => "tv-code", "@island"),
                            " forms, and Markdown prose. Shared CSS tokens keep typography and dark mode aligned automatically.",
                        ),
                    ),
                    Div(
                        :class => "border-t border-[var(--hairline)] pt-5 space-y-2",
                        H3(:class => "tv-title text-lg", "Zero-Server Interactivity"),
                        P(
                            :class => "tv-body text-[15px]",
                            "Pluto ",
                            Code(:class => "tv-code", "@bind"),
                            " sliders and inputs drive compiled Julia WasmGC modules directly in the reader's browser. Host on GitHub Pages, Cloudflare, or any static CDN with instant cold starts.",
                        ),
                    ),
                    Div(
                        :class => "border-t border-[var(--hairline)] pt-5 space-y-2",
                        H3(:class => "tv-title text-lg", "SPA View Transitions"),
                        P(
                            :class => "tv-body text-[15px]",
                            "Therapy's client router disposes the previous notebook's WasmGC runtime on ",
                            Code(:class => "tv-code", "therapy:router:before-swap"),
                            " and boots the next notebook cleanly during soft page transitions.",
                        ),
                    ),
                ),
            ),

            # Complete Julia Embedding Recipe
            Section(
                :id => "embed-recipe",
                :class => "tv-divider pt-12 space-y-5 scroll-mt-24",
                Div(
                    :class => "max-w-2xl space-y-2",
                    H2(:class => "tv-title text-2xl sm:text-3xl", "Embed in 3 Steps"),
                    P(
                        :class => "tv-body text-[15px]",
                        "Export your Pluto notebook with ",
                        Code(:class => "tv-code", "fragment = true"),
                        ", mount the output directory via ",
                        Code(:class => "tv-code", "staticfiles"),
                        ", and render ",
                        Code(:class => "tv-code", "SnapshotNotebook"),
                        " in any route.",
                    ),
                ),
                CodeBlock(_NOTEBOOK_EMBED_SNIPPET; lang = "julia"),
            ),

            # Future-proofing for WasmTarget & Julia BinaryPlatforms
            Section(
                :id => "future-wasm",
                :class => "tv-divider pt-12 space-y-5 scroll-mt-24",
                Div(
                    :class => "max-w-3xl space-y-3",
                    H2(
                        :class => "tv-title text-2xl sm:text-3xl",
                        "Ready for Evolving WasmTarget & Julia WebAssembly",
                    ),
                    P(
                        :class => "tv-body text-[15px]",
                        "Both Therapy.jl and Snapshot.jl isolate compilation behind a thin Wasm backend adapter (",
                        Code(:class => "tv-code", "WasmPlatformSpec"),
                        ", ",
                        Code(:class => "tv-code", "compile_island_wasm"),
                        ", and content-addressed on-disk caching). As ",
                        A(
                            :href => "https://github.com/GroupTherapyOrg/WasmTarget.jl",
                            :target => "_blank",
                            :class => "tv-link",
                            "WasmTarget.jl",
                        ),
                        " expands Julia language coverage and as Julia's native WebAssembly ",
                        A(
                            :href => "https://github.com/JuliaLang/julia/pull/64675",
                            :target => "_blank",
                            :class => "tv-link",
                            "BinaryPlatforms support (Julia PR #64675)",
                        ),
                        " brings wasm32 JLL binaries and bridge modules, existing Therapy routes and embedded Snapshot notebooks gain broader Julia package support without rewriting your app.",
                    ),
                ),
                Div(
                    :class => "flex flex-wrap items-center gap-3 pt-1",
                    A(
                        :href => "https://grouptherapyorg.github.io/Snapshot.jl/",
                        :target => "_blank",
                        :class => "tv-pill tv-pill-accent",
                        "Explore Snapshot.jl Docs",
                    ),
                    A(
                        :href => docs_href("/examples/"),
                        :class => "tv-pill",
                        "Compare with @island Examples",
                    ),
                ),
            ),
        ),
    )
end
