() -> begin
    c(s) = Code(:class => "tv-code", s)

    sections = [
        ("plot-gallery", "Plot Gallery"),
        ("interactive-dashboard", "Plot Dashboard"),
        ("notebook", "Reactive Notebook"),
        ("counter", "Counter"),
        ("dark-mode", "Dark Mode Toggle"),
        ("search", "Search"),
        ("todo", "Todo List"),
        ("show", "Show / Fallback"),
        ("lifecycle", "Mount vs Effect"),
        ("batching", "Auto-Batching"),
        ("signal-types", "Signal Types"),
        ("data-table", "Data Table"),
    ]

    demo_section(
        id,
        title,
        badge,
        desc_nodes,
        demo_node,
        code = nothing;
        secondary_badge = false,
    ) = begin
        badge_cls = secondary_badge ? "tv-badge tv-badge-secondary" : "tv-badge"
        children = Any[
            Div(
                :class => "space-y-2.5",
                Div(
                    :class => "flex flex-wrap items-center justify-between gap-3",
                    H2(
                        :id => id,
                        :class => "tv-title text-2xl sm:text-3xl scroll-mt-24",
                        title,
                    ),
                    Span(:class => badge_cls, badge),
                ),
                P(:class => "tv-body text-[15px] max-w-3xl", desc_nodes...),
            ),
            Div(:class => "tv-stage p-6 sm:p-8 flex justify-center", demo_node),
        ]
        if code !== nothing
            push!(
                children,
                Details(
                    :class => "tv-source",
                    Summary("View Julia source"),
                    CodeBlock(code; lang = "julia", scroll = true),
                ),
            )
        end
        Section(:class => "tv-divider pt-12 space-y-6", children...)
    end

    PageWithTOC(
        sections,
        Div(
            :class => "space-y-14",
            Div(
                :class => "max-w-2xl space-y-4",
                P(
                    :class => "tv-eyebrow",
                    _DASHBOARD_WASM_V2_READY ?
                        "Interactive Gallery · 11 Live WasmGC Islands + Build-Time Plots" :
                        "Interactive Gallery · 10 Live WasmGC Islands + Build-Time WasmMakie Plots",
                ),
                H1(:class => "tv-display text-4xl sm:text-5xl", "Examples"),
                P(
                    :class => "tv-lede",
                    "Every interactive widget below runs compiled Julia via WasmTarget v0.6 (WasmGC). Expand any section to inspect its source, or browse ",
                    A(
                        :href =>
                            "https://github.com/GroupTherapyOrg/Therapy.jl/tree/main/docs/src/components",
                        :target => "_blank",
                        :class => "tv-link",
                        "docs/src/components",
                    ),
                    ".",
                ),
            ),
            # ── Plot Gallery (Build-time WasmMakie html_snippet) ──
            Section(
                :class => "tv-divider pt-12 space-y-6",
                Div(
                    :class => "space-y-2.5",
                    Div(
                        :class => "flex flex-wrap items-center justify-between gap-3",
                        H2(
                            :id => "plot-gallery",
                            :class => "tv-title text-2xl sm:text-3xl scroll-mt-24",
                            "Plot Gallery",
                        ),
                        Span(:class => "tv-badge tv-badge-secondary", "SSR · zero Wasm"),
                    ),
                    P(
                        :class => "tv-body text-[15px] max-w-3xl",
                        "WasmMakie plots rendered at ",
                        Strong(:class => "text-[var(--text)]", "build time"),
                        " through ",
                        c("html_snippet(fig)"),
                        ": a canvas, recorded Canvas2D commands, and a lightweight replayer. Zero WebAssembly, zero hydration.",
                    ),
                ),
                PlotGallery(),
            ),
            # ── Interactive Plot Dashboard (WasmMakie + WasmGC @island) ──
            demo_section(
                "interactive-dashboard",
                "Plot Dashboard",
                _DASHBOARD_WASM_V2_READY ?
                    "WasmMakie · @island" :
                    "WasmMakie · SSR preview",
                (
                    "One ",
                    c("WasmMakie.Figure"),
                    " with four ",
                    c("Axis"),
                    " subplots (",
                    c("lines!"),
                    ", ",
                    c("scatter!"),
                    ", ",
                    c("barplot!"),
                    ", ",
                    c("heatmap!"),
                    ") driven together by ",
                    c("freq"),
                    ", ",
                    c("n_pts"),
                    ", and ",
                    c("shift"),
                    ".",
                ),
                InteractivePlotDashboard(),
                """import WasmMakie as WM
using WasmMakie: lines!, scatter!, barplot!, heatmap!

@island function InteractivePlotDashboard()
    freq, set_freq = create_signal(Int64(3))
    n_pts, set_n_pts = create_signal(Int64(12))
    shift, set_shift = create_signal(Int64(0))

    create_effect(() -> begin
        fig = WM.Figure(size = (1000.0, 560.0))
        ax_ln = WM.Axis(fig[1, 1]; title = "lines!", subtitle = "freq + n_pts")
        ax_sc = WM.Axis(fig[1, 2]; title = "scatter!", subtitle = "n_pts")
        ax_bp = WM.Axis(fig[2, 1]; title = "barplot!", subtitle = "shift")
        ax_hm = WM.Axis(fig[2, 2]; title = "heatmap!", subtitle = "freq + shift")
        # Populate subplots and replay in WasmGC ...
        WM.render!(fig, WM.WasmCtx())
    end)

    return Div(
        Canvas(:width => 1000, :height => 560),
        Button(:on_click => () -> set_freq(freq() + Int64(1)), "+"),
    )
end""",
            ),
            # ── Reactive Notebook ──
            demo_section(
                "notebook",
                "Reactive Notebook",
                "slider + memos + Show",
                (
                    "A two-way range slider (",
                    c(":on_input => set_n"),
                    ") driving two derived ",
                    c("create_memo"),
                    " integer series in WasmGC, with ",
                    c("Show()"),
                    " folding code cells.",
                ),
                NotebookDemo(n_init = 12),
                """@island function NotebookDemo(; n_init::Int = 12)
    n, set_n = create_signal(n_init)
    show_code, set_show_code = create_signal(1)

    tri_sum = create_memo(() -> begin
        k = n(); s = Int64(0); i = Int64(1)
        while i <= k; s = s + i; i = i + Int64(1); end
        s
    end)

    return Div(
        Input(:type => "range", :min => "1", :max => "50", :value => n, :on_input => set_n),
        Span(tri_sum),
        Button(:on_click => () -> set_show_code(1 - show_code()), "Toggle code"),
        Show(show_code) do
            Div("tri_sum = create_memo(() -> sum(1:n()))")
        end,
    )
end""";
                secondary_badge = true,
            ),
            # ── Counter ──
            demo_section(
                "counter",
                "Counter",
                "signal + memo + effect",
                (
                    "Fine-grained signals, a cached ",
                    c("create_memo"),
                    ", and an effect streaming updates to ",
                    c("console.log"),
                    ".",
                ),
                InteractiveCounter(initial = 0),
                """@island function InteractiveCounter(; initial::Int = 0)
    count, set_count = create_signal(initial)
    doubled = create_memo(() -> count() * 2)
    create_effect(() -> js("console.log('count:', \\\$1, 'doubled:', \\\$2)", count(), doubled()))

    return Div(
        Button(:on_click => () -> set_count(count() - 1), "-"),
        Span(count),
        Button(:on_click => () -> set_count(count() + 1), "+"),
        Span("doubled ", Span(doubled)),
    )
end""",
            ),
            # ── Dark Mode Toggle ──
            demo_section(
                "dark-mode",
                "Dark Mode Toggle",
                "shared signal",
                (
                    "Cross-island state sharing: this toggle and the navbar toggle are independent ",
                    c("@island"),
                    " modules subscribed to the same module-level ",
                    c("dark_mode"),
                    " signal.",
                ),
                Div(
                    :class => "flex items-center gap-4",
                    Span(:class => "text-sm tv-body", "Toggle site theme →"),
                    DarkModeToggle(),
                ),
                """const dark_mode = create_signal(0)

@island function DarkModeToggle()
    is_dark, set_dark = dark_mode
    js("if(document.documentElement.classList.contains('dark'))\\\$1(1)", set_dark)

    return Button(:on_click => () -> begin
        set_dark(1 - is_dark())
        js("document.documentElement.classList.toggle('dark')")
        js("localStorage.setItem('therapy-theme', ...)")
    end, "Toggle")
end""";
                secondary_badge = true,
            ),
            # ── Search Demo ──
            demo_section(
                "search",
                "Search",
                "WasmGC String signal",
                (
                    "String signal stored as a WasmGC reference global; on each keystroke a reactive memo filters items with ",
                    c("lowercase"),
                    " and ",
                    c("startswith"),
                    " inside WebAssembly.",
                ),
                SearchDemo(),
                """@island function SearchableList(;
    items_data::Vector{String} = String[],
    visible_init::Int = 12,
)
    query, set_query = create_signal("")
    visible_count, set_visible_count = create_signal(visible_init)
    total_count, _ = create_signal(length(items_data))

    visible_items = create_memo(() -> begin
        q = lowercase(query())
        n = visible_count()
        filtered = String[]
        for i in 1:length(items_data)
            if length(q) == 0 || startswith(lowercase(items_data[i]), q)
                push!(filtered, items_data[i])
            end
        end
        result = String[]
        for i in 1:min(n, length(filtered))
            push!(result, filtered[i])
        end
        result
    end)

    return Div(
        Input(:type => "text", :on_input => set_query),
        For(visible_items) do item; Div(item); end,
        Show(() -> visible_count() < total_count()) do
            Button(:on_click => () -> set_visible_count(visible_count() + 12), "show more")
        end,
    )
end""",
            ),
            # ── Todo List ──
            demo_section(
                "todo",
                "Todo List",
                "For + Show + disposal",
                (
                    "Keyed list rendering with ",
                    c("For()"),
                    " backed by a ",
                    c("Vector{String}"),
                    " memo, disposing item owners automatically as rows are removed.",
                ),
                TodoDemo(),
                """@island function TodoList(; items_data::Vector{String} = String[])
    remaining, set_remaining = create_signal(length(items_data))
    total, _ = create_signal(length(items_data))

    visible = create_memo(() -> begin
        n = remaining()
        result = String[]
        for i in 1:min(n, length(items_data))
            push!(result, items_data[i])
        end
        result
    end)

    return Div(
        Span(remaining, " / \$(length(items_data))"),
        For(visible) do item; Div(Span(item)); end,
        Show(() -> remaining() > 0) do
            Button(:on_click => () -> set_remaining(remaining() - 1), "Remove last")
        end,
        Show(() -> remaining() < total()) do
            Button(:on_click => () -> set_remaining(remaining() + 1), "Add back")
        end,
    )
end""";
                secondary_badge = true,
            ),
            # ── Show / Fallback ──
            demo_section(
                "show",
                "Show / Fallback",
                "conditional DOM",
                (
                    "Conditional rendering with ",
                    c("Show()"),
                    " and a ",
                    c("fallback"),
                    " branch that mounts and unmounts real DOM subtrees.",
                ),
                ShowDemo(initial_visible = 1),
                """@island function ShowDemo(; initial_visible::Int = 1)
    visible, set_visible = create_signal(initial_visible)
    create_effect(() -> js("console.log('ShowDemo visible:', \\\$1)", visible()))

    return Div(
        Button(:on_click => () -> set_visible(1 - visible()), "Toggle Content"),
        Show(visible; fallback = P("Content is hidden.")) do
            P("Mounted in the DOM right now.")
        end,
    )
end""",
            ),
            # ── Mount vs Effect ──
            demo_section(
                "lifecycle",
                "Mount vs Effect Lifecycle",
                "on_mount + create_effect",
                (
                    c("on_mount"),
                    " executes once after hydration, while ",
                    c("create_effect"),
                    " re-runs on every tracked signal update.",
                ),
                MountDemo(),
                """@island function MountDemo()
    count, set_count = create_signal(0)
    on_mount(() -> js("console.log('on_mount: I ran once!')"))
    create_effect(() -> js("console.log('create_effect: count is', \\\$1)", count()))

    return Div(
        Button(:on_click => () -> set_count(count() + 1), "Click me"),
        P("count: ", count),
    )
end""";
                secondary_badge = true,
            ),
            # ── Auto-Batching ──
            demo_section(
                "batching",
                "Auto-Batching",
                "batched handlers",
                (
                    "Event handlers batch multiple signal writes automatically so dependent effects flush once.",
                ),
                BatchDemo(),
                """@island function BatchDemo()
    a, set_a = create_signal(0)
    b, set_b = create_signal(0)
    create_effect(() -> js("console.log('effect: a=', \\\$1, 'b=', \\\$2)", a(), b()))

    return Div(
        P("a=", Span(a), "  b=", Span(b)),
        Button(:on_click => () -> begin
            set_a(a() + 1)
            set_b(b() + 10)
        end, "Increment both"),
        Button(:on_click => () -> begin
            set_a(0)
            set_b(0)
        end, "Reset"),
    )
end""",
            ),
            # ── Signal Types ──
            demo_section(
                "signal-types",
                "Signal Types",
                "Int64 · Bool · Float64 · String",
                (
                    "Four native WebAssembly signal types: ",
                    c("Int64"),
                    " (i64), ",
                    c("Bool"),
                    " (i32), ",
                    c("Float64"),
                    " (f64), and ",
                    c("String"),
                    " (WasmGC ref).",
                ),
                SignalTypesDemo(),
                """@island function SignalTypesDemo()
    count, set_count = create_signal(0)        # Int64   -> i64
    active, set_active = create_signal(false)  # Bool    -> i32
    temp, set_temp = create_signal(98.6)       # Float64 -> f64
    name, set_name = create_signal("")         # String  -> WasmGC ref

    create_effect(() -> js("console.log('signals:', \\\$1, \\\$2, \\\$3, \\\$4)", count(), active(), temp(), name()))

    return Div(
        Button(:on_click => () -> set_count(count() + 1), "+"),
        Button(:on_click => () -> set_active(!active()), Span(active)),
        Button(:on_click => () -> set_temp(temp() + 1.0), "+"),
        Input(:type => "text", :on_input => set_name),
    )
end""";
                secondary_badge = true,
            ),
            # ── Data Table ──
            demo_section(
                "data-table",
                "Data Table",
                "SSR + WasmGC sorting",
                (
                    "Two-tier SSR + ",
                    c("@island"),
                    " architecture: ",
                    c("DataTable()"),
                    " prepares column vectors on the server and ",
                    c("DataExplorer()"),
                    " sorts row indices in WasmGC. Click any header to sort.",
                ),
                DataTable(),
                """# Tier 1: SSR prepares column vectors with full Julia access
function DataTable()
    names = ["Alice", "Bob", "Carol", ...]
    ages = ["28", "35", "42", ...]
    scores = ["95.2", "87.1", "91.8", ...]
    cities = ["Portland", "Austin", "Denver", ...]
    return DataExplorer(col_names = names, col_ages = ages, col_scores = scores, col_cities = cities)
end

# Tier 2: @island sorts and paginates indices inside WasmGC
@island function DataExplorer(; col_names::Vector{String} = String[], ...)
    visible_count, set_visible_count = create_signal(10)
    sort_col, set_sort_col = create_signal(0)

    visible_indices = create_memo(() -> begin
        # Sort indices by selected column using isless(...) and take first N
        ...
    end)

    return Div(Table(
        Thead(Tr(Th(:on_click => sort_by_name, "Name"), ...)),
        Tbody(For(visible_indices) do idx
            Tr(Td(col_names[idx]), Td(col_ages[idx]), Td(col_scores[idx]), Td(col_cities[idx]))
        end),
    ))
end""",
            ),
        ),
    )
end
