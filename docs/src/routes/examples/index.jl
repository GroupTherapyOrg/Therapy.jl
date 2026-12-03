() -> begin
    c(s) = Code(:class => "tv-code", s)

    sections = [
        ("orbit-3d", "Interactive 3D Surface"),
        ("plot-gallery", "Plot Gallery"),
        ("interactive-dashboard", "Plot Dashboard"),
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
        badge_cls = "tv-badge"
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
            Div(:class => "tv-stage p-5 sm:p-6 flex justify-center", demo_node),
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
                    "Interactive Gallery · 12 Live WasmGC Islands + 3D & 2D Build-Time Plots",
                ),
                H1(:class => "tv-display text-4xl sm:text-5xl", "Examples"),
                P(
                    :class => "tv-lede",
                    "Every interactive widget below runs compiled Julia via WasmTarget.jl (WasmGC). Expand any section to inspect its source, or browse ",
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
            # ── Interactive 3D Surface (WasmMakie Axis3 + WasmGC @island) ──
            demo_section(
                "orbit-3d",
                "Interactive 3D Surface",
                "WasmMakie Axis3 · @island",
                (
                    "Pure-Julia 3D ",
                    c("WasmMakie.Axis3"),
                    " with a z-buffered Blinn-Phong triangle rasterizer (",
                    c("surface!"),
                    " + ",
                    c("wireframe!"),
                    " + ",
                    c("Colorbar"),
                    ") compiled to WasmGC via ",
                    c("WasmMakieTherapyExt"),
                    ". Drag directly on the canvas to orbit or scroll to zoom — zero WebGL, zero Three.js.",
                ),
                Orbit3DShowcase(),
                """import WasmMakie as WM
using WasmMakie: surface!, wireframe!

@island hydrate = :visible function Orbit3DShowcase()
    az_deg, set_az_deg = create_signal(Int64(230))
    el_deg, set_el_deg = create_signal(Int64(24))
    zoom_pct, set_zoom_pct = create_signal(Int64(100))

    create_effect(() -> begin
        fig = WM.Figure(size = (880.0, 480.0))
        ax = WM.Axis3(fig[1, 1];
            azimuth = Float64(az_deg()) * pi / 180,
            elevation = Float64(el_deg()) * pi / 180,
            zoom_mult = Float64(zoom_pct()) / 100.0,
        )
        sf = surface!(ax, xs, ys, zs, nx, ny; colormap = :viridis)
        wireframe!(ax, xs, ys, zs, nx, ny; color = (0.0, 0.0, 0.0, 0.22))
        WM.Colorbar(fig[1, 2], sf; label = "Amplitude")
        WM.render!(fig, WM.WasmCtx())
    end)
    ...
end""",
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
                        Span(:class => "tv-badge", "SSR · zero Wasm"),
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
                "WasmMakie · @island",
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

    create_effect(
        () -> begin
            f = Float64(freq())
            n = n_pts()
            sh = shift()
            phase = Float64(sh) * 0.5

            fig = WM.Figure(size = (1000.0, 560.0))

            ax_ln = WM.Axis(fig[1, 1]; title = "lines!", subtitle = "freq + n_pts")
            xs = [Float64(i) / Float64(n * 12) * 6.28318 for i in 1:(n * 12)]
            ys = [sin(x * f) for x in xs]
            lines!(ax_ln, xs, ys; color = :blue, linewidth = 2.0)

            ax_sc = WM.Axis(fig[1, 2]; title = "scatter!", subtitle = "n_pts")
            sx = [Float64(i) for i in 1:n]
            sy = [cos(Float64(i) * 0.6) * 4.0 + 5.0 for i in 1:n]
            scatter!(ax_sc, sx, sy; color = :red, markersize = 8.0)

            ax_bp = WM.Axis(fig[2, 1]; title = "barplot!", subtitle = "shift")
            base = Float64[3.0, 7.0, 2.0, 5.0, 8.0, 4.0, 6.0]
            nb = length(base)
            hs = [base[mod(k - 1 + sh, nb) + 1] for k in 1:nb]
            barplot!(ax_bp, Float64[1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0], hs; color = :green)

            ax_hm = WM.Axis(fig[2, 2]; title = "heatmap!", subtitle = "freq + shift")
            vals = Float64[]
            for col in 0:11
                for row in 0:19
                    x = Float64(row) / 20.0 * 6.28318
                    y = Float64(col) / 12.0 * 6.28318
                    push!(vals, sin(x * f + phase) * cos(y * f))
                end
            end
            heatmap!(ax_hm, 20, 12, vals)

            WM.render!(fig, WM.WasmCtx())
        end,
    )

    return Div(
        Canvas(:width => 1000, :height => 560),
        Button(:on_click => () -> set_freq(freq() + Int64(1)), "freq +"),
        Button(:on_click => () -> set_n_pts(n_pts() + Int64(4)), "points +"),
        Button(:on_click => () -> set_shift(shift() + Int64(1)), "shift +"),
    )
end""",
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
    create_effect(
        () -> js(
            "console.log('count:', \\\$1, 'doubled:', \\\$2)",
            count(),
            doubled(),
        ),
    )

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

    return Button(
        :on_click =>
            () -> begin
                set_dark(1 - is_dark())
                js("document.documentElement.classList.toggle('dark')")
                js(
                    "localStorage.setItem('therapy-theme', document.documentElement.classList.contains('dark') ? 'dark' : 'light')",
                )
            end,
        "Toggle",
    )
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

    visible_items = create_memo(
        () -> begin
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
        end,
    )

    return Div(
        Input(:type => "text", :on_input => set_query),
        For(visible_items) do item
            Div(item)
        end,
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

    visible = create_memo(
        () -> begin
            n = remaining()
            result = String[]
            for i in 1:min(n, length(items_data))
                push!(result, items_data[i])
            end
            result
        end,
    )

    return Div(
        Span(remaining, " / \$(length(items_data))"),
        For(visible) do item
            Div(Span(item))
        end,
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
    create_effect(
        () -> js("console.log('create_effect: count is', \\\$1)", count()),
    )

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
    create_effect(
        () -> js(
            "console.log('effect: a=', \\\$1, 'b=', \\\$2)",
            a(),
            b(),
        ),
    )

    return Div(
        P("a=", Span(a), "  b=", Span(b)),
        Button(
            :on_click =>
                () -> begin
                    set_a(a() + 1)
                    set_b(b() + 10)
                end,
            "Increment both",
        ),
        Button(
            :on_click =>
                () -> begin
                    set_a(0)
                    set_b(0)
                end,
            "Reset",
        ),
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
    count, set_count = create_signal(0)       # Int64   -> i64
    active, set_active = create_signal(false) # Bool    -> i32
    temp, set_temp = create_signal(98.6)      # Float64 -> f64
    name, set_name = create_signal("")        # String  -> WasmGC ref

    create_effect(
        () -> js(
            "console.log('signals:', \\\$1, \\\$2, \\\$3, \\\$4)",
            count(),
            active(),
            temp(),
            name(),
        ),
    )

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
    names = ["Alice", "Bob", "Carol", "Dave", "Eve", "Frank"]
    ages = ["28", "35", "42", "23", "31", "45"]
    scores = ["95.2", "87.1", "91.8", "78.4", "93.6", "82.3"]
    cities = ["Portland", "Austin", "Denver", "Seattle", "Boston", "Chicago"]
    return DataExplorer(
        col_names = names,
        col_ages = ages,
        col_scores = scores,
        col_cities = cities,
    )
end

# Tier 2: @island sorts and paginates indices inside WasmGC
@island function DataExplorer(;
    col_names::Vector{String} = String[],
    col_ages::Vector{String} = String[],
    col_scores::Vector{String} = String[],
    col_cities::Vector{String} = String[],
)
    visible_count, set_visible_count = create_signal(10)
    sort_col, set_sort_col = create_signal(0)

    visible_indices = create_memo(
        () -> begin
            c = sort_col()
            n = visible_count()
            indices = Int64[Int64(i) for i in 1:length(col_names)]
            col = c == 2 || c == -2 ?
                col_ages :
                c == 3 || c == -3 ? col_scores : c == 4 || c == -4 ? col_cities : col_names
            if c != 0
                for ii in 2:length(indices)
                    key_idx = indices[ii]
                    jj = ii - 1
                    while jj >= 1
                        ordered = c > 0 ?
                            isless(col[indices[jj]], col[key_idx]) :
                            isless(col[key_idx], col[indices[jj]])
                        ordered && break
                        indices[jj + 1] = indices[jj]
                        jj -= 1
                    end
                    indices[jj + 1] = key_idx
                end
            end
            indices[1:min(n, length(indices))]
        end,
    )

    toggle_sort(col_id::Int) = set_sort_col(sort_col() == col_id ? -col_id : col_id)

    return Div(Table(
        Thead(Tr(
            Th(:on_click => () -> toggle_sort(1), "Name"),
            Th(:on_click => () -> toggle_sort(2), "Age"),
            Th(:on_click => () -> toggle_sort(3), "Score"),
            Th(:on_click => () -> toggle_sort(4), "City"),
        )),
        Tbody(
            For(visible_indices) do idx
                Tr(
                    Td(col_names[idx]),
                    Td(col_ages[idx]),
                    Td(col_scores[idx]),
                    Td(col_cities[idx]),
                )
            end,
        ),
    ))
end""",
            ),
        ),
    )
end
