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

    demo_card(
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
                :class => "flex flex-wrap items-center justify-between gap-3",
                H2(
                    :id => id,
                    :class => "tv-title text-2xl sm:text-3xl scroll-mt-24",
                    title,
                ),
                Span(:class => badge_cls, badge),
            ),
            P(:class => "tv-body text-[15px]", desc_nodes...),
            Div(:class => "tv-stage p-5 sm:p-7 flex justify-center", demo_node),
        ]
        if code !== nothing
            push!(children, CodeBlock(code; lang = "julia", scroll = true))
        end
        Section(:class => "tv-tile p-6 sm:p-8 space-y-5", children...)
    end

    PageWithTOC(
        sections,
        Div(
            :class => "space-y-10",
            Div(
                :class => "max-w-2xl space-y-4",
                P(
                    :class => "tv-eyebrow",
                    _DASHBOARD_WASM_V2_READY ?
                        "Interactive Gallery · 11 Live WasmGC Islands + Build-Time Plots" :
                        "Interactive Gallery · 10 Live WasmGC Islands + Build-Time WasmMakie Plots",
                ),
                H1(:class => "tv-display text-4xl sm:text-5xl lg:text-6xl", "Examples"),
                P(
                    :class => "tv-body text-lg",
                    "Every interactive widget below runs compiled Julia via WasmTarget v0.6 (WasmGC). Inspect the complete component sources in ",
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
                :class => "space-y-5",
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
                    ": a canvas, the recorded Canvas2D command stream, and the lightweight replayer. No WebAssembly and no hydration are needed.",
                ),
                PlotGallery(),
            ),
            # ── Interactive Plot Dashboard (WasmMakie + WasmGC @island) ──
            demo_card(
                "interactive-dashboard",
                "Plot Dashboard",
                _DASHBOARD_WASM_V2_READY ?
                    "WasmMakie · @island" :
                    "WasmMakie · SSR preview",
                (
                    "One ",
                    c("@island"),
                    ", one ",
                    c("<canvas>"),
                    ", and one ",
                    c("WasmMakie.Figure"),
                    " with four ",
                    c("Axis"),
                    " subplots driven by three signals (",
                    c("freq"),
                    ", ",
                    c("n_pts"),
                    ", ",
                    c("shift"),
                    "). Adjusting ",
                    c("freq"),
                    " redraws both the line plot and heatmap; ",
                    c("n_pts"),
                    " updates the scatter and line density; ",
                    c("shift"),
                    " rotates the bars and shifts the heatmap phase in a single reactive ",
                    c("WM.render!"),
                    " pass.",
                ),
                InteractivePlotDashboard(),
                """import WasmMakie as WM
using WasmMakie: lines!, scatter!, barplot!, heatmap!

@island function InteractivePlotDashboard()
    freq, set_freq = create_signal(Int64(3))
    n_pts, set_n_pts = create_signal(Int64(12))
    shift, set_shift = create_signal(Int64(0))

    create_effect(() -> begin
        f = Float64(freq())
        npts = n_pts()
        sh = shift()
        phase = Float64(sh) * 0.5

        fig = WM.Figure(size = (1000.0, 560.0))
        ax_ln = WM.Axis(fig[1, 1]; title = "lines!", subtitle = "freq + n_pts")
        ax_sc = WM.Axis(fig[1, 2]; title = "scatter!", subtitle = "n_pts")
        ax_bp = WM.Axis(fig[2, 1]; title = "barplot!", subtitle = "shift")
        ax_hm = WM.Axis(fig[2, 2]; title = "heatmap!", subtitle = "freq + shift")

        # Populate lines!, scatter!, barplot!, heatmap! in WasmGC ...
        WM.render!(fig, WM.WasmCtx())
    end)

    return Div(
        Canvas(:width => 1000, :height => 560),
        Button(:on_click => () -> set_freq(freq() + Int64(1)), "+"),
    )
end""",
            ),
            # ── Reactive Notebook ──
            demo_card(
                "notebook",
                "Reactive Notebook",
                "slider + memos + Show",
                (
                    "A reactive notebook island combining a two-way range slider (",
                    c(":on_input => set_n"),
                    "), two derived ",
                    c("create_memo"),
                    " cells recomputing integer series in WasmGC, and ",
                    c("Show()"),
                    " to fold or unfold code cells.",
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
            demo_card(
                "counter",
                "Counter",
                "signal + memo + effect",
                (
                    "Fine-grained signals, a cached ",
                    c("create_memo"),
                    ", and an effect streaming updates to ",
                    c("console.log"),
                    ". Open your browser console (F12) as you click.",
                ),
                InteractiveCounter(initial = 0),
                """@island function InteractiveCounter(; initial::Int = 0)
    count, set_count = create_signal(initial)
    doubled = create_memo(() -> count() * 2)
    create_effect(() -> js("console.log('count:', \\\$1, 'doubled:', \\\$2)", count(), doubled()))

    return Div(
        Div(
            Button(:on_click => () -> set_count(count() - 1), "-"),
            Span(count),
            Button(:on_click => () -> set_count(count() + 1), "+"),
        ),
        Span("doubled ", Span(doubled)),
    )
end""",
            ),
            # ── Dark Mode Toggle ──
            demo_card(
                "dark-mode",
                "Dark Mode Toggle",
                "shared signal",
                (
                    "Cross-island state sharing. This toggle and the one in the header are independent ",
                    c("@island"),
                    " instances with separate WasmGC modules that subscribe to the same module-level ",
                    c("dark_mode"),
                    " signal.",
                ),
                Div(
                    :class => "tv-control-surface flex items-center gap-4 px-5 py-3",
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
            demo_card(
                "search",
                "Search",
                "WasmGC String signal",
                (
                    "Leptos-style string signals compiled to WasmGC. ",
                    c("create_signal(\"\")"),
                    " stores the query as a WasmGC reference global; on each keystroke, a reactive memo filters the dataset using ",
                    c("lowercase"),
                    " and ",
                    c("startswith"),
                    " directly inside WebAssembly.",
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
            demo_card(
                "todo",
                "Todo List",
                "For + Show + disposal",
                (
                    "Dynamic keyed list rendering with ",
                    c("For()"),
                    " backed by a memo returning ",
                    c("Vector{String}"),
                    ". Shrinking the list removes DOM nodes and disposes item owners, while ",
                    c("Show()"),
                    " conditions control button visibility.",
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

    create_effect(() -> js("console.log('todo remaining:', \\\$1)", remaining()))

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
            demo_card(
                "show",
                "Show / Fallback",
                "conditional DOM",
                (
                    "Conditional rendering with ",
                    c("Show()"),
                    " and a ",
                    c("fallback"),
                    " branch. Toggling swaps real DOM subtrees and cleans up any nested reactive owners.",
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
            demo_card(
                "lifecycle",
                "Mount vs Effect Lifecycle",
                "on_mount + create_effect",
                (
                    c("on_mount"),
                    " executes once after island hydration, while ",
                    c("create_effect"),
                    " re-runs on every tracked signal update. Open your browser console (F12) and click the button to observe both.",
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
            demo_card(
                "batching",
                "Auto-Batching",
                "batched handlers",
                (
                    "Event handlers automatically batch multiple signal writes. Clicking ",
                    Strong(:class => "text-[var(--text)]", "Increment both"),
                    " updates two signals while firing the dependent effect only once.",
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
            demo_card(
                "signal-types",
                "Signal Types",
                "Int64 · Bool · Float64 · String",
                (
                    "All four core signal types compiled to WebAssembly: ",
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
    count, set_count = create_signal(0)        # Int64  -> i64
    active, set_active = create_signal(false)  # Bool   -> i32
    temp, set_temp = create_signal(98.6)       # Float64 -> f64
    name, set_name = create_signal("")         # String -> WasmGC ref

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
            demo_card(
                "data-table",
                "Data Table",
                "SSR + WasmGC sorting",
                (
                    "Two-tier SSR + ",
                    c("@island"),
                    " architecture. ",
                    c("DataTable()"),
                    " prepares column vectors on the server and passes them to ",
                    c("DataExplorer()"),
                    ", which sorts integer row indices using Julia ",
                    c("isless()"),
                    " inside WasmGC. Click any column header to toggle ascending or descending order.",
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
