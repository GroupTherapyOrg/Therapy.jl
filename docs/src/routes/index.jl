let PILLARS = [
    (
        index = "01",
        title = "Fine-Grained Signals",
        summary = "SolidJS-style reactive primitives (create_signal, create_memo, create_effect) update only the exact DOM nodes that depend on changed state. No virtual DOM, no diffing.",
        href = "/api/#signals",
    ),
    (
        index = "02",
        title = "WasmTarget.jl (WasmGC)",
        summary = "Compile @island handlers, memos, and effects directly from pure Julia into compact WebAssembly (WasmGC) modules supporting Int64, Bool, Float64, String, and Vector values.",
        href = "/getting-started/#interactivity",
    ),
    (
        index = "03",
        title = "Islands & View Transitions",
        summary = "Send static HTML immediately and wire up only interactive @island controls in the background with WebAssembly. Page links swap #page-content using View Transitions while keeping header state intact.",
        href = "/getting-started/#view-transitions",
    ),
    (
        index = "04",
        title = "Full-Stack Julia Ergonomics",
        summary = "Render SSR pages with any Julia package, paired with file-based routing, Oxygen-style middleware, JSON API routes, WebSockets, and surgical hot module replacement.",
        href = "/api/#middleware",
    ),
],
    COUNTER_SNIPPET = """@island function InteractiveCounter(; initial::Int = 0)
    count, set_count = create_signal(initial)
    doubled = create_memo(() -> count() * 2)

    return Div(
        Button(:on_click => () -> set_count(count() - 1), "-"),
        Span(count),
        Button(:on_click => () -> set_count(count() + 1), "+"),
        Span("doubled ", Span(doubled)),
    )
end"""
    () -> begin
        Div(
            :class => "space-y-20 sm:space-y-24",
            # Airy editorial hero (warm paper, crisp ink, zero clutter)
            Section(
                :class => "max-w-3xl space-y-6 pt-4 sm:pt-8",
                P(
                    :class => "tv-eyebrow",
                    "Pure Julia · Fine-Grained Signals · WasmGC · Islands",
                ),
                H1(
                    :class => "tv-display text-5xl sm:text-6xl lg:text-[4.25rem]",
                    "Reactive Web Apps in ",
                    Span(:class => "tv-accent", "Pure Julia"),
                ),
                P(
                    :class => "tv-lede max-w-2xl",
                    "Pre-render fast HTML by default and add fine-grained ",
                    A(
                        :href => "https://solidjs.com",
                        :target => "_blank",
                        :class => "tv-link",
                        "SolidJS",
                    ),
                    "-style reactive ",
                    Code(:class => "tv-code", "@island"),
                    " components compiled directly to WebAssembly GC via ",
                    A(
                        :href => "https://github.com/GroupTherapyOrg/WasmTarget.jl",
                        :target => "_blank",
                        :class => "tv-link",
                        "WasmTarget.jl",
                    ),
                    ", with ",
                    A(
                        :href => "https://astro.build",
                        :target => "_blank",
                        :class => "tv-link",
                        "Astro",
                    ),
                    "-style view transitions, native ",
                    A(
                        :href => docs_href("/notebooks/"),
                        :class => "tv-link",
                        "Snapshot.jl",
                    ),
                    " Pluto notebook components, and reactive ",
                    A(
                        :href => "https://grouptherapyorg.github.io/Recollect.jl/",
                        :target => "_blank",
                        :class => "tv-link",
                        "Recollect.jl",
                    ),
                    " databases.",
                ),
                Div(
                    :class => "flex flex-wrap items-center gap-3 pt-2",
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
                        :href => docs_href("/notebooks/"),
                        :class => "tv-pill",
                        "Pluto Notebooks",
                    ),
                    A(:href => docs_href("/api/"), :class => "tv-pill", "API Reference"),
                ),
            ),
            # Signature Interactive Spotlight: ONE clean stage beside its 10-line source
            Section(
                :class => "tv-divider pt-14 sm:pt-16 space-y-8",
                Div(
                    :class => "space-y-2.5",
                    Span(:class => "tv-badge", "live @island · WasmGC"),
                    H2(
                        :class => "tv-title text-2xl sm:text-3xl",
                        "Write Julia. Ship Compact WebAssembly.",
                    ),
                ),
                Div(
                    :class => "grid grid-cols-1 lg:grid-cols-12 gap-6 items-stretch",
                    Div(
                        :class =>
                            "lg:col-span-5 tv-stage px-6 py-6 flex flex-col items-center justify-center min-h-[11.5rem]",
                        InteractiveCounter(initial = 0),
                    ),
                    Div(
                        :class => "lg:col-span-7 min-w-0 flex flex-col justify-center",
                        CodeBlock(COUNTER_SNIPPET; lang = "julia"),
                    ),
                ),
            ),
            # Flat hairline-divided architecture pillars (no nested cards)
            Section(
                :class => "tv-divider pt-14 sm:pt-16 space-y-10",
                Div(
                    :class => "max-w-2xl space-y-2.5",
                    H2(:class => "tv-title text-2xl sm:text-3xl", "Architecture"),
                    P(
                        :class => "tv-body text-base",
                        "Pre-rendered HTML by default, compiled WasmGC islands for client interactivity, and full-stack Julia end to end.",
                    ),
                ),
                Div(
                    :class => "grid grid-cols-1 md:grid-cols-2 gap-x-12 gap-y-10",
                    [
                        A(
                            :href => docs_href(p.href),
                            :class =>
                                "group block border-t border-[var(--hairline)] pt-5 space-y-2.5 no-underline",
                            Div(
                                :class => "flex items-center justify-between gap-3",
                                Span(
                                    :class => "text-xs font-mono font-medium tv-muted",
                                    p.index,
                                ),
                                Span(
                                    :class =>
                                        "text-xs font-mono tv-muted group-hover:text-[var(--text)] transition-colors",
                                    "Explore →",
                                ),
                            ),
                            H3(
                                :class =>
                                    "tv-title text-xl group-hover:text-[var(--accent)] transition-colors",
                                p.title,
                            ),
                            P(:class => "tv-body text-[15px]", p.summary),
                        )
                        for p in PILLARS
                    ]...,
                ),
            ),
            # Quiet link to the full examples gallery
            Section(
                :class =>
                    "tv-divider pt-10 flex flex-wrap items-center justify-between gap-4",
                Div(
                    :class => "space-y-1",
                    P(
                        :class => "tv-title text-lg",
                        "Explore all live WasmGC islands and build-time WasmMakie plots",
                    ),
                    P(
                        :class => "text-sm tv-muted",
                        "Typed signals, keyed lists, sortable tables, reactive controls, and interactive canvas plots.",
                    ),
                ),
                A(
                    :href => docs_href("/examples/"),
                    :class => "tv-pill",
                    "Browse Examples →",
                ),
            ),
        )
    end
end
