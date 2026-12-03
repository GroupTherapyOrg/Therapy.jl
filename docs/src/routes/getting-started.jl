() -> begin
    sec_cls = "tv-divider pt-12 space-y-5"
    h2_cls = "tv-title text-2xl sm:text-3xl scroll-mt-24"
    p(args...) = P(:class => "tv-body text-[15.5px]", args...)
    c(s) = Code(:class => "tv-code", s)

    sections = [
        ("installation", "Installation"),
        ("project-structure", "Project Structure"),
        ("ssr-components", "SSR Components"),
        ("interactivity", "Interactive Islands"),
        ("reactivity", "Reactivity & Control Flow"),
        ("view-transitions", "View Transitions"),
        ("browser-apis", "Browser APIs"),
        ("running", "Running Your App"),
    ]

    PageWithTOC(
        sections,
        Div(
            :class => "max-w-3xl space-y-12",
            # Header
            Div(
                :class => "space-y-4",
                P(:class => "tv-eyebrow", "Guide · Pure Julia + WasmGC"),
                H1(:class => "tv-display text-4xl sm:text-5xl", "Getting Started"),
                P(
                    :class => "tv-lede",
                    "Build standalone interactive web apps or full-stack servers in Julia. Render pages on the server with plain functions, add ",
                    c("@island"),
                    " wherever you need client interactivity, and ship compact WasmGC modules compiled by WasmTarget.jl.",
                ),
            ),
            # ── Installation ──
            Section(
                :class => sec_cls,
                H2(:id => "installation", :class => h2_cls, "Installation"),
                p(
                    "Therapy.jl compiles interactive islands with ",
                    Strong(:class => "text-[var(--text)]", "WasmTarget.jl (WasmGC)"),
                    ". Install it from the Julia General registry:",
                ),
                CodeBlock(
                    """using Pkg
Pkg.add("Therapy")""";
                    lang = "julia",
                ),
            ),
            # ── Project Structure ──
            Section(
                :class => sec_cls,
                H2(:id => "project-structure", :class => h2_cls, "Project Structure"),
                p(
                    "A Therapy.jl app uses file-based routing. Each file in ",
                    c("src/routes/"),
                    " defines a page URL, while files in ",
                    c("src/components/"),
                    " are loaded into the shared app scope so every route can call them directly.",
                ),
                CodeBlock(
                    """my-app/
  app.jl                 # App configuration and entry point
  therapy.toml           # Declarative metadata hot-reloaded in dev (optional)
  input.css              # Tailwind CSS v4 entry point (optional)
  src/
    routes/
      index.jl           # /
      getting-started.jl # /getting-started/
      examples/
        index.jl         # /examples/
    components/
      Layout.jl          # Shared SSR page shell
      Counter.jl         # @island component compiled to WasmGC""";
                    lang = "text",
                ),
                Div(
                    :class => "tv-table-wrap mt-2",
                    Table(
                        :class => "tv-table",
                        Thead(Tr(Th("Location"), Th("Runs where"), Th("Role"))),
                        Tbody(
                            Tr(
                                Td(c("app.jl")),
                                Td("Julia host"),
                                Td(
                                    "Configures routes, layout, static mounts, middleware, and runs dev, run, or build",
                                ),
                            ),
                            Tr(
                                Td(c("therapy.toml")),
                                Td("Dev and build"),
                                Td(
                                    "Declarative title, favicon, Prism languages, and UI flags reloaded live without restarting Julia",
                                ),
                            ),
                            Tr(
                                Td(c("src/routes/*.jl")),
                                Td("Build or server (SSR)"),
                                Td(
                                    "File-based pages returning VNodes with full access to Julia packages",
                                ),
                            ),
                            Tr(
                                Td(c("src/components/*.jl")),
                                Td("SSR or WasmGC"),
                                Td(
                                    "Plain functions stay SSR and ",
                                    c("@island"),
                                    " functions compile to WebAssembly",
                                ),
                            ),
                        ),
                    ),
                ),
            ),
            # ── SSR Components ──
            Section(
                :class => sec_cls,
                H2(:id => "ssr-components", :class => h2_cls, "SSR Components"),
                p(
                    "Components are plain Julia functions that return HTML VNodes. They execute at ",
                    Strong(:class => "text-[var(--text)]", "build time"),
                    " (or on the server) with full access to DataFrames, HTTP, Makie, or any other Julia package. No macro is required and zero JavaScript is shipped.",
                ),
                CodeBlock(
                    """# src/routes/index.jl
() -> begin
    Div(
        :class => "space-y-4",
        H1("Hello from Julia"),
        P("Pre-rendered on the server with zero client runtime."),
        P("Use any Julia package directly inside SSR components."),
    )
end""";
                    lang = "julia",
                ),
            ),
            # ── Interactive Islands ──
            Section(
                :class => sec_cls,
                H2(:id => "interactivity", :class => h2_cls, "Interactive Islands"),
                p(
                    "Mark interactive components with ",
                    c("@island"),
                    ". Therapy compiles the island's signals, memos, effects, and event handlers to a compact ",
                    Strong(:class => "text-[var(--text)]", "WasmGC"),
                    " module via ",
                    A(
                        :href => "https://github.com/GroupTherapyOrg/WasmTarget.jl",
                        :target => "_blank",
                        :class => "tv-link",
                        "WasmTarget.jl",
                    ),
                    ". Everything outside an island ships as zero-overhead HTML.",
                ),
                Div(
                    :class => "tv-stage px-6 py-5 flex items-center justify-center",
                    InteractiveCounter(initial = 0),
                ),
                CodeBlock(
                    """# src/components/Counter.jl
@island function Counter(; initial::Int = 0)
    count, set_count = create_signal(initial)
    doubled = create_memo(() -> count() * 2)

    return Div(
        Button(:on_click => () -> set_count(count() - 1), "-"),
        Span(count),
        Button(:on_click => () -> set_count(count() + 1), "+"),
        P("doubled: ", doubled),
    )
end""";
                    lang = "julia",
                ),
                Details(
                    :class => "tv-note tv-tip",
                    Summary("How @island compiles to WasmGC"),
                    Div(
                        :class => "tv-note-body space-y-2.5 text-sm tv-body",
                        P(
                            "With WasmTarget.jl, primitive signals (",
                            c("Int64"),
                            ", ",
                            c("Bool"),
                            ", ",
                            c("Float64"),
                            ") lower directly to WebAssembly globals, while heap values (",
                            c("String"),
                            ", ",
                            c("Vector"),
                            ") compile to native WasmGC struct and array references.",
                        ),
                        P(
                            "Handlers, memos, and effects compile into typed functions inside a per-island ",
                            c(".wasm"),
                            " module. Keep island props concrete (for example ",
                            c("initial::Int = 0"),
                            ") and write type-stable Julia so every island remains trim-verifiable.",
                        ),
                    ),
                ),
            ),
            # ── Reactivity & Control Flow ──
            Section(
                :class => sec_cls,
                H2(:id => "reactivity", :class => h2_cls, "Reactivity & Control Flow"),
                p(
                    "Therapy pairs SolidJS-style fine-grained reactivity with DOM-level control flow. ",
                    c("Show"),
                    " inserts and removes real DOM branches (disposing nested effects automatically), while event handlers are auto-batched so multi-signal writes trigger dependent effects once.",
                ),
                Div(
                    :class => "grid grid-cols-1 md:grid-cols-2 gap-5",
                    Div(
                        :class => "tv-stage p-5 space-y-3.5",
                        Div(
                            :class => "flex items-center justify-between gap-2",
                            Span(
                                :class => "text-sm font-medium text-[var(--text)]",
                                "Show + fallback",
                            ),
                            Span(:class => "text-[11px] font-mono tv-muted", "@island"),
                        ),
                        ShowDemo(initial_visible = 1),
                    ),
                    Div(
                        :class => "tv-stage p-5 space-y-3.5",
                        Div(
                            :class => "flex items-center justify-between gap-2",
                            Span(
                                :class => "text-sm font-medium text-[var(--text)]",
                                "Auto-batched updates",
                            ),
                            Span(:class => "text-[11px] font-mono tv-muted", "@island"),
                        ),
                        BatchDemo(),
                    ),
                ),
                Div(
                    :class => "tv-table-wrap mt-2",
                    Table(
                        :class => "tv-table",
                        Thead(Tr(Th("Primitive"), Th("Purpose"))),
                        Tbody(
                            Tr(
                                Td(c("create_signal(v)")),
                                Td("Reactive state stored in WasmGC globals"),
                            ),
                            Tr(
                                Td(c("create_memo(fn)")),
                                Td(
                                    "Cached derived computation recomputed only on dependency change",
                                ),
                            ),
                            Tr(
                                Td(c("create_effect(fn)")),
                                Td(
                                    "Owner-scoped side effect re-run when tracked signals update",
                                ),
                            ),
                            Tr(
                                Td(c("on_mount(fn)")),
                                Td(
                                    "Runs once after the island finishes wiring up in the browser (hydration), without tracking signal dependencies",
                                ),
                            ),
                            Tr(
                                Td(c("create_selector(sig)")),
                                Td(
                                    "O(1) selection helper paired with BindClass so clicking a row updates only the old and new selected rows",
                                ),
                            ),
                            Tr(
                                Td(c("Show(cond; fallback)")),
                                Td(
                                    "Inserts or removes DOM branches with automatic cleanup",
                                ),
                            ),
                            Tr(
                                Td(c("For(items; key = fn)")),
                                Td(
                                    "Keyed list diffing that keeps existing DOM rows in place with minimal moves and delegates item clicks automatically",
                                ),
                            ),
                        ),
                    ),
                ),
            ),
            # ── View Transitions ──
            Section(
                :class => sec_cls,
                H2(
                    :id => "view-transitions",
                    :class => h2_cls,
                    "View Transitions & Persistence",
                ),
                p(
                    "Internal links are enhanced automatically with Astro-style soft navigation. Clicking a link fetches the next pre-rendered page, swaps ",
                    c("#page-content"),
                    " inside ",
                    c("document.startViewTransition()"),
                    ", updates ",
                    c("NavLink"),
                    " active classes, and hydrates islands on the incoming route.",
                ),
                p(
                    "Because the layout shell outside ",
                    c("#page-content"),
                    " stays mounted (and elements like the sticky header and ",
                    c("DarkModeToggle"),
                    " carry ",
                    c("data-transition-persist"),
                    "), navigation never flashes or resets your theme toggle. Same-page hash anchors (like ",
                    c("#running"),
                    ") bypass the router and scroll natively.",
                ),
                CodeBlock(
                    """# Layout.jl: header persists while #page-content swaps on soft navigation
Header(
    Symbol("data-transition-persist") => "docs-header",
    NavLink(
        "/getting-started/",
        "Getting Started";
        class = "tv-pill",
        active_class = "tv-pill-on",
    ),
    DarkModeToggle(),
)
MainEl(:id => "page-content", content)""";
                    lang = "julia",
                ),
            ),
            # ── Browser APIs ──
            Section(
                :class => sec_cls,
                H2(:id => "browser-apis", :class => h2_cls, "Browser APIs"),
                p(
                    "Use ",
                    c("js()"),
                    " to bridge from WebAssembly into browser APIs. Signal and memo values interpolate via ",
                    c(raw"$1"),
                    ", ",
                    c(raw"$2"),
                    ", and so on.",
                ),
                CodeBlock(
                    """# Console logging (re-runs on every signal change)
create_effect(() -> js("console.log('count:', \\\$1)", count()))

# DOM class toggling
js("document.documentElement.classList.toggle('dark')")

# localStorage persistence
js("localStorage.setItem('count', \\\$1)", count())""";
                    lang = "julia",
                ),
                Details(
                    :class => "tv-note",
                    Summary("Module-level signals share state across islands"),
                    Div(
                        :class => "tv-note-body text-sm tv-body",
                        "Declare ",
                        c("const dark_mode = create_signal(0)"),
                        " at file scope and capture it inside ",
                        c("@island"),
                        ". Every instance of that island stays synchronized automatically, even across separate ",
                        c(".wasm"),
                        " modules. See the live ",
                        A(
                            :href => docs_href("/examples/#dark-mode"),
                            :class => "tv-link",
                            "Dark Mode Toggle example",
                        ),
                        ".",
                    ),
                ),
            ),
            # ── Running ──
            Section(
                :class => sec_cls,
                H2(:id => "running", :class => h2_cls, "Running Your App"),
                p(
                    "Choose between live HMR development, a full-stack Julia server, or a standalone interactive web app bundle:",
                ),
                Div(
                    :class => "tv-table-wrap mt-2",
                    Table(
                        :class => "tv-table",
                        Thead(Tr(Th("Command"), Th("Mode"), Th("What it runs or outputs"))),
                        Tbody(
                            Tr(
                                Td(c("dev")),
                                Td(Strong(
                                    :class => "text-[var(--text)]",
                                    "Development server",
                                )),
                                Td(
                                    "Boots immediately and compiles each ",
                                    c("@island"),
                                    " lazily through a persistent ",
                                    c(".therapy/cache/islands/"),
                                    " cache. Watches routes, components, static mounts, ",
                                    c("therapy.toml"),
                                    ", and Tailwind CSS with surgical HMR and live error overlays.",
                                ),
                            ),
                            Tr(
                                Td(c("run")),
                                Td(Strong(
                                    :class => "text-[var(--text)]",
                                    "Full-stack Julia server",
                                )),
                                Td(
                                    "Pre-compiles routes and islands at startup, then serves live SSR pages, ",
                                    c("/styles.css"),
                                    ", static mounts, JSON API routes, and WebSockets directly from Julia.",
                                ),
                            ),
                            Tr(
                                Td(c("build")),
                                Td(Strong(
                                    :class => "text-[var(--text)]",
                                    "Standalone interactive web app",
                                )),
                                Td(
                                    "Outputs HTML, CSS, and external streaming ",
                                    c(".wasm"),
                                    " modules for full client-side interactivity with zero Julia server, ready for GitHub Pages, Netlify, or any CDN.",
                                ),
                            ),
                            Tr(
                                Td(c("preview")),
                                Td(Strong(
                                    :class => "text-[var(--text)]",
                                    "Static build preview server",
                                )),
                                Td(
                                    "Serves the built ",
                                    c("dist/"),
                                    " directory locally in pure Julia with proper ",
                                    c("application/wasm"),
                                    " MIME types and ",
                                    c("base_path"),
                                    " support.",
                                ),
                            ),
                        ),
                    ),
                ),
                CodeBlock(
                    """# Development server with instant boot, CSS HMR, and surgical island reloads
julia --project=. app.jl dev --port 8080

# Full-stack Julia server (SSR + API routes + WebSockets)
julia --project=. app.jl run --port 8080

# Build standalone interactive web app (optimized WasmGC bundles via wasm-opt by default)
julia --project=. app.jl build

# Preview the built dist/ output locally with full .wasm streaming
julia --project=. app.jl preview --port 4175

# Skip wasm-opt for faster local builds
julia --project=. app.jl build --no-optim""";
                    lang = "bash",
                ),
                Details(
                    :class => "tv-note",
                    Summary("Zero-restart dev diagnostics and automation endpoints"),
                    Div(
                        :class => "tv-note-body text-sm tv-body",
                        "During ",
                        c("dev"),
                        ", query ",
                        c("/_therapy/status"),
                        " for JSON health, revision, and active build errors, or long-poll ",
                        c("/_therapy/wait?since=<rev>&timeout=5000"),
                        " after saving a file. Send ",
                        c("POST /_therapy/rebuild"),
                        " to force a clean recompile without restarting Julia.",
                    ),
                ),
                Div(
                    :class => "pt-4 flex flex-wrap gap-3",
                    A(
                        :href => docs_href("/examples/"),
                        :class => "tv-pill tv-pill-accent",
                        "Explore Live Examples",
                    ),
                    A(
                        :href => docs_href("/benchmarks/"),
                        :class => "tv-pill",
                        "View Benchmarks",
                    ),
                    A(
                        :href => docs_href("/api/"),
                        :class => "tv-pill",
                        "Read the API Reference",
                    ),
                ),
            ),
        ),
    )
end
