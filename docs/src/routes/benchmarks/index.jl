let BENCH_TOGGLE_JS = """<script data-therapy-rerun>(function(){
  var btnFrame = document.getElementById('bench-mode-frame');
  var btnCpu = document.getElementById('bench-mode-cpu');
  var panelFrame = document.getElementById('bench-panel-frame');
  var panelCpu = document.getElementById('bench-panel-cpu');
  var barsFrame = document.getElementById('bench-bars-frame');
  var barsCpu = document.getElementById('bench-bars-cpu');
  if (!btnFrame || !btnCpu || btnFrame.dataset.bound) return;
  btnFrame.dataset.bound = '1';
  function setMode(mode) {
    var isFrame = mode === 'frame';
    if (panelFrame) panelFrame.style.display = isFrame ? '' : 'none';
    if (panelCpu) panelCpu.style.display = isFrame ? 'none' : '';
    if (barsFrame) barsFrame.style.display = isFrame ? '' : 'none';
    if (barsCpu) barsCpu.style.display = isFrame ? 'none' : '';
    btnFrame.classList.toggle('tv-pill-on', isFrame);
    btnCpu.classList.toggle('tv-pill-on', !isFrame);
    btnFrame.setAttribute('aria-pressed', isFrame ? 'true' : 'false');
    btnCpu.setAttribute('aria-pressed', isFrame ? 'false' : 'true');
  }
  btnFrame.addEventListener('click', function(){ setMode('frame'); });
  btnCpu.addEventListener('click', function(){ setMode('cpu'); });
})();</script>"""
    () -> begin
        sec_cls = "tv-divider pt-12 space-y-5"
        h2_cls = "tv-title text-2xl sm:text-3xl scroll-mt-24"
        p(args...) = P(:class => "tv-body text-[15.5px]", args...)
        c(s) = Code(:class => "tv-code", s)

        sections = [
            ("overview", "Overview"),
            ("keyed-reactivity", "Keyed Table Speed"),
            ("ssr-islands", "Page Size & Startup"),
            ("stress-tests", "Adversarial Stress Tests"),
            ("trade-offs", "Where Others Beat Therapy"),
            ("reproduce", "Reproduce From Scratch"),
        ]

        gh_base = "https://github.com/GroupTherapyOrg/Therapy.jl/blob/main"

        # Continuous krausest-style hue mapping:
        # 1.00x fastest -> 145 (emerald green)
        # 1.40x         -> 44  (warm amber)
        # 2.50x+ slower -> 6   (soft coral red)
        heat_hue(ratio::Float64)::Int = begin
            r = max(1.0, ratio)
            if r <= 1.4
                t = (r - 1.0) / 0.4
                return round(Int, 145.0 - 101.0 * t)
            elseif r <= 2.5
                t = (r - 1.4) / 1.1
                return round(Int, 44.0 - 38.0 * t)
            else
                return 6
            end
        end

        fmt1(x::Float64) = string(round(x; digits = 1))
        fmt2(x::Float64) = begin
            s = string(round(x; digits = 2))
            parts = split(s, '.')
            length(parts) == 1 ? s * ".00" : parts[1] * "." * rpad(parts[2], 2, '0')
        end

        metric_card(eyebrow, value, sub) = Div(
            :class => "tv-stage p-5 space-y-1.5",
            P(:class => "tv-eyebrow", eyebrow),
            P(:class => "tv-display text-3xl sm:text-4xl", value),
            P(:class => "text-xs tv-muted leading-relaxed m-0", sub),
        )

        # Render a krausest-style continuous heatmap cell: exact ms +/- IQR + relative multiplier
        heat_cell(val::Float64, iqr::Float64, best::Float64; digits::Int = 1) = begin
            ratio = val / best
            h = heat_hue(ratio)
            vstr = digits == 2 ? fmt2(val) : fmt1(val)
            istr = digits == 2 ? fmt2(iqr) : fmt1(iqr)
            Td(
                :class => "tv-heat-cell",
                :style => "--h:$(h)",
                Span(
                    :class => "tv-heat-val",
                    vstr,
                    Span(:class => "tv-heat-iqr", " ±", istr),
                ),
                Span(:class => "tv-heat-ratio", "($(fmt2(ratio))x)"),
            )
        end

        # Render a continuous heatmap cell for single summary numbers (GeoMean, KB, ms)
        heat_ratio_cell(label::String, ratio::Float64; show_ratio::Bool = true) = begin
            h = heat_hue(ratio)
            Td(
                :class => "tv-heat-cell",
                :style => "--h:$(h)",
                Span(:class => "tv-heat-val", label),
                show_ratio ? Span(:class => "tv-heat-ratio", "($(fmt2(ratio))x)") : "",
            )
        end

        # Crisp horizontal bar chart card (sorted fastest -> slowest)
        render_bar_block(
            id::String,
            title::String,
            subtitle::String,
            items;
            hidden::Bool = false,
        ) = begin
            max_val = maximum(it.bar_val for it in items)
            Div(
                :id => id,
                :style => hidden ? "display:none" : "",
                :class => "tv-stage p-5 space-y-3",
                Div(
                    :class => "flex flex-wrap items-baseline justify-between gap-2",
                    P(:class => "text-sm font-semibold text-[var(--text)] m-0", title),
                    P(:class => "text-xs tv-muted m-0", subtitle),
                ),
                Div(
                    :class => "space-y-2.5",
                    [
                        begin
                            pct = max(4.0, round(100.0 * it.bar_val / max_val; digits = 1))
                            h = heat_hue(it.ratio)
                            Div(
                                :class =>
                                    "grid grid-cols-1 sm:grid-cols-12 items-center gap-1.5 sm:gap-3",
                                Div(
                                    :class =>
                                        it.is_therapy ?
                                            "sm:col-span-4 text-xs font-semibold text-[var(--text)] flex items-center gap-1.5" :
                                            "sm:col-span-4 text-xs tv-body",
                                    it.label,
                                    it.is_therapy ?
                                        Span(
                                            :class =>
                                                "inline-block w-1.5 h-1.5 rounded-full bg-[var(--accent)] shrink-0",
                                        ) :
                                        "",
                                ),
                                Div(
                                    :class => "sm:col-span-6",
                                    Div(
                                        :class => "tv-bar-track",
                                        Div(
                                            :class =>
                                                it.is_therapy ?
                                                    "tv-bar-fill tv-bar-fill-therapy" :
                                                    "tv-bar-fill",
                                            :style => "width:$(pct)%;--h:$(h)",
                                        ),
                                    ),
                                ),
                                Div(
                                    :class =>
                                        it.is_therapy ?
                                            "sm:col-span-2 text-right text-xs font-mono font-semibold text-[var(--text)] tabular-nums" :
                                            "sm:col-span-2 text-right text-xs font-mono tv-muted tabular-nums",
                                    it.display,
                                ),
                            )
                        end
                        for it in items
                    ]...,
                ),
            )
        end

        # ── Dataset 1a: Total Frame Duration (click -> final paint, ms, median +/- IQR, n = 15)
        # Sorted fastest -> slowest by Geometric Mean
        frame_fws = [
            (
                name = "vanillajs",
                sub = "Hand-written JS",
                ops = [
                    (20.5, 0.5),
                    (22.8, 0.7),
                    (6.8, 0.8),
                    (5.8, 0.6),
                    (7.1, 0.4),
                    (6.9, 0.9),
                    (221.4, 9.3),
                    (25.1, 2.3),
                    (6.2, 0.2),
                ],
                geomean = 1.06,
                heap = "1.98 / 3.35 / 1.81",
                heap10k = 3.35,
                transfer = "2.96 KB",
                is_therapy = false,
            ),
            (
                name = "Therapy.jl v0.4",
                sub = "Per-row · -Os",
                ops = [
                    (21.8, 1.3),
                    (24.2, 2.5),
                    (6.8, 0.5),
                    (5.5, 0.5),
                    (7.2, 0.2),
                    (6.7, 1.1),
                    (228.4, 11.4),
                    (23.9, 2.6),
                    (6.1, 0.3),
                ],
                geomean = 1.06,
                heap = "2.04 / 3.51 / 2.08",
                heap10k = 3.51,
                transfer = "11.09 KB",
                is_therapy = true,
            ),
            (
                name = "Therapy.jl v0.4",
                sub = "Batched · -O3",
                ops = [
                    (21.5, 0.8),
                    (23.4, 1.5),
                    (6.5, 0.8),
                    (5.5, 0.8),
                    (6.9, 0.5),
                    (6.8, 1.1),
                    (234.0, 13.1),
                    (25.7, 2.3),
                    (5.9, 0.6),
                ],
                geomean = 1.06,
                heap = "2.05 / 3.88 / 2.08",
                heap10k = 3.88,
                transfer = "11.69 KB",
                is_therapy = true,
            ),
            (
                name = "SolidJS 1.9",
                sub = "Fine-grained JS",
                ops = [
                    (21.2, 0.3),
                    (24.3, 0.4),
                    (7.0, 0.2),
                    (5.3, 0.6),
                    (7.2, 0.8),
                    (6.7, 1.1),
                    (246.2, 9.0),
                    (26.3, 0.5),
                    (5.8, 0.3),
                ],
                geomean = 1.07,
                heap = "2.80 / 10.89 / 1.92",
                heap10k = 10.89,
                transfer = "4.88 KB",
                is_therapy = false,
            ),
            (
                name = "Therapy.jl v0.4",
                sub = "Batched · -Os",
                ops = [
                    (20.9, 0.4),
                    (23.4, 0.4),
                    (6.8, 0.3),
                    (5.6, 0.4),
                    (7.3, 0.3),
                    (7.5, 1.3),
                    (230.5, 13.6),
                    (26.4, 2.5),
                    (6.2, 0.2),
                ],
                geomean = 1.09,
                heap = "2.05 / 3.88 / 2.08",
                heap10k = 3.88,
                transfer = "11.64 KB",
                is_therapy = true,
            ),
            (
                name = "Svelte 5.42",
                sub = "Compiled JS",
                ops = [
                    (23.1, 0.6),
                    (26.8, 0.4),
                    (6.7, 0.3),
                    (5.6, 0.6),
                    (7.3, 0.3),
                    (6.5, 0.9),
                    (243.0, 11.6),
                    (27.8, 2.1),
                    (5.2, 1.0),
                ],
                geomean = 1.09,
                heap = "2.97 / 11.23 / 2.08",
                heap10k = 11.23,
                transfer = "10.62 KB",
                is_therapy = false,
            ),
            (
                name = "Leptos 0.7",
                sub = "Rust -> Wasm",
                ops = [
                    (25.7, 0.3),
                    (31.9, 1.9),
                    (6.7, 0.5),
                    (5.1, 0.7),
                    (7.2, 0.1),
                    (6.2, 0.6),
                    (280.5, 12.5),
                    (29.7, 1.8),
                    (6.1, 0.4),
                ],
                geomean = 1.15,
                heap = "2.64 / 8.83* / 3.93",
                heap10k = 8.83,
                transfer = "62.74 KB",
                is_therapy = false,
            ),
            (
                name = "Vue 3.5",
                sub = "Virtual DOM JS",
                ops = [
                    (26.9, 1.3),
                    (29.5, 1.7),
                    (6.7, 0.4),
                    (5.4, 0.3),
                    (7.3, 0.7),
                    (6.6, 0.2),
                    (282.6, 8.2),
                    (30.7, 1.4),
                    (5.8, 0.5),
                ],
                geomean = 1.16,
                heap = "3.97 / 19.71 / 2.25",
                heap10k = 19.71,
                transfer = "25.54 KB",
                is_therapy = false,
            ),
            (
                name = "React 19",
                sub = "Virtual DOM JS",
                ops = [
                    (27.6, 1.4),
                    (32.6, 2.4),
                    (6.9, 0.7),
                    (5.5, 0.5),
                    (22.8, 0.4),
                    (6.7, 0.6),
                    (458.6, 17.2),
                    (32.1, 1.8),
                    (6.0, 0.8),
                ],
                geomean = 1.43,
                heap = "4.38 / 21.54 / 4.95",
                heap10k = 21.54,
                transfer = "59.89 KB",
                is_therapy = false,
            ),
        ]

        # ── Dataset 1b: Script / Wasm CPU Only (ms, excluding browser paint time, n = 15)
        # Sorted fastest -> slowest by Script Geometric Mean
        cpu_fws = [
            (
                name = "Therapy.jl v0.4",
                sub = "Batched · -Os",
                ops = [
                    (1.58, 0.02),
                    (3.4, 0.22),
                    (0.15, 0.02),
                    (0.05, 0.0),
                    (0.09, 0.01),
                    (0.1, 0.01),
                    (15.71, 0.48),
                    (1.51, 0.04),
                    (1.96, 0.14),
                ],
                geomean = 1.06,
                is_therapy = true,
            ),
            (
                name = "Therapy.jl v0.4",
                sub = "Per-row · -Os",
                ops = [
                    (1.62, 0.05),
                    (3.65, 0.12),
                    (0.15, 0.03),
                    (0.05, 0.0),
                    (0.09, 0.0),
                    (0.1, 0.01),
                    (15.85, 0.32),
                    (1.57, 0.04),
                    (1.99, 0.26),
                ],
                geomean = 1.08,
                is_therapy = true,
            ),
            (
                name = "Therapy.jl v0.4",
                sub = "Batched · -O3",
                ops = [
                    (1.54, 0.07),
                    (3.35, 0.26),
                    (0.16, 0.01),
                    (0.05, 0.01),
                    (0.09, 0.01),
                    (0.11, 0.01),
                    (15.31, 0.7),
                    (1.53, 0.06),
                    (2.17, 0.32),
                ],
                geomean = 1.08,
                is_therapy = true,
            ),
            (
                name = "vanillajs",
                sub = "Hand-written JS",
                ops = [
                    (1.55, 0.04),
                    (3.24, 0.18),
                    (0.15, 0.01),
                    (0.07, 0.01),
                    (0.06, 0.0),
                    (0.13, 0.01),
                    (15.88, 0.5),
                    (1.63, 0.05),
                    (2.01, 0.16),
                ],
                geomean = 1.09,
                is_therapy = false,
            ),
            (
                name = "SolidJS 1.9",
                sub = "Fine-grained JS",
                ops = [
                    (2.37, 0.05),
                    (4.91, 0.19),
                    (0.23, 0.01),
                    (0.17, 0.01),
                    (0.28, 0.04),
                    (0.18, 0.01),
                    (23.1, 0.86),
                    (2.76, 0.1),
                    (2.36, 0.15),
                ],
                geomean = 1.91,
                is_therapy = false,
            ),
            (
                name = "Svelte 5.42",
                sub = "Compiled JS",
                ops = [
                    (2.9, 0.06),
                    (5.99, 0.21),
                    (0.32, 0.01),
                    (0.43, 0.04),
                    (0.33, 0.02),
                    (0.28, 0.02),
                    (26.31, 0.68),
                    (3.21, 0.19),
                    (2.45, 0.11),
                ],
                geomean = 2.55,
                is_therapy = false,
            ),
            (
                name = "Leptos 0.7",
                sub = "Rust -> Wasm",
                ops = [
                    (5.53, 0.14),
                    (11.12, 0.94),
                    (0.27, 0.02),
                    (0.14, 0.02),
                    (0.13, 0.01),
                    (0.19, 0.01),
                    (55.4, 2.63),
                    (6.42, 0.1),
                    (3.46, 0.26),
                ],
                geomean = 2.67,
                is_therapy = false,
            ),
            (
                name = "Vue 3.5",
                sub = "Virtual DOM JS",
                ops = [
                    (6.49, 0.22),
                    (8.23, 0.42),
                    (0.55, 0.03),
                    (0.3, 0.01),
                    (0.37, 0.04),
                    (1.1, 0.03),
                    (48.7, 1.5),
                    (5.25, 0.24),
                    (3.23, 0.11),
                ],
                geomean = 4.05,
                is_therapy = false,
            ),
            (
                name = "React 19",
                sub = "Virtual DOM JS",
                ops = [
                    (7.46, 0.3),
                    (12.01, 1.1),
                    (0.94, 0.06),
                    (0.51, 0.02),
                    (4.54, 0.22),
                    (0.55, 0.01),
                    (225.7, 6.63),
                    (7.6, 0.29),
                    (3.98, 0.64),
                ],
                geomean = 7.46,
                is_therapy = false,
            ),
        ]

        op_labels = [
            ("Create 1,000 rows", "Initial table render"),
            ("Replace 1,000 rows", "Swap all rows for new IDs"),
            ("Update every 10th", "Mutate 100 labels in place"),
            ("Select row", "Highlight 1 clicked row"),
            ("Swap 2 rows", "Move existing <tr> nodes"),
            ("Remove 1 row", "Delete single row"),
            ("Create 10,000 rows", "Large table stress test"),
            ("Append 1,000 rows", "Add rows to end of table"),
            ("Clear all rows", "Empty the table"),
        ]

        frame_mins = [minimum(fw.ops[i][1] for fw in frame_fws) for i in 1:9]
        cpu_mins = [minimum(fw.ops[i][1] for fw in cpu_fws) for i in 1:9]
        frame_min_geo = minimum(fw.geomean for fw in frame_fws)
        cpu_min_geo = minimum(fw.geomean for fw in cpu_fws)
        frame_min_heap = minimum(fw.heap10k for fw in frame_fws)

        frame_bar_items = [
            (
                label = "$(fw.name) ($(fw.sub))",
                bar_val = fw.geomean,
                ratio = fw.geomean / frame_min_geo,
                display = "$(fmt2(fw.geomean))x",
                is_therapy = fw.is_therapy,
            )
            for fw in frame_fws
        ]
        cpu_bar_items = [
            (
                label = "$(fw.name) ($(fw.sub))",
                bar_val = fw.geomean,
                ratio = fw.geomean / cpu_min_geo,
                display = "$(fmt2(fw.geomean))x",
                is_therapy = fw.is_therapy,
            )
            for fw in cpu_fws
        ]

        # SSR + Islands payload bar items (sorted smallest -> largest)
        ssr_bar_items = [
            (
                label = "Therapy.jl v0.4 (external .wasm)",
                bar_val = 2.63,
                ratio = 1.0,
                display = "2.63 KB (1.0x)",
                is_therapy = true,
            ),
            (
                label = "Astro 5 + Preact",
                bar_val = 9.44,
                ratio = 9.44 / 2.63,
                display = "9.44 KB (3.6x)",
                is_therapy = false,
            ),
            (
                label = "Astro 5 + SolidJS",
                bar_val = 10.09,
                ratio = 10.09 / 2.63,
                display = "10.09 KB (3.8x)",
                is_therapy = false,
            ),
            (
                label = "Astro 5 + Svelte 5",
                bar_val = 15.43,
                ratio = 15.43 / 2.63,
                display = "15.43 KB (5.9x)",
                is_therapy = false,
            ),
            (
                label = "Qwik 1.12 (incl. prefetched runtime*)",
                bar_val = 23.87,
                ratio = 23.87 / 2.63,
                display = "23.87 KB (9.1x)",
                is_therapy = false,
            ),
        ]

        PageWithTOC(
            sections,
            Div(
                :class => "max-w-4xl space-y-12",
                # Header
                Div(
                    :id => "overview",
                    :class => "space-y-4 scroll-mt-24",
                    P(
                        :class => "tv-eyebrow",
                        "Benchmarks · Chromium 149 · 15 trials per test",
                    ),
                    H1(
                        :class => "tv-display text-4xl sm:text-5xl",
                        "Benchmarks & Trade-Offs",
                    ),
                    P(
                        :class => "tv-lede max-w-3xl",
                        "Therapy.jl sends static HTML immediately for everything on the page and compiles only interactive ",
                        c("@island"),
                        " widgets from pure Julia to WebAssembly (using WasmGC, the browser's garbage-collected WebAssembly target) so controls wire up in the background. Below are full ",
                        Strong(:class => "text-[var(--text)]", "15-trial"),
                        " measurements alongside unmodified builds of VanillaJS, SolidJS, Svelte, Vue, Leptos, React, Astro, and Qwik, plus the exact workloads where other frameworks beat Therapy.jl today.",
                    ),
                    Div(
                        :class => "grid grid-cols-1 sm:grid-cols-3 gap-4 pt-2",
                        metric_card(
                            "Keyed Table Speed",
                            "1.06x",
                            "Tied with hand-written VanillaJS across 9 table operations while keeping every existing DOM row in place.",
                        ),
                        metric_card(
                            "Page + Island Transfer",
                            "2.63 KB",
                            "Total gzipped download for 40 static HTML sections plus 1 interactive counter (3.6x smaller than Astro + Preact).",
                        ),
                        metric_card(
                            "10,000-Row Browser Memory",
                            "3.51 MB",
                            "Total Chrome V8 heap (both JS and WebAssembly objects): 3.1x smaller than SolidJS and 6.1x smaller than React 19.",
                        ),
                    ),
                ),
                # ── Keyed Table Speed ──
                Section(
                    :class => sec_cls,
                    H2(:id => "keyed-reactivity", :class => h2_cls, "Keyed Table Speed"),
                    p(
                        "How fast can a web framework create, update, highlight, swap, append, and remove rows in a large HTML table? We tested Therapy.jl on Apple Silicon (macOS arm64) against unmodified official ",
                        A(
                            :href => "https://github.com/krausest/js-framework-benchmark",
                            :target => "_blank",
                            :class => "tv-link",
                            "krausest/js-framework-benchmark",
                        ),
                        " builds of VanillaJS, SolidJS 1.9.3, Svelte 5.42.1, Vue 3.5.39, Leptos 0.7.0, and React 19.0.0 on the exact same Chromium 149 browser. Using Chrome DevTools Protocol traces, ",
                        Strong(:class => "text-[var(--text)]", "Total Frame"),
                        " measures the full time from button click to final pixels painted on screen, while ",
                        Strong(:class => "text-[var(--text)]", "Script / Wasm CPU"),
                        " isolates only the framework's own JavaScript or WebAssembly execution time. Every cell shows the median plus/minus interquartile range (middle 50% spread across 15 fresh browser tabs) and its multiplier relative to the fastest framework in that row (",
                        c("1.00x"),
                        " = fastest; lower is better).",
                    ),
                    # Controls + 3-stop continuous heatmap legend
                    Div(
                        :class => "flex flex-wrap items-center justify-between gap-3 pt-1",
                        Div(
                            :class => "flex flex-wrap items-center gap-2",
                            Button(
                                :id => "bench-mode-frame",
                                :type => "button",
                                Symbol("aria-pressed") => "true",
                                :class => "tv-pill tv-pill-sm tv-pill-on",
                                "Total Frame (click to paint)",
                            ),
                            Button(
                                :id => "bench-mode-cpu",
                                :type => "button",
                                Symbol("aria-pressed") => "false",
                                :class => "tv-pill tv-pill-sm",
                                "Script / Wasm CPU only",
                            ),
                        ),
                        Div(
                            :class =>
                                "flex items-center gap-2 text-[11px] font-mono tv-muted",
                            Span("1.0x fastest"),
                            Span(:class => "tv-heat-legend-bar"),
                            Span("1.4x"),
                            Span("·"),
                            Span("2.5x+ slower"),
                        ),
                    ),
                    # Horizontal Bar Summary (switches live with toggle!)
                    render_bar_block(
                        "bench-bars-frame",
                        "Geometric Mean Slowdown: Total Frame (click to paint)",
                        "Lower is faster · 1.00x = fastest across all 9 operations (includes Chrome layout & paint floor)",
                        frame_bar_items;
                        hidden = false,
                    ),
                    render_bar_block(
                        "bench-bars-cpu",
                        "Geometric Mean Slowdown: Script / Wasm CPU Only",
                        "Lower is faster · Isolates pure JS/Wasm framework work (excludes Chrome paint time)",
                        cpu_bar_items;
                        hidden = true,
                    ),
                    # Panel 1: Transposed krausest-style Continuous Heatmap (Total Frame)
                    Div(
                        :id => "bench-panel-frame",
                        :class => "tv-table-wrap",
                        Table(
                            :class => "tv-table tv-bench-table text-xs font-mono",
                            Thead(Tr(
                                Th(:class => "tv-op-col font-sans", "Operation (ms)"),
                                [
                                    Th(
                                        :class =>
                                            fw.is_therapy ?
                                                "tv-col-therapy font-sans text-right whitespace-nowrap" :
                                                "font-sans text-right whitespace-nowrap",
                                        Div(:class => "font-semibold", fw.name),
                                        Div(
                                            :class => "text-[10px] font-normal opacity-80",
                                            fw.sub,
                                        ),
                                    )
                                    for fw in frame_fws
                                ]...,
                            )),
                            Tbody(
                                [
                                    Tr(
                                        Td(
                                            :class =>
                                                "tv-op-col font-sans whitespace-nowrap",
                                            Div(
                                                :class =>
                                                    "font-semibold text-[var(--text)]",
                                                op_labels[i][1],
                                            ),
                                            Div(
                                                :class => "text-[10px] tv-muted",
                                                op_labels[i][2],
                                            ),
                                        ),
                                        [
                                            heat_cell(
                                                fw.ops[i][1],
                                                fw.ops[i][2],
                                                frame_mins[i];
                                                digits = 1,
                                            )
                                            for fw in frame_fws
                                        ]...,
                                    )
                                    for i in 1:9
                                ]...,
                                # GeoMean Summary Row
                                Tr(
                                    Td(
                                        :class =>
                                            "tv-op-col font-sans font-semibold text-[var(--text)] whitespace-nowrap",
                                        "Geometric Mean",
                                        Div(
                                            :class => "text-[10px] font-normal tv-muted",
                                            "Overall slowdown",
                                        ),
                                    ),
                                    [
                                        heat_ratio_cell(
                                            "$(fmt2(fw.geomean))x",
                                            fw.geomean / frame_min_geo;
                                            show_ratio = false,
                                        )
                                        for fw in frame_fws
                                    ]...,
                                ),
                                # Heap Row (10k peak colored continuously)
                                Tr(
                                    Td(
                                        :class => "tv-op-col font-sans whitespace-nowrap",
                                        Div(
                                            :class => "font-semibold text-[var(--text)]",
                                            "Memory (MB)",
                                        ),
                                        Div(
                                            :class => "text-[10px] tv-muted",
                                            "1k / 10k / after clear",
                                        ),
                                    ),
                                    [
                                        heat_ratio_cell(
                                            fw.heap,
                                            fw.heap10k / frame_min_heap;
                                            show_ratio = true,
                                        )
                                        for fw in frame_fws
                                    ]...,
                                ),
                                # Transfer Row
                                Tr(
                                    Td(
                                        :class => "tv-op-col font-sans whitespace-nowrap",
                                        Div(
                                            :class => "font-semibold text-[var(--text)]",
                                            "Bundle (gzip)",
                                        ),
                                        Div(
                                            :class => "text-[10px] tv-muted",
                                            "JS + Wasm transfer",
                                        ),
                                    ),
                                    [
                                        Td(
                                            :class =>
                                                "text-right whitespace-nowrap tv-body",
                                            fw.transfer,
                                        )
                                        for fw in frame_fws
                                    ]...,
                                ),
                            ),
                        ),
                    ),
                    # Panel 2: Transposed krausest-style Continuous Heatmap (Script / Wasm CPU Only)
                    Div(
                        :id => "bench-panel-cpu",
                        :style => "display:none",
                        :class => "tv-table-wrap",
                        Table(
                            :class => "tv-table tv-bench-table text-xs font-mono",
                            Thead(Tr(
                                Th(:class => "tv-op-col font-sans", "Operation (CPU ms)"),
                                [
                                    Th(
                                        :class =>
                                            fw.is_therapy ?
                                                "tv-col-therapy font-sans text-right whitespace-nowrap" :
                                                "font-sans text-right whitespace-nowrap",
                                        Div(:class => "font-semibold", fw.name),
                                        Div(
                                            :class => "text-[10px] font-normal opacity-80",
                                            fw.sub,
                                        ),
                                    )
                                    for fw in cpu_fws
                                ]...,
                            )),
                            Tbody(
                                [
                                    Tr(
                                        Td(
                                            :class =>
                                                "tv-op-col font-sans whitespace-nowrap",
                                            Div(
                                                :class =>
                                                    "font-semibold text-[var(--text)]",
                                                op_labels[i][1],
                                            ),
                                            Div(
                                                :class => "text-[10px] tv-muted",
                                                op_labels[i][2],
                                            ),
                                        ),
                                        [
                                            heat_cell(
                                                fw.ops[i][1],
                                                fw.ops[i][2],
                                                cpu_mins[i];
                                                digits = 2,
                                            )
                                            for fw in cpu_fws
                                        ]...,
                                    )
                                    for i in 1:9
                                ]...,
                                Tr(
                                    Td(
                                        :class =>
                                            "tv-op-col font-sans font-semibold text-[var(--text)] whitespace-nowrap",
                                        "Script GeoMean",
                                        Div(
                                            :class => "text-[10px] font-normal tv-muted",
                                            "Pure CPU slowdown",
                                        ),
                                    ),
                                    [
                                        heat_ratio_cell(
                                            "$(fmt2(fw.geomean))x",
                                            fw.geomean / cpu_min_geo;
                                            show_ratio = false,
                                        )
                                        for fw in cpu_fws
                                    ]...,
                                ),
                            ),
                        ),
                    ),
                    Details(
                        :class => "tv-note",
                        Summary(
                            "How we keep the benchmark fair: strict row identity and memory accounting",
                        ),
                        Div(
                            :class => "tv-note-body space-y-2.5 text-sm tv-body",
                            P(
                                Strong(
                                    :class => "text-[var(--text)]",
                                    "Strict keyed DOM identity: ",
                                ),
                                "In a keyed list, each data item owns a specific browser ",
                                c("<tr>"),
                                " row element. Swapping two rows must physically move those existing ",
                                c("<tr>"),
                                " nodes rather than overwriting text in place, updating every 10th label must leave untouched rows alone, and replacing 1,000 rows with new IDs must allocate fresh ",
                                c("<tr>"),
                                " elements. Therapy.jl uses longest increasing subsequence diffing in WebAssembly to keep existing DOM rows in place with minimal moves, and every row label is a freshly allocated runtime Julia ",
                                c("String"),
                                " (no static lookup table).",
                            ),
                            P(
                                Strong(
                                    :class => "text-[var(--text)]",
                                    "Per-row vs batched creation: ",
                                ),
                                "Both paths are shown side by side. The general ",
                                c("Per-row"),
                                " build inserts rows one at a time with zero batch packing (1.06x total frame / 1.08x script CPU), while the ",
                                c("Batched"),
                                " build packs newly inserted rows into a single string call for 10,000-row inserts. Most of the speed comes from cloning a pre-parsed HTML ",
                                c("<template>"),
                                " element, running zero-allocation diffing in WasmGC, and highlighting only the old and new selected rows in O(1) time via ",
                                c("create_selector"),
                                ". On ",
                                c("WasmTarget v0.7.0"),
                                ", ",
                                c("opt_level = :O3"),
                                " is supported directly in ",
                                c("compile_island"),
                                " and ",
                                c("to_js_string"),
                                " reuses a cached UTF-16 buffer, bringing warmed ",
                                c("Per-row · -Os"),
                                " CPU to 1.57 ms (1k) / 15.23 ms (10k) and ",
                                c("Batched · -O3"),
                                " to 1.58 ms (1k) / 15.33 ms (10k).",
                            ),
                            P(
                                Strong(
                                    :class => "text-[var(--text)]",
                                    "*Memory accounting note: ",
                                ),
                                "Because WasmGC objects live directly on Chrome's V8 garbage-collected heap, Chrome's ",
                                c("JSHeapUsedSize"),
                                " metric includes both JavaScript and WebAssembly memory for Therapy.jl (3.51 MB at 10,000 rows, dropping back to 2.08 MB on clear). For Leptos (which stores Rust data in a separate linear WebAssembly memory buffer), 8.83 MB counts only the JS ",
                                c("wasm-bindgen"),
                                " handles and excludes Rust's linear heap.",
                            ),
                        ),
                    ),
                ),
                # ── Page Size & Startup (SSR + Islands) ──
                Section(
                    :class => sec_cls,
                    H2(
                        :id => "ssr-islands",
                        :class => h2_cls,
                        "Page Size & Startup (SSR + Islands)",
                    ),
                    p(
                        "Server-side rendering (SSR) sends readable HTML right away so visitors see the page immediately, while interactive islands wire up their click handlers in the background (a step called hydration). Here every framework serves the exact same page: 40 static ",
                        c("<article>"),
                        " sections (~136 DOM nodes) plus 1 interactive Counter widget, built with each framework's official production toolchain across 15 cold, empty-cache loads (",
                        c("Cache-Control: no-store"),
                        "). ",
                        Strong(:class => "text-[var(--text)]", "First Paint (FCP)"),
                        " is when text first appears; ",
                        Strong(:class => "text-[var(--text)]", "Interactive"),
                        " is when the counter finishes loading and binds its click handler.",
                    ),
                    render_bar_block(
                        "bench-bars-ssr",
                        "Total Gzipped Page Payload (HTML + JS + Wasm)",
                        "Lower is smaller · 40 static sections + 1 interactive Counter island",
                        ssr_bar_items;
                        hidden = false,
                    ),
                    Div(
                        :class => "tv-table-wrap",
                        Table(
                            :class => "tv-table tv-bench-table text-xs font-mono",
                            Thead(Tr(
                                Th(:class => "font-sans", "Framework & Strategy"),
                                Th(:class => "text-right", "HTML (gz)"),
                                Th(:class => "text-right", "JS + Wasm (gz)"),
                                Th(:class => "text-right", "Total Page (gz)"),
                                Th(:class => "text-right", "First Paint"),
                                Th(:class => "text-right", "Interactive"),
                                Th(:class => "text-right", "1st Click"),
                            )),
                            Tbody(
                                Tr(
                                    :class => "tv-row-highlight",
                                    Td(
                                        :class => "font-sans whitespace-nowrap",
                                        Div(
                                            :class => "font-semibold text-[var(--text)]",
                                            "Therapy.jl v0.4",
                                        ),
                                        Div(
                                            :class => "text-[10px] tv-muted",
                                            "external .wasm · eager",
                                        ),
                                    ),
                                    Td(:class => "text-right whitespace-nowrap", "0.79 KB"),
                                    heat_ratio_cell("1.83 KB", 1.0; show_ratio = true),
                                    heat_ratio_cell("2.63 KB", 1.0; show_ratio = true),
                                    heat_ratio_cell(
                                        "68 ms",
                                        68.0 / 64.0;
                                        show_ratio = false,
                                    ),
                                    heat_cell(58.8, 4.1, 58.2; digits = 1),
                                    heat_cell(17.7, 1.4, 15.6; digits = 1),
                                ),
                                Tr(
                                    Td(
                                        :class => "font-sans whitespace-nowrap",
                                        Div(
                                            :class => "font-medium text-[var(--text)]",
                                            "Astro 5 + Preact",
                                        ),
                                        Div(
                                            :class => "text-[10px] tv-muted",
                                            "client:load",
                                        ),
                                    ),
                                    Td(:class => "text-right whitespace-nowrap", "2.31 KB"),
                                    heat_ratio_cell(
                                        "7.13 KB",
                                        7.13 / 1.83;
                                        show_ratio = true,
                                    ),
                                    heat_ratio_cell(
                                        "9.44 KB",
                                        9.44 / 2.63;
                                        show_ratio = true,
                                    ),
                                    heat_ratio_cell(
                                        "72 ms",
                                        72.0 / 64.0;
                                        show_ratio = false,
                                    ),
                                    heat_cell(63.3, 4.8, 58.2; digits = 1),
                                    heat_cell(19.2, 2.1, 15.6; digits = 1),
                                ),
                                Tr(
                                    Td(
                                        :class => "font-sans whitespace-nowrap",
                                        Div(
                                            :class => "font-medium text-[var(--text)]",
                                            "Astro 5 + SolidJS",
                                        ),
                                        Div(
                                            :class => "text-[10px] tv-muted",
                                            "client:load",
                                        ),
                                    ),
                                    Td(:class => "text-right whitespace-nowrap", "2.51 KB"),
                                    heat_ratio_cell(
                                        "7.58 KB",
                                        7.58 / 1.83;
                                        show_ratio = true,
                                    ),
                                    heat_ratio_cell(
                                        "10.09 KB",
                                        10.09 / 2.63;
                                        show_ratio = true,
                                    ),
                                    heat_ratio_cell(
                                        "68 ms",
                                        68.0 / 64.0;
                                        show_ratio = false,
                                    ),
                                    heat_cell(60.7, 3.5, 58.2; digits = 1),
                                    heat_cell(21.5, 2.4, 15.6; digits = 1),
                                ),
                                Tr(
                                    Td(
                                        :class => "font-sans whitespace-nowrap",
                                        Div(
                                            :class => "font-medium text-[var(--text)]",
                                            "Astro 5 + Svelte 5",
                                        ),
                                        Div(
                                            :class => "text-[10px] tv-muted",
                                            "client:load",
                                        ),
                                    ),
                                    Td(:class => "text-right whitespace-nowrap", "2.32 KB"),
                                    heat_ratio_cell(
                                        "13.11 KB",
                                        13.11 / 1.83;
                                        show_ratio = true,
                                    ),
                                    heat_ratio_cell(
                                        "15.43 KB",
                                        15.43 / 2.63;
                                        show_ratio = true,
                                    ),
                                    heat_ratio_cell("64 ms", 1.0; show_ratio = false),
                                    heat_cell(58.2, 3.8, 58.2; digits = 1),
                                    heat_cell(15.6, 1.9, 15.6; digits = 1),
                                ),
                                Tr(
                                    Td(
                                        :class => "font-sans whitespace-nowrap",
                                        Div(
                                            :class => "font-medium text-[var(--text)]",
                                            "Qwik 1.12",
                                        ),
                                        Div(
                                            :class => "text-[10px] tv-muted",
                                            "Resumable SSR",
                                        ),
                                    ),
                                    Td(:class => "text-right whitespace-nowrap", "1.50 KB"),
                                    heat_ratio_cell(
                                        "22.38 KB*",
                                        22.38 / 1.83;
                                        show_ratio = true,
                                    ),
                                    heat_ratio_cell(
                                        "23.87 KB*",
                                        23.87 / 2.63;
                                        show_ratio = true,
                                    ),
                                    heat_ratio_cell(
                                        "72 ms",
                                        72.0 / 64.0;
                                        show_ratio = false,
                                    ),
                                    heat_cell(64.9, 4.2, 58.2; digits = 1),
                                    heat_cell(28.7, 3.1, 15.6; digits = 1),
                                ),
                            ),
                        ),
                    ),
                    Details(
                        :class => "tv-note",
                        Summary(
                            "Context on Qwik resumability and Astro multi-island sharing",
                        ),
                        Div(
                            :class => "tv-note-body space-y-2.5 text-sm tv-body",
                            P(
                                Strong(:class => "text-[var(--text)]", "Qwik 1.12: "),
                                "Qwik avoids running setup code on page load by serializing listener state into HTML and running only a tiny ~1.5 KB inline loader until the user clicks. Its default production build prefetches the core runtime (18.74 KB gzipped) in the background so the first click stays responsive. On very large pages with dozens of unclicked widgets, resumability avoids startup work completely.",
                            ),
                            P(
                                Strong(:class => "text-[var(--text)]", "Astro 5: "),
                                "For a single island, Therapy.jl's 0.53 KB gzipped ",
                                c(".wasm"),
                                " gives a 3.6x to 5.9x smaller total download than Astro + Preact, Solid, or Svelte. On pages with 10+ distinct islands, Astro shares one JavaScript runtime across every island, whereas Therapy.jl currently emits a standalone ",
                                c(".wasm"),
                                " file for each ",
                                c("@island"),
                                ".",
                            ),
                        ),
                    ),
                ),
                # ── Adversarial Stress Tests ──
                Section(
                    :class => sec_cls,
                    H2(:id => "stress-tests", :class => h2_cls, "Adversarial Stress Tests"),
                    p(
                        "Standard benchmarks only tell part of the story. To avoid cherry-picking favorable tests, we designed four stress workloads specifically to test where WebAssembly string boundaries, binary data encoding, and compile-time static analysis struggle (Chromium 149, ",
                        Strong(:class => "text-[var(--text)]", "15 trials"),
                        ", refreshed on ",
                        c("Therapy.jl v0.4.0 + WasmTarget v0.7.0"),
                        ").",
                    ),
                    Div(
                        :class => "tv-table-wrap",
                        Table(
                            :class => "tv-table text-sm",
                            Thead(Tr(
                                Th("Stress Workload"),
                                Th("Peer Result"),
                                Th("Therapy.jl Result"),
                                Th("What Happened & Why"),
                            )),
                            Tbody(
                                Tr(
                                    Td(Strong(
                                        :class => "text-[var(--text)]",
                                        "1,000-row Emoji & Multibyte UTF-8 Churn",
                                    )),
                                    Td(
                                        c("vanillajs"),
                                        ": 0.49 ms CPU",
                                        Br(),
                                        "(12.30 ms total)",
                                    ),
                                    Td("0.51 ms CPU (12.45 ms total)"),
                                    Td(
                                        "WasmTarget v0.7 reuses a cached UTF-16 scratch buffer (_codeUnitsCache) with zero per-call Wasm array allocations, cutting Therapy.jl CPU time from 0.89 ms on v0.6 down to 0.51 ms (within 4% of hand-written UTF-16 VanillaJS).",
                                    ),
                                ),
                                Tr(
                                    Td(Strong(
                                        :class => "text-[var(--text)]",
                                        "1,000-row Random Shuffle & Full Reverse",
                                    )),
                                    Td(
                                        c("vanillajs"),
                                        ": 7.52 / 7.40 ms",
                                        Br(),
                                        c("solid"),
                                        ": 7.87 / 7.56 ms",
                                    ),
                                    Td("8.07 / 7.83 ms total"),
                                    Td(
                                        "Both VanillaJS and SolidJS finish slightly faster when nearly every row (940 to 999 DOM nodes) must be repositioned in a single frame.",
                                    ),
                                ),
                                Tr(
                                    Td(Strong(
                                        :class => "text-[var(--text)]",
                                        "Large Static vs Dynamic Reactive Graphs",
                                    )),
                                    Td(c("solid"), ": 1,000-node dynamic chain in 66.8 ms"),
                                    Td(
                                        "v0.4 lifts old 64-effect cap (65- and 130-effect islands pass); runtime loops unsupported",
                                    ),
                                    Td(
                                        "Therapy.jl v0.4 tracks dirty effects with a growable multi-word bitset so large static islands (Cap65Island, Cap130Island) compile cleanly, but SolidJS wins whenever signals must be created dynamically inside runtime loops.",
                                    ),
                                ),
                                Tr(
                                    Td(Strong(
                                        :class => "text-[var(--text)]",
                                        "Large Embedded Data (32,000-float table)",
                                    )),
                                    Td(
                                        "Pure JS: 274.7 KB gz",
                                        Br(),
                                        "(621.3 KB raw), 47.1 ms ready",
                                    ),
                                    Td(
                                        "WasmTarget v0.7: 240.4 KB gz",
                                        Br(),
                                        "(256.4 KB raw .wasm), 50.4 ms ready",
                                    ),
                                    Td(
                                        "WasmTarget v0.7 stores constant numeric arrays in passive binary data segments (array.new_data) instead of initialization instructions, shrinking raw .wasm by 54% and speeding cold startup 2.8x vs v0.6 (317.1 KB gz, 143.2 ms). Therapy.jl now transfers 12.5% less gzipped data than Pure JS and starts within 3 ms.",
                                    ),
                                ),
                            ),
                        ),
                    ),
                ),
                # ── Where Other Frameworks Beat Therapy ──
                Section(
                    :class => sec_cls,
                    H2(
                        :id => "trade-offs",
                        :class => h2_cls,
                        "Where Other Frameworks Beat Therapy",
                    ),
                    p(
                        "Every architecture makes trade-offs. Here are the concrete workloads where mature JavaScript and Rust frameworks outperform Therapy.jl today:",
                    ),
                    Div(
                        :class => "grid grid-cols-1 md:grid-cols-2 gap-4",
                        Div(
                            :class => "tv-stage p-5 space-y-2",
                            H3(
                                :class => "text-base font-semibold text-[var(--text)]",
                                "Dynamic Runtime Reactive Graphs",
                            ),
                            P(
                                :class => "text-sm tv-body m-0",
                                "Choose ",
                                Strong(
                                    :class => "text-[var(--text)]",
                                    "SolidJS, Svelte 5, Vue 3, or Leptos",
                                ),
                                " when your app creates hundreds or thousands of signals, memos, or subscriptions dynamically inside runtime loops. Therapy.jl compiles reactive graphs ahead of time, so island dependencies must be statically discoverable.",
                            ),
                        ),
                        Div(
                            :class => "tv-stage p-5 space-y-2",
                            H3(
                                :class => "text-base font-semibold text-[var(--text)]",
                                "Full-List Shuffles & Pure-JS String Loops",
                            ),
                            P(
                                :class => "text-sm tv-body m-0",
                                Strong(
                                    :class => "text-[var(--text)]",
                                    "VanillaJS and SolidJS",
                                ),
                                " stay slightly ahead when shuffling 1,000 existing DOM nodes in a single frame (7.52 ms vs 8.07 ms) and avoid UTF-8 to UTF-16 boundary conversion entirely on JS-native string workloads, even after WasmTarget v0.7 narrowed the UTF-8 CPU gap to 4%.",
                            ),
                        ),
                        Div(
                            :class => "tv-stage p-5 space-y-2",
                            H3(
                                :class => "text-base font-semibold text-[var(--text)]",
                                "Ahead-of-Time Compile Time & Table Bundle Floor",
                            ),
                            P(
                                :class => "text-sm tv-body m-0",
                                "Compiling a complex ",
                                c("@island"),
                                " from Julia to optimized WasmGC takes seconds at build time (compared to sub-second JS bundlers), and complex islands carry a ~11 KB gzipped WasmGC baseline compared to ~3 KB for hand-written VanillaJS or ~5 KB for SolidJS.",
                            ),
                        ),
                        Div(
                            :class => "tv-stage p-5 space-y-2",
                            H3(
                                :class => "text-base font-semibold text-[var(--text)]",
                                "Multi-Island JS Sharing & Zero-Exec Resumability",
                            ),
                            P(
                                :class => "text-sm tv-body m-0",
                                Strong(:class => "text-[var(--text)]", "Astro 5"),
                                " shares a single JS framework runtime across 10+ islands on one page, and ",
                                Strong(:class => "text-[var(--text)]", "Qwik"),
                                " skips running startup code on load for huge pages full of unclicked widgets. Therapy.jl currently ships one standalone ",
                                c(".wasm"),
                                " module per island.",
                            ),
                        ),
                    ),
                ),
                # ── Reproduce From Scratch ──
                Section(
                    :class => sec_cls,
                    H2(:id => "reproduce", :class => h2_cls, "Reproduce From Scratch"),
                    p(
                        "Every benchmark island, keyed DOM compliance verifier, and permanent differential fuzzer lives directly in the Therapy.jl repository so anyone can build, inspect, and verify every number locally:",
                    ),
                    CodeBlock(
                        """# 1. Build the keyed krausest benchmark island (external .wasm + streaming loader)
julia --project=. benchmarks/krausest_island.jl

# Optional: build the general per-row variant (no batch packing)
julia --project=. benchmarks/krausest_island.jl benchmarks/dist/krausest-perrow --no-batch

# 2. Verify all 9 keyed operations and strict <tr> DOM identity in Chromium
node benchmarks/verify_keyed_compliance.mjs benchmarks/dist/krausest

# 3. Run the permanent differential fuzzer and adversarial island suites
julia --project=. -e 'using Pkg; Pkg.test()'""";
                        lang = "bash",
                    ),
                    p(
                        "The keyed table used in the benchmark requires zero manual DOM manipulation. Direct ",
                        c("row.id"),
                        " captures inside click handlers automatically compile to a single delegated listener on ",
                        c("<tbody>"),
                        ":",
                    ),
                    CodeBlock(
                        """struct BenchRow
    id::Int64
    label::String
end

@island hydrate = :eager function KeyedTable()
    rows, set_rows = create_signal(BenchRow[])
    selected, set_selected = create_signal(Int64(0))
    is_selected = create_selector(selected)

    remove_row = (target_id::Int64) -> begin
        cur = rows()
        out = BenchRow[]
        for r in cur
            r.id == target_id || push!(out, r)
        end
        set_rows(out)
    end

    return Table(Tbody(
        For(rows; key = r -> r.id) do row
            Tr(
                :class => BindClass(is_selected, row.id, "danger", ""),
                Td(row.id),
                Td(A(:on_click => () -> set_selected(row.id), row.label)),
                Td(A(:on_click => () -> remove_row(row.id), "Remove")),
            )
        end,
    ))
end""";
                        lang = "julia",
                    ),
                    Div(
                        :class => "tv-stage p-5 space-y-2.5",
                        P(:class => "tv-eyebrow m-0", "Source Files on GitHub"),
                        Ul(
                            :class => "list-disc pl-5 space-y-1.5 text-sm tv-body m-0",
                            Li(
                                A(
                                    :href => "$(gh_base)/benchmarks/README.md",
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "benchmarks/README.md",
                                ),
                                ": full reproduction guide and measurement methodology.",
                            ),
                            Li(
                                A(
                                    :href => "$(gh_base)/benchmarks/krausest_island.jl",
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "benchmarks/krausest_island.jl",
                                ),
                                ": standalone keyed WebAssembly benchmark island and builder.",
                            ),
                            Li(
                                A(
                                    :href =>
                                        "$(gh_base)/benchmarks/verify_keyed_compliance.mjs",
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "benchmarks/verify_keyed_compliance.mjs",
                                ),
                                ": Playwright verifier for all 9 keyed operations and strict DOM row identity.",
                            ),
                            Li(
                                A(
                                    :href => "$(gh_base)/test/test_keyed_for_fuzz.jl",
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "test/test_keyed_for_fuzz.jl",
                                ),
                                ": permanent seeded differential fuzzer (480 randomized steps, UTF-8/Emoji strings, and multi-field structs).",
                            ),
                            Li(
                                A(
                                    :href => "$(gh_base)/test/test_adversarial_islands.jl",
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "test/test_adversarial_islands.jl",
                                ),
                                ": adversarial tests for 65- and 130-effect tracking, mixed static/reactive text, hydration strategies, cached diamond memos, and the preview() server.",
                            ),
                        ),
                    ),
                    RawHtml(BENCH_TOGGLE_JS),
                ),
            ),
        )
    end
end
