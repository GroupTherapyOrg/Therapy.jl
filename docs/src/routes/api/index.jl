let API_FILTER_JS = """<script data-therapy-rerun>(function(){
  var input = document.getElementById('api-filter');
  var countEl = document.getElementById('api-filter-count');
  if (!input || input.dataset.bound) return;
  input.dataset.bound = '1';
  var entries = Array.prototype.slice.call(document.querySelectorAll('[data-api-entry]'));
  var sections = Array.prototype.slice.call(document.querySelectorAll('[data-api-section]'));
  function apply() {
    var q = (input.value || '').trim().toLowerCase();
    var shown = 0;
    entries.forEach(function(el) {
      var hay = (el.getAttribute('data-api-entry') || '').toLowerCase();
      var ok = !q || hay.indexOf(q) !== -1;
      el.style.display = ok ? '' : 'none';
      if (ok) shown++;
    });
    sections.forEach(function(sec) {
      var any = Array.prototype.some.call(sec.querySelectorAll('[data-api-entry]'), function(e){ return e.style.display !== 'none'; });
      sec.style.display = any ? '' : 'none';
    });
    if (countEl) countEl.textContent = shown + (shown === 1 ? ' entry' : ' entries');
    if (window.__therapyToc && window.__therapyToc.update) window.__therapyToc.update();
  }
  input.addEventListener('input', apply);
  if (!window.__therapyApiShortcut) {
    window.__therapyApiShortcut = true;
    document.addEventListener('keydown', function(e) {
      var f = document.getElementById('api-filter');
      if (!f) return;
      if (e.key === '/' && document.activeElement !== f && !/INPUT|TEXTAREA|SELECT/.test(document.activeElement.tagName)) {
        e.preventDefault();
        f.focus();
      } else if (e.key === 'Escape' && document.activeElement === f) {
        f.value = '';
        f.dispatchEvent(new Event('input'));
        f.blur();
      }
    });
  }
})();</script>"""
    () -> begin
        c(s) = Code(:class => "tv-code", s)
        h2_cls = "tv-title text-2xl sm:text-3xl scroll-mt-24"

        api_entry(
            name,
            kind,
            desc_nodes,
            code = nothing;
            lang = "julia",
            note = nothing,
        ) = begin
            search_key = "$(name) $(kind)"
            children = Any[
                Div(
                    :class => "tv-api-head",
                    H3(:class => "tv-api-name", name),
                    Span(:class => "tv-api-kind", kind),
                ),
                P(:class => "tv-body text-sm", desc_nodes...),
            ]
            if code !== nothing
                push!(children, CodeBlock(code; lang = lang))
            end
            if note !== nothing
                push!(children, P(:class => "text-xs tv-muted", note...))
            end
            Div(
                Symbol("data-api-entry") => search_key,
                :class => "tv-api-entry",
                children...,
            )
        end

        sections = [
            ("signals", "Signals"),
            ("control-flow", "Control Flow"),
            ("components", "Components"),
            ("routing", "Routing"),
            ("html-elements", "HTML Elements"),
            ("middleware", "Middleware"),
            ("api-routes", "API Routes"),
            ("static-files", "Static Files"),
            ("websockets", "WebSockets"),
            ("hmr", "Hot Module Replacement"),
        ]

        PageWithTOC(
            sections,
            Div(
                :class => "max-w-3xl space-y-12",
                Div(
                    :class => "space-y-4",
                    P(:class => "tv-eyebrow", "Reference · Therapy.jl + WasmTarget.jl"),
                    H1(:class => "tv-display text-4xl sm:text-5xl", "API Reference"),
                    P(
                        :class => "tv-lede max-w-2xl",
                        "Core reactive primitives, control flow, ",
                        c("@island"),
                        " WasmGC compilation, Astro-style view transitions, and full-stack server APIs. Try them live on the ",
                        A(
                            :href => docs_href("/examples/"),
                            :class => "tv-link",
                            "Examples",
                        ),
                        " page.",
                    ),
                ),
                # Sticky filter bar
                Div(
                    :class => "tv-search-bar",
                    Div(
                        :class => "flex items-center gap-3",
                        Input(
                            :id => "api-filter",
                            :type => "search",
                            :class => "tv-search",
                            :placeholder => "Filter API entries...  (press / to focus)",
                            :autocomplete => "off",
                            :spellcheck => "false",
                            Symbol("aria-label") => "Filter API reference",
                        ),
                        Span(
                            :id => "api-filter-count",
                            :class => "shrink-0 text-xs font-mono tv-muted",
                            "29 entries",
                        ),
                    ),
                ),
                # ── Signals ──
                Section(
                    :id => "signals",
                    Symbol("data-api-section") => "signals",
                    :class => "space-y-4 scroll-mt-24",
                    H2(:class => h2_cls, "Signals"),
                    api_entry(
                        "create_signal(initial)",
                        "reactivity",
                        (
                            "Create a reactive signal returning a ",
                            c("(getter, setter)"),
                            " tuple. Reading the getter inside effects or memos tracks it automatically. Supports ",
                            c("Int64"),
                            ", ",
                            c("Bool"),
                            ", ",
                            c("Float64"),
                            ", and ",
                            c("String"),
                            " lowered directly to WasmGC types.",
                        ),
                        """# Primitive signals compile to Wasm globals
count, set_count = create_signal(0)      # Int64 -> i64
active, set_active = create_signal(true) # Bool  -> i32
temp, set_temp = create_signal(98.6)     # Float64 -> f64

# Heap signals compile to WasmGC references
query, set_query = create_signal("") # String -> WasmGC ref""",
                    ),
                    api_entry(
                        "create_effect(() -> ...)",
                        "reactivity",
                        (
                            "Run an owner-scoped side effect whenever any tracked signal dependency changes. Disposed automatically when its owning scope cleans up. Use ",
                            c("js()"),
                            " to call browser APIs such as ",
                            c("console.log"),
                            ".",
                        ),
                        """create_effect(() -> js("console.log('count:', \\\$1)", count()))
# Runs immediately on mount and re-runs whenever count() changes""",
                    ),
                    api_entry(
                        "create_memo(() -> ...)",
                        "reactivity",
                        (
                            "Create a cached derived value compiled to WasmGC. Recomputes only when tracked dependencies change. Supports primitive and heap return types including ",
                            c("Int64"),
                            ", ",
                            c("Float64"),
                            ", ",
                            c("String"),
                            ", and ",
                            c("Vector{String}"),
                            ".",
                        ),
                        """# Primitive memo cached as i64
doubled = create_memo(() -> count() * 2)

# Vector{String} memo cached as a WasmGC ref
filtered = create_memo(
    () -> begin
        q = lowercase(query())
        result = String[]
        for i in 1:length(items)
            if startswith(lowercase(items[i]), q)
                push!(result, items[i])
            end
        end
        result
    end,
)""",
                    ),
                    api_entry(
                        "batch(() -> ...)",
                        "reactivity",
                        (
                            "Defer effect flushes until all signal writes in the block complete. DOM event handlers are auto-batched; call ",
                            c("batch"),
                            " explicitly in timers or async callbacks.",
                        ),
                        """# Event handlers are auto-batched (dependent effects fire once)
:on_click =>
    () -> begin
        set_a(a() + 1)
        set_b(b() + 10)
    end

# Explicit batch for timers or async callbacks
batch(
    () -> begin
        set_a(1)
        set_b(2)
    end,
)""",
                    ),
                    api_entry(
                        "on_mount(() -> ...)",
                        "lifecycle",
                        (
                            "Run a callback once after the island hydrates into the DOM. Unlike ",
                            c("create_effect"),
                            ", it does not track dependencies and never re-runs.",
                        ),
                        """on_mount() do
    js("document.getElementById('search-input').focus()")
end""",
                    ),
                    api_entry(
                        "on_cleanup(() -> ...)",
                        "lifecycle",
                        (
                            "Register teardown logic for an ",
                            c("@island"),
                            " or Julia component scope. Inside islands, cleanups wire into ",
                            c("island._therapyUnsubs"),
                            " and execute automatically before View Transition DOM swaps.",
                        ),
                        """on_cleanup() do
    js("clearInterval(\\\$1)", timer_id())
end""",
                    ),
                ),
                # ── Control Flow ──
                Section(
                    :id => "control-flow",
                    Symbol("data-api-section") => "control-flow",
                    :class => "space-y-4 scroll-mt-24",
                    H2(:class => h2_cls, "Control Flow"),
                    api_entry(
                        "Show(condition; fallback = ...) do ... end",
                        "control flow",
                        (
                            "Conditional DOM rendering. Inserts and removes real DOM nodes rather than toggling CSS visibility. Accepts a bare signal getter or a closure compiled to WasmGC, plus an optional ",
                            c("fallback"),
                            " VNode.",
                        ),
                        """visible, set_visible = create_signal(1)

Show(visible; fallback = P("Nothing to show.")) do
    P("Mounted in the DOM.")
end

# Closure condition compiled to WasmGC
Show(() -> count() > 5) do
    P("Count is above 5.")
end""",
                    ),
                    api_entry(
                        "create_selector(signal) & BindClass(sel, key, on_cls, off_cls)",
                        "reactivity",
                        (
                            "O(1) selection primitive for keyed lists. When ",
                            c("signal"),
                            " changes, only the previously selected row and newly selected row update their class attribute.",
                        ),
                        """selected, set_selected = create_signal(Int64(0))
is_selected = create_selector(selected)

Tr(
    :class => BindClass(is_selected, row.id, "active", ""),
    Td(A(:on_click => () -> set_selected(row.id), row.label)),
)""",
                    ),
                    api_entry(
                        "For(items; key = fn) do item ... end",
                        "control flow",
                        (
                            "Keyed list diffing compiled to WebAssembly (WasmGC). Passing ",
                            c("key = r -> r.id"),
                            " uses longest increasing subsequence diffing to keep existing DOM rows in place across swaps, shuffles, updates, and removals, clones new rows from a static ",
                            c("<template>"),
                            ", and delegates item click handlers automatically.",
                        ),
                        """Table(Tbody(
    For(rows; key = r -> r.id) do row
        Tr(
            :class => BindClass(is_selected, row.id, "danger", ""),
            Td(row.id),
            Td(A(:on_click => () -> set_selected(row.id), row.label)),
            Td(A(:on_click => () -> remove_row(row.id), "Remove")),
        )
    end,
))""",
                    ),
                ),
                # ── Components ──
                Section(
                    :id => "components",
                    Symbol("data-api-section") => "components",
                    :class => "space-y-4 scroll-mt-24",
                    H2(:class => h2_cls, "Components"),
                    api_entry(
                        "function Name(args...) ... end",
                        "ssr",
                        (
                            "Plain Julia functions returning VNodes are SSR components. They run at build or request time with full access to Julia packages and ship zero WebAssembly.",
                        ),
                        """using DataFrames: DataFrame, names, eachrow

function SummaryTable(df::DataFrame)
    cols = names(df)
    rows = [string.(collect(row)) for row in eachrow(df)]
    return Table(
        Thead(Tr(
            For(cols) do col
                Th(col)
            end,
        )),
        Tbody(
            For(rows) do row
                Tr(
                    For(row) do cell
                        Td(cell)
                    end,
                )
            end,
        ),
    )
end""",
                    ),
                    api_entry(
                        "@island [hydrate = :idle | :eager | :visible] function Name(; kwargs...) ... end",
                        "macro",
                        (
                            "Mark an interactive component to compile into an external streaming WebAssembly (",
                            c(".wasm"),
                            ") file via WasmTarget.jl. Choose ",
                            c("hydrate = :eager"),
                            " to wire up above-the-fold controls immediately, ",
                            c(":idle"),
                            " (default) to load when the browser is idle, or ",
                            c(":visible"),
                            " to defer until scrolled into view via ",
                            c("IntersectionObserver"),
                            ".",
                        ),
                        """@island hydrate = :eager function Counter(; initial::Int = 0)
    count, set_count = create_signal(initial)
    doubled = create_memo(() -> count() * 2)
    create_effect(() -> js("console.log('count:', \\\$1)", count()))

    return Div(
        Button(:on_click => () -> set_count(count() + 1), "+"),
        Span(count),
        Span("doubled: ", doubled),
    )
end""",
                    ),
                    api_entry(
                        "App(...; favicon, head_extra, prism_languages, config_file) & preview(app)",
                        "app",
                        (
                            "Configure ",
                            c("<head>"),
                            " metadata identically across ",
                            c("dev"),
                            ", ",
                            c("run"),
                            ", ",
                            c("build"),
                            ", and ",
                            c("preview"),
                            ". Pass ",
                            c("config_file = \"therapy.toml\""),
                            " to reload declarative fields live during ",
                            c("dev"),
                            " without restarting Julia. Use ",
                            c("julia app.jl preview --port 4175"),
                            " to inspect a built ",
                            c("dist/"),
                            " directory locally.",
                        ),
                        """app = App(
    routes_dir = "src/routes",
    components_dir = "src/components",
    title = "My App",
    favicon = "/favicon.svg",
    head_extra = "<meta name=\\"theme-color\\" content=\\"#1c7322\\">",
    prism_languages = ["julia", "bash"],
    config_file = "therapy.toml",
)
Therapy.run(app)""",
                    ),
                    api_entry(
                        "dev(app; port, host, async) & serve(app)",
                        "app",
                        (
                            "Start the instant-boot dev server with lazy on-demand WasmGC compilation, a persistent two-tier ",
                            c(".therapy/cache/islands/"),
                            " cache, live Tailwind CSS HMR, disk-backed static mounts, and structured error overlays. Pass ",
                            c("async = true"),
                            " from the REPL or tests to get a ",
                            c("DevServerHandle"),
                            " you can shut down with ",
                            c("close(handle)"),
                            ". Query ",
                            c("/_therapy/status"),
                            " or ",
                            c("/_therapy/wait?since=<rev>"),
                            " from scripts and editors to check build health.",
                        ),
                        """# Interactive REPL / programmatic dev server
handle = dev(app; port = 8080, async = true)
# ... edit routes, islands, CSS, static files, or therapy.toml ...
close(handle)

# Production full-stack Julia server (SSR + API + WebSockets)
serve(app; port = 8080, host = "0.0.0.0")""",
                    ),
                    api_entry(
                        "js(code::String, args...)",
                        "interop",
                        (
                            "Call JavaScript from WasmGC via generated module imports. Interpolate signal or memo arguments with ",
                            c(raw"$1"),
                            ", ",
                            c(raw"$2"),
                            ", and so on. No-op during Julia SSR.",
                        ),
                        """js("document.documentElement.classList.toggle('dark')")
js(
    "console.log('count:', \\\$1, 'doubled:', \\\$2)",
    count(),
    doubled(),
)
js("localStorage.setItem('key', \\\$1)", count())""",
                    ),
                ),
                # ── Routing ──
                Section(
                    :id => "routing",
                    Symbol("data-api-section") => "routing",
                    :class => "space-y-4 scroll-mt-24",
                    H2(:class => h2_cls, "Routing"),
                    api_entry(
                        "File-Based Routing",
                        "routing",
                        (
                            "Files in ",
                            c("src/routes/"),
                            " return a zero-argument function producing VNodes. File paths map directly to URLs, serve via SSR, or pre-render into a standalone interactive app during ",
                            c("build"),
                            ".",
                        ),
                        """# Directory structure -> URLs
src/routes/index.jl          # /
src/routes/getting-started.jl # /getting-started/
src/routes/examples/index.jl  # /examples/""",
                    ),
                    api_entry(
                        "Client Navigation (View Transitions)",
                        "routing",
                        (
                            "Following the Astro View Transitions model, internal link clicks fetch the target HTML, diff ",
                            c("<head>"),
                            ", swap ",
                            c("#page-content"),
                            " inside ",
                            c("document.startViewTransition()"),
                            ", update active nav links, and re-hydrate incoming ",
                            c("<therapy-island>"),
                            " elements.",
                        ),
                        """# Automatic navigation lifecycle:
# 1. Intercept internal <a> click (hash links scroll natively)
# 2. Fetch target HTML and diff <head> title + meta tags
# 3. Swap #page-content inside document.startViewTransition()
# 4. Re-hydrate islands and dispatch 'therapy:router:loaded'
# 5. Header / elements outside #page-content persist without flashing""",
                    ),
                    api_entry(
                        "NavLink(href, children...; class, active_class, inactive_class, exact)",
                        "routing",
                        (
                            "Render an anchor tag whose active and inactive classes stay synchronized automatically across client-side navigations.",
                        ),
                        """NavLink(
    "/examples/",
    "Examples";
    class = "tv-pill",
    active_class = "tv-pill-on",
    inactive_class = "",
)

NavLink("/", "Home"; exact = true, active_class = "tv-pill-on")""",
                    ),
                    api_entry(
                        "Hash Anchors & Base Paths",
                        "routing",
                        (
                            "Hash links (",
                            c("href=\"#signals\""),
                            ") bypass the client router so native browser scrolling and history work without ",
                            c("<base href>"),
                            ". Set ",
                            c("base_path"),
                            " on ",
                            c("App"),
                            " for subpath deployments like GitHub Pages.",
                        ),
                        """A(:href => "/Therapy.jl/examples/", "Examples")                   # Soft navigation
A(:href => "#signals", "Jump to Signals")                         # Native hash scroll
A(:href => "https://julialang.org", :target => "_blank", "Julia") # External""",
                    ),
                ),
                # ── HTML Elements ──
                Section(
                    :id => "html-elements",
                    Symbol("data-api-section") => "html-elements",
                    :class => "space-y-4 scroll-mt-24",
                    H2(:class => h2_cls, "HTML Elements"),
                    api_entry(
                        "Div, Span, Button, Input, Canvas, ...",
                        "dom",
                        (
                            "All standard HTML and SVG tags are exported as capitalized Julia functions. Attributes use ",
                            c(":symbol => value"),
                            " pairs, and DOM events use ",
                            c(":on_click"),
                            ", ",
                            c(":on_input"),
                            ", and friends.",
                        ),
                        """Div(
    :class => "space-y-3",
    H2("Interactive controls"),
    Button(:on_click => () -> set_count(count() + 1), "Increment"),
    Input(:type => "range", :min => "1", :max => "50", :value => n, :on_input => set_n),
    Canvas(:width => 800, :height => 400),
)""",
                        note = (
                            "Includes Div, Span, P, A, Button, Input, Form, Label, H1-H6, Strong, Em, Code, Pre, Ul, Ol, Li, Table, Thead, Tbody, Tr, Th, Td, Header, Footer, Nav, MainEl, Section, Article, Details, Summary, Figure, Figcaption, Img, Svg, Canvas, and RawHtml.",
                        ),
                    ),
                ),
                # ── Middleware ──
                Section(
                    :id => "middleware",
                    Symbol("data-api-section") => "middleware",
                    :class => "space-y-4 scroll-mt-24",
                    H2(:class => h2_cls, "Middleware"),
                    api_entry(
                        "compose_middleware(handler, middleware)",
                        "middleware",
                        (
                            "Higher-order HTTP middleware pipeline inspired by Oxygen.jl. Each middleware wraps a handler as ",
                            c("handler -> (req -> response)"),
                            ". The first middleware in the vector is outermost.",
                        ),
                        """function timing_middleware(handler)
    return function (req::HTTP.Request)
        t0 = time()
        res = handler(req)
        @info "request" target = req.target ms = round((time() - t0) * 1000; digits = 1)
        return res
    end
end

pipeline = compose_middleware(base_handler, [timing_middleware, CorsMiddleware()])""",
                    ),
                    api_entry(
                        "CorsMiddleware(; kwargs...)",
                        "middleware",
                        (
                            "Handle OPTIONS preflight requests and attach CORS headers to responses.",
                        ),
                        """cors = CorsMiddleware(
    allowed_origins = ["https://myapp.com"],
    allowed_headers = ["*"],
    allowed_methods = ["GET", "POST", "OPTIONS"],
    allow_credentials = true,
    max_age = 86400,
)""",
                    ),
                    api_entry(
                        "RateLimiterMiddleware(; rate_limit, window)",
                        "middleware",
                        (
                            "Fixed-window per-IP rate limiter returning HTTP 429 when exceeded and setting standard ",
                            c("X-RateLimit-*"),
                            " and ",
                            c("Retry-After"),
                            " headers.",
                        ),
                        """limiter = RateLimiterMiddleware(rate_limit = 100, window = 60)""",
                    ),
                    api_entry(
                        "BearerAuthMiddleware(validate_token; header, scheme)",
                        "middleware",
                        (
                            "Extract a Bearer token from the Authorization header, invoke ",
                            c("validate_token(token)"),
                            ", return 401 on failure, and attach the validated user to ",
                            c("req.context[:user]"),
                            ".",
                        ),
                        """validate(token) = token == "secret" ? Dict("role" => "admin") : nothing
app = App(middleware = [CorsMiddleware(), BearerAuthMiddleware(validate)])""",
                    ),
                ),
                # ── API Routes ──
                Section(
                    :id => "api-routes",
                    Symbol("data-api-section") => "api-routes",
                    :class => "space-y-4 scroll-mt-24",
                    H2(:class => h2_cls, "API Routes"),
                    api_entry(
                        "create_api_router(routes)",
                        "server",
                        (
                            "Define JSON HTTP endpoints with path parameters and per-route middleware. Handlers receive ",
                            c("(req, params)"),
                            " and return JSON-serializable data, an ",
                            c("HTTP.Response"),
                            ", or ",
                            c("nothing"),
                            " (204).",
                        ),
                        """api = create_api_router([
    "/api/users" => Dict(
        "GET" => (req, params) -> ["user1", "user2"],
        "POST" => (req, params) -> json_response(Dict("id" => 1); status = 201),
    ),
    "/api/users/:id" => Dict(
        "GET" => (req, params) -> Dict("id" => parse(Int, params[:id])),
    ),
    "/api/protected" => Dict(
        "GET" => handler,
        :middleware => [BearerAuthMiddleware(validate)],
    ),
])""",
                    ),
                    api_entry(
                        "json_body / text_body / form_body / query_params / json_response",
                        "server",
                        (
                            "Request body extractors and JSON response builders for API handlers.",
                        ),
                        """json_body(req)                                  # Dict or nothing
json_body(req, MyPayload)                       # Typed struct
text_body(req)                                  # Raw String or nothing
form_body(req)                                  # Form Dict or nothing
query_params(req)                               # Dict{String, String}
json_response(Dict("ok" => true); status = 200) # HTTP.Response""",
                    ),
                ),
                # ── Static Files ──
                Section(
                    :id => "static-files",
                    Symbol("data-api-section") => "static-files",
                    :class => "space-y-4 scroll-mt-24",
                    H2(:class => h2_cls, "Static Files"),
                    api_entry(
                        "staticfiles(app, folder, mountdir = \"static\"; headers, loadfile)",
                        "server",
                        (
                            "Walk ",
                            c("folder"),
                            " and cache every file as a GET route under ",
                            c("mountdir"),
                            " with MIME inference via ",
                            c("MIMEs.jl"),
                            ". Static mounts are also copied into ",
                            c("output_dir"),
                            " during ",
                            c("build(app)"),
                            ".",
                        ),
                        """staticfiles(
    app,
    joinpath(@__DIR__, "public"),
    "assets";
    headers = ["Cache-Control" => "public, max-age=3600"],
)""",
                    ),
                    api_entry(
                        "dynamicfiles(app, folder, mountdir = \"static\"; headers, loadfile)",
                        "server",
                        (
                            "Like ",
                            c("staticfiles"),
                            ", but re-reads file contents from disk on every request during development. Page routes always take precedence over static mounts.",
                        ),
                        """dynamicfiles(app, "./content", "blog"; headers = ["Cache-Control" => "no-cache"])""",
                    ),
                ),
                # ── WebSockets ──
                Section(
                    :id => "websockets",
                    Symbol("data-api-section") => "websockets",
                    :class => "space-y-4 scroll-mt-24",
                    H2(:class => h2_cls, "WebSockets"),
                    api_entry(
                        "websocket(path, handler; middleware)",
                        "realtime",
                        (
                            "Register per-path WebSocket handlers with optional path parameters and upgrade middleware.",
                        ),
                        """# using Therapy, HTTP
websocket("/ws/room/:id") do ws, params
    room_id = params[:id]
    for msg in ws
        HTTP.WebSockets.send(ws, "[\$room_id] " * String(msg))
    end
end""",
                    ),
                    api_entry(
                        "subscribe / unsubscribe / broadcast_channel / broadcast_all",
                        "realtime",
                        (
                            "Channel-based pub/sub and connection lifecycle callbacks (",
                            c("on_ws_connect"),
                            ", ",
                            c("on_ws_disconnect"),
                            ", ",
                            c("on_channel_message"),
                            ") multiplexed over WebSockets.",
                        ),
                        """subscribe(conn, "chat")
broadcast_channel("chat", Dict("type" => "message", "text" => "hello"))
on_ws_connect() do conn
    println("Connected: \$(conn.id)")
end""",
                    ),
                ),
                # ── HMR ──
                Section(
                    :id => "hmr",
                    Symbol("data-api-section") => "hmr",
                    :class => "space-y-4 scroll-mt-24",
                    H2(:class => h2_cls, "Hot Module Replacement"),
                    api_entry(
                        "julia --project=. app.jl dev",
                        "tooling",
                        (
                            "OS-level file watching via ",
                            c("FileWatching"),
                            " recompiles only the edited ",
                            c("@island"),
                            ", pushes fresh WasmGC bytes over WebSocket, and preserves matching signal globals across the swap. CSS edits swap stylesheets in place without reloading.",
                        ),
                        """# Component .jl change -> surgical WasmGC recompile + signal state preserved
# input.css change     -> Tailwind rebuild + in-place stylesheet swap
# Route .jl change     -> route reload + browser refresh

julia --project=. app.jl dev""",
                        lang = "bash",
                    ),
                ),
                RawHtml(API_FILTER_JS),
            ),
        )
    end
end
