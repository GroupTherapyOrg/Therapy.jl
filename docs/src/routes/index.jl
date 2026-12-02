let PILLARS = [
    (
        index = "01",
        title = "Fine-Grained Signals",
        summary = "SolidJS-style reactive primitives (create_signal, create_memo, create_effect) update only the exact DOM nodes that depend on changed state. No virtual DOM, no diffing.",
        badge = "SolidJS model",
        href = "/api/#signals",
    ),
    (
        index = "02",
        title = "WasmTarget v0.6 (WasmGC)",
        summary = "Compile @island handlers, memos, and effects directly from Julia 1.12 or 1.13 into compact WasmGC modules supporting Int64, Bool, Float64, String, and Vector values.",
        badge = "Leptos-inspired",
        href = "/getting-started/#interactivity",
    ),
    (
        index = "03",
        title = "Islands & View Transitions",
        summary = "Ship static HTML by default and hydrate only interactive @island boundaries. Internal navigation swaps #page-content with document.startViewTransition() and preserves header state.",
        badge = "Astro architecture",
        href = "/getting-started/#view-transitions",
    ),
    (
        index = "04",
        title = "Full-Stack Julia Ergonomics",
        summary = "Render SSR pages with any Julia package, pair them with file-based routing, Oxygen-style middleware, JSON API routes, WebSockets, and surgical hot module replacement.",
        badge = "SSR + dev server",
        href = "/api/#middleware",
    ),
],
    COUNTER_SNIPPET = """using Therapy

@island function InteractiveCounter(; initial::Int = 0)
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
end"""
    () -> begin
        Div(
            :class => "space-y-24 sm:space-y-28",
            # Hero over subtle Julia Green + Julia Blue ambient glow
            Div(
                :class => "relative",
                Div(:class => "tv-glow"),
                Div(
                    :class => "relative z-10 max-w-3xl space-y-7 pt-4 sm:pt-10",
                    P(
                        :class => "tv-eyebrow",
                        "Signals · WasmGC · Islands · View Transitions",
                    ),
                    H1(
                        :class => "tv-display text-5xl sm:text-6xl lg:text-7xl",
                        "Reactive Web Apps in ",
                        Span(:class => "tv-accent", "Pure Julia"),
                    ),
                    P(
                        :class => "tv-body text-lg sm:text-xl max-w-2xl",
                        "Build fast, interactive web applications with fine-grained signals originated by ",
                        A(
                            :href => "https://solidjs.com",
                            :target => "_blank",
                            :class => "tv-link",
                            "SolidJS",
                        ),
                        ", compiled directly to WebAssembly GC via ",
                        A(
                            :href => "https://github.com/GroupTherapyOrg/WasmTarget.jl",
                            :target => "_blank",
                            :class => "tv-link",
                            "WasmTarget.jl",
                        ),
                        " following ",
                        A(
                            :href => "https://leptos.dev",
                            :target => "_blank",
                            :class => "tv-link",
                            "Leptos",
                        ),
                        ", with ",
                        A(
                            :href => "https://astro.build",
                            :target => "_blank",
                            :class => "tv-link",
                            "Astro",
                        ),
                        "-style islands and smooth view transitions.",
                    ),
                    Div(
                        :class => "flex flex-wrap gap-3 pt-1",
                        A(
                            :href => docs_href("/getting-started/"),
                            :class => "tv-pill tv-pill-accent",
                            "Get Started",
                        ),
                        A(
                            :href => docs_href("/examples/"),
                            :class => "tv-pill",
                            "Live Examples",
                        ),
                        A(
                            :href => docs_href("/api/"),
                            :class => "tv-pill",
                            "API Reference",
                        ),
                        A(
                            :href => "https://github.com/GroupTherapyOrg/Therapy.jl",
                            :target => "_blank",
                            :class => "tv-pill",
                            "GitHub",
                        ),
                    ),
                ),
            ),
            # Hero Live @island Spotlight: interactive counter + exact source side by side
            Div(
                :class => "relative z-10 tv-tile tv-enter p-6 sm:p-8 space-y-6",
                Div(
                    :class => "flex flex-wrap items-center justify-between gap-3",
                    Div(
                        :class => "space-y-1",
                        Span(:class => "tv-badge", "live @island · WasmGC"),
                        H2(
                            :class => "tv-title text-2xl sm:text-3xl pt-2",
                            "Write Julia. Ship Compact WebAssembly.",
                        ),
                    ),
                    P(
                        :class => "text-xs tv-muted max-w-sm",
                        "Click the buttons below and open your console (F12) to watch ",
                        Code(:class => "tv-code", "create_effect"),
                        " stream live updates from WasmGC.",
                    ),
                ),
                Div(
                    :class => "grid grid-cols-1 lg:grid-cols-12 gap-6 items-center",
                    Div(
                        :class =>
                            "lg:col-span-5 tv-stage p-8 sm:p-10 flex flex-col items-center justify-center min-h-[15rem]",
                        InteractiveCounter(initial = 0),
                    ),
                    Div(
                        :class => "lg:col-span-7 min-w-0",
                        CodeBlock(COUNTER_SNIPPET; lang = "julia"),
                    ),
                ),
            ),
            # Architecture Pillars (2x2 elevated tiles)
            Div(
                :class => "space-y-10",
                Div(
                    :class => "max-w-2xl space-y-3",
                    H2(:class => "tv-title text-3xl sm:text-4xl", "Architecture"),
                    P(
                        :class => "tv-body text-lg",
                        "Static HTML by default, fine-grained WasmGC islands where you ask for them, and Julia 1.12 or 1.13 end to end.",
                    ),
                ),
                Div(
                    :class => "grid grid-cols-1 md:grid-cols-2 gap-5 sm:gap-6",
                    [
                        A(
                            :href => docs_href(p.href),
                            :class =>
                                "tv-tile tv-enter p-6 sm:p-7 flex flex-col justify-between gap-5",
                            :style => "animation-delay:$(70 * (k - 1))ms",
                            Div(
                                :class => "space-y-3",
                                Div(
                                    :class => "flex items-center justify-between gap-3",
                                    Span(
                                        :class =>
                                            "text-sm font-mono font-semibold tv-accent",
                                        p.index,
                                    ),
                                    Span(:class => "tv-badge tv-badge-secondary", p.badge),
                                ),
                                H3(:class => "tv-title text-2xl", p.title),
                                P(:class => "tv-body text-[15px]", p.summary),
                            ),
                            Div(:class => "tv-tile-more text-sm font-medium", "Explore →"),
                        )
                        for (k, p) in enumerate(PILLARS)
                    ]...,
                ),
            ),
            # Second Live WasmGC Playground Row on the Homepage
            Div(
                :class => "space-y-10",
                Div(
                    :class => "flex flex-wrap items-end justify-between gap-4",
                    Div(
                        :class => "max-w-2xl space-y-3",
                        H2(
                            :class => "tv-title text-3xl sm:text-4xl",
                            "Experience Live WasmGC Islands",
                        ),
                        P(
                            :class => "tv-body text-lg",
                            "Every control below runs compiled Julia inside an independent WebAssembly module. No server round-trip, no JavaScript framework.",
                        ),
                    ),
                    A(
                        :href => docs_href("/examples/"),
                        :class => "tv-pill",
                        "All 12 Live Examples →",
                    ),
                ),
                Div(
                    :class => "grid grid-cols-1 lg:grid-cols-2 gap-6",
                    Div(
                        :class => "tv-tile p-6 sm:p-7 flex flex-col justify-between gap-6",
                        Div(
                            :class => "space-y-2",
                            Div(
                                :class => "flex items-center justify-between gap-3",
                                H3(:class => "tv-title text-xl", "Reactive Notebook Cells"),
                                Span(:class => "tv-badge", "slider + memos + Show"),
                            ),
                            P(
                                :class => "tv-body text-sm",
                                "Drag the slider to recompute both series memos in WebAssembly, or toggle the code blocks with ",
                                Code(:class => "tv-code", "Show()"),
                                ".",
                            ),
                        ),
                        Div(:class => "tv-stage p-5", NotebookDemo(n_init = 12)),
                    ),
                    Div(
                        :class => "tv-tile p-6 sm:p-7 flex flex-col justify-between gap-6",
                        Div(
                            :class => "space-y-2",
                            Div(
                                :class => "flex items-center justify-between gap-3",
                                H3(:class => "tv-title text-xl", "Typed WasmGC Signals"),
                                Span(
                                    :class => "tv-badge tv-badge-secondary",
                                    "Int64 · Bool · Float64 · String",
                                ),
                            ),
                            P(
                                :class => "tv-body text-sm",
                                "Four Julia signal types compiled to their native WebAssembly representations, all tracked by a single ",
                                Code(:class => "tv-code", "create_effect"),
                                ".",
                            ),
                        ),
                        Div(:class => "tv-stage p-5", SignalTypesDemo()),
                    ),
                ),
            ),
        )
    end
end
