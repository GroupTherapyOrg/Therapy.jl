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
    btnCpu.setAttribute('aria-pressed', !isFrame ? 'true' : 'false');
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
            ("keyed-reactivity", "Official Keyed Speed"),
            ("memory-ablation", "10k Total Memory"),
            ("ssr-islands", "Page Size & Multi-Island"),
            ("cross-browser", "Cross-Browser Engines"),
            ("stress-tests", "Adversarial Stress Tests"),
            ("trade-offs", "Where Others Beat Therapy"),
            ("reproduce", "Reproduce From Scratch"),
        ]

        gh_base = "https://github.com/GroupTherapyOrg/Therapy.jl/blob/main"
        pr_url = "https://github.com/krausest/js-framework-benchmark/pull/2181"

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

        # ── Dataset 1a: Official krausest/js-framework-benchmark (Chrome 158.0.8127.108, official weights & throttling)
        # Source: benchmarks/results/krausest_official_chrome158.json (PR #2181)
        frame_fws = [
            (
                name = "vanillajs",
                sub = "Hand-written JS",
                ops = [
                    (19.5, 0.5),
                    (21.4, 1.0),
                    (15.2, 1.3),
                    (8.8, 5.2),
                    (13.4, 1.2),
                    (17.4, 0.9),
                    (207.0, 8.9),
                    (23.2, 1.1),
                    (9.4, 0.9),
                ],
                geomean = 1.04,
                mem1k = 2.31,
                mem_geo = 1.00,
                mem_str = "1.07 / 2.31 / 1.16",
                transfer = "2.5 KB",
                fp = "49.1 ms",
                is_therapy = false,
            ),
            (
                name = "Therapy.jl",
                sub = "v0.5.0 · WasmGC",
                ops = [
                    (20.0, 0.4),
                    (22.0, 0.9),
                    (16.2, 3.0),
                    (9.0, 1.2),
                    (14.0, 1.5),
                    (17.2, 1.1),
                    (221.6, 15.5),
                    (25.1, 2.6),
                    (10.1, 1.0),
                ],
                geomean = 1.09,
                mem1k = 2.33,
                mem_geo = 1.02,
                mem_str = "1.11 / 2.33 / 1.20",
                transfer = "10.9 KB",
                fp = "76.7 ms",
                is_therapy = true,
            ),
            (
                name = "SolidJS 1.9",
                sub = "Fine-grained JS",
                ops = [
                    (21.0, 0.6),
                    (23.6, 0.5),
                    (16.7, 3.1),
                    (9.3, 0.9),
                    (15.2, 0.5),
                    (18.0, 1.4),
                    (226.6, 8.6),
                    (24.2, 0.5),
                    (11.0, 0.8),
                ],
                geomean = 1.13,
                mem1k = 3.15,
                mem_geo = 1.16,
                mem_str = "1.09 / 3.15 / 1.29",
                transfer = "4.5 KB",
                fp = "38.3 ms",
                is_therapy = false,
            ),
            (
                name = "Svelte 5.42",
                sub = "Compiled JS",
                ops = [
                    (21.1, 0.4),
                    (24.4, 0.6),
                    (16.2, 2.5),
                    (10.0, 3.6),
                    (15.6, 1.3),
                    (18.0, 2.2),
                    (227.1, 9.0),
                    (25.0, 1.5),
                    (10.7, 0.6),
                ],
                geomean = 1.14,
                mem1k = 3.33,
                mem_geo = 1.22,
                mem_str = "1.09 / 3.33 / 1.43",
                transfer = "9.7 KB",
                fp = "41.6 ms",
                is_therapy = false,
            ),
            (
                name = "NetWasm UI",
                sub = "v0.16 · C# Wasm",
                ops = [
                    (22.1, 1.4),
                    (22.9, 0.2),
                    (18.5, 5.4),
                    (9.2, 2.4),
                    (14.7, 0.9),
                    (18.0, 1.8),
                    (237.6, 11.1),
                    (25.0, 0.6),
                    (9.7, 0.8),
                ],
                geomean = 1.15,
                mem1k = 3.47,
                mem_geo = 1.87,
                mem_str = "2.18 / 3.47 / 2.46",
                transfer = "119.1 KB",
                fp = "468.1 ms",
                is_therapy = false,
            ),
            (
                name = "Vue 3.5",
                sub = "Virtual DOM JS",
                ops = [
                    (23.3, 0.5),
                    (26.6, 2.6),
                    (18.7, 2.7),
                    (9.2, 3.2),
                    (15.6, 1.0),
                    (18.9, 6.9),
                    (247.3, 9.2),
                    (26.5, 0.2),
                    (12.5, 0.8),
                ],
                geomean = 1.24,
                mem1k = 4.43,
                mem_geo = 1.49,
                mem_str = "1.35 / 4.43 / 1.58",
                transfer = "23.3 KB",
                fp = "100.3 ms",
                is_therapy = false,
            ),
            (
                name = "Leptos 0.7",
                sub = "Rust -> Wasm",
                ops = [
                    (26.4, 2.4),
                    (29.6, 0.5),
                    (15.5, 2.6),
                    (4.7, 1.3),
                    (14.1, 1.2),
                    (18.7, 0.9),
                    (272.4, 8.8),
                    (28.4, 1.4),
                    (15.2, 0.4),
                ],
                geomean = 1.26,
                mem1k = 3.19,
                mem_geo = 1.24,
                mem_str = "1.12 / 3.19 / 1.51",
                transfer = "48.8 KB",
                fp = "249.5 ms",
                is_therapy = false,
            ),
            (
                name = "React 19.2",
                sub = "Hooks VDOM",
                ops = [
                    (24.6, 1.0),
                    (28.3, 1.1),
                    (21.0, 2.3),
                    (6.3, 1.1),
                    (90.3, 3.9),
                    (15.5, 5.4),
                    (344.7, 9.2),
                    (27.9, 0.5),
                    (16.5, 1.2),
                ],
                geomean = 1.41,
                mem1k = 4.89,
                mem_geo = 1.90,
                mem_str = "1.64 / 4.89 / 2.43",
                transfer = "51.4 KB",
                fp = "204.0 ms",
                is_therapy = false,
            ),
        ]

        # ── Dataset 1b: Official krausest Script / Wasm CPU Only (Chrome 158, ms, excluding browser layout/paint)
        cpu_fws = [
            (
                name = "Therapy.jl",
                sub = "v0.5.0 · WasmGC",
                ops = [
                    (1.5, 0.1),
                    (3.3, 0.0),
                    (0.9, 0.3),
                    (0.1, 0.4),
                    (0.6, 0.7),
                    (0.1, 0.2),
                    (15.1, 0.7),
                    (1.5, 0.1),
                    (7.9, 0.6),
                ],
                geomean = 1.14,
                is_therapy = true,
            ),
            (
                name = "vanillajs",
                sub = "Hand-written JS",
                ops = [
                    (1.4, 0.0),
                    (2.9, 0.1),
                    (0.8, 0.5),
                    (0.2, 0.5),
                    (0.1, 0.5),
                    (0.4, 0.1),
                    (13.7, 0.2),
                    (1.4, 0.1),
                    (7.4, 0.2),
                ],
                geomean = 1.23,
                is_therapy = false,
            ),
            (
                name = "SolidJS 1.9",
                sub = "Fine-grained JS",
                ops = [
                    (2.3, 0.1),
                    (5.1, 0.1),
                    (1.4, 0.6),
                    (0.6, 0.5),
                    (0.9, 0.4),
                    (0.4, 0.2),
                    (20.5, 0.3),
                    (2.3, 0.1),
                    (8.9, 0.4),
                ],
                geomean = 2.01,
                is_therapy = false,
            ),
            (
                name = "NetWasm UI",
                sub = "v0.16 · C# Wasm",
                ops = [
                    (2.2, 0.0),
                    (4.3, 0.1),
                    (2.0, 0.6),
                    (1.0, 0.4),
                    (0.8, 0.2),
                    (0.5, 0.3),
                    (23.8, 0.4),
                    (2.5, 0.0),
                    (7.7, 0.4),
                ],
                geomean = 2.18,
                is_therapy = false,
            ),
            (
                name = "Svelte 5.42",
                sub = "Compiled JS",
                ops = [
                    (2.6, 0.1),
                    (5.6, 0.1),
                    (1.9, 0.5),
                    (1.8, 0.4),
                    (1.4, 0.5),
                    (0.6, 0.0),
                    (22.1, 0.6),
                    (2.8, 0.1),
                    (8.9, 0.3),
                ],
                geomean = 2.52,
                is_therapy = false,
            ),
            (
                name = "Leptos 0.7",
                sub = "Rust -> Wasm",
                ops = [
                    (6.2, 1.0),
                    (10.5, 0.5),
                    (1.4, 0.4),
                    (0.8, 0.4),
                    (0.5, 0.3),
                    (0.4, 0.0),
                    (57.8, 1.3),
                    (6.3, 0.2),
                    (13.6, 0.5),
                ],
                geomean = 3.52,
                is_therapy = false,
            ),
            (
                name = "Vue 3.5",
                sub = "Virtual DOM JS",
                ops = [
                    (4.8, 0.1),
                    (7.3, 0.6),
                    (2.6, 0.5),
                    (1.2, 0.3),
                    (1.4, 0.3),
                    (1.5, 0.1),
                    (38.4, 0.9),
                    (4.4, 0.2),
                    (10.7, 0.6),
                ],
                geomean = 3.84,
                is_therapy = false,
            ),
            (
                name = "React 19.2",
                sub = "Hooks VDOM",
                ops = [
                    (5.7, 0.2),
                    (9.6, 0.8),
                    (4.8, 1.0),
                    (2.2, 0.3),
                    (18.4, 0.7),
                    (1.1, 0.1),
                    (138.4, 2.2),
                    (5.9, 0.2),
                    (14.7, 1.0),
                ],
                geomean = 6.10,
                is_therapy = false,
            ),
        ]

        op_labels = [
            ("Create 1,000 rows", "Initial table render (1x CPU)"),
            ("Replace 1,000 rows", "Swap all rows for new IDs (1x CPU)"),
            ("Update every 10th", "Mutate 100 labels in place (4x CPU)"),
            ("Select row", "Highlight 1 clicked row (4x CPU)"),
            ("Swap 2 rows", "Move existing <tr> nodes (4x CPU)"),
            ("Remove 1 row", "Delete single row (2x CPU)"),
            ("Create 10,000 rows", "Large table stress test (1x CPU)"),
            ("Append 1,000 rows", "Add rows to end of table (1x CPU)"),
            ("Clear all rows", "Empty the table (4x CPU)"),
        ]

        frame_mins = [minimum(fw.ops[i][1] for fw in frame_fws) for i in 1:9]
        cpu_mins = [minimum(fw.ops[i][1] for fw in cpu_fws) for i in 1:9]
        frame_min_geo = minimum(fw.geomean for fw in frame_fws)
        cpu_min_geo = minimum(fw.geomean for fw in cpu_fws)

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

        # ── Dataset 2: 10k Total Browser Memory (measureUserAgentSpecificMemory) + V8 Heap + Batched vs --no-batch
        # Source: benchmarks/results/keyed_cdp.json + krausest_official_chrome158.json (Chrome 158)
        mem10k_rows = [
            (name = "vanillajs", sub = "Hand-written JS", ua1k = "2.31 MB", v8_10k = 3.73, ua10k = 13.21, clr_ua = "1.10 MB", script10k = "13.32 ms", is_therapy = false),
            (name = "Therapy.jl", sub = "Per-row (--no-batch)", ua1k = "2.33 MB*", v8_10k = 3.96, ua10k = 13.34, clr_ua = "1.29 MB", script10k = "14.21 ms", is_therapy = true),
            (name = "Therapy.jl", sub = "Default (batched)", ua1k = "2.33 MB", v8_10k = 4.08, ua10k = 13.45, clr_ua = "1.23 MB", script10k = "14.08 ms", is_therapy = true),
            (name = "NetWasm UI", sub = "v0.16 · C# Wasm", ua1k = "3.47 MB", v8_10k = 4.60, ua10k = 14.15, clr_ua = "2.46 MB", script10k = "23.32 ms", is_therapy = false),
            (name = "Leptos 0.7", sub = "Rust linear Wasm", ua1k = "3.19 MB", v8_10k = 9.00, ua10k = 19.73, clr_ua = "1.74 MB", script10k = "56.14 ms", is_therapy = false),
            (name = "SolidJS 1.9", sub = "Fine-grained JS", ua1k = "3.15 MB", v8_10k = 11.17, ua10k = 20.72, clr_ua = "1.29 MB", script10k = "20.33 ms", is_therapy = false),
            (name = "Svelte 5.42", sub = "Compiled JS", ua1k = "3.33 MB", v8_10k = 11.53, ua10k = 21.10, clr_ua = "1.45 MB", script10k = "24.79 ms", is_therapy = false),
            (name = "Vue 3.5", sub = "Virtual DOM JS", ua1k = "4.43 MB", v8_10k = 19.98, ua10k = 29.56, clr_ua = "1.65 MB", script10k = "38.4 ms†", is_therapy = false),
            (name = "React 19.2", sub = "Hooks VDOM", ua1k = "4.89 MB", v8_10k = 21.81, ua10k = 31.56, clr_ua = "2.68 MB", script10k = "149.89 ms", is_therapy = false),
        ]

        mem10k_bar_items = [
            (
                label = "$(r.name) ($(r.sub))",
                bar_val = r.ua10k,
                ratio = r.ua10k / 13.21,
                display = "$(fmt2(r.ua10k)) MB",
                is_therapy = r.is_therapy,
            )
            for r in mem10k_rows
        ]

        # ── Dataset 3: SSR + Multi-Island Scaling (Chrome 158, n = 15 cold loads)
        # Source: benchmarks/results/ssr_islands.json
        ssr_bar_items = [
            (
                label = "Therapy.jl v0.5.0 (1 island)",
                bar_val = 3.25,
                ratio = 1.0,
                display = "3.25 KB (1.0x)",
                is_therapy = true,
            ),
            (
                label = "Therapy.jl v0.5.0 (10 shared instances)",
                bar_val = 3.31,
                ratio = 3.31 / 3.25,
                display = "3.31 KB (1.0x)",
                is_therapy = true,
            ),
            (
                label = "Astro 5 + Preact (1 island)",
                bar_val = 9.56,
                ratio = 9.56 / 3.25,
                display = "9.56 KB (2.9x)",
                is_therapy = false,
            ),
            (
                label = "Astro 5 + SolidJS (1 island)",
                bar_val = 10.09,
                ratio = 10.09 / 3.25,
                display = "10.09 KB (3.1x)",
                is_therapy = false,
            ),
            (
                label = "Astro 5 + Svelte 5 (1 island)",
                bar_val = 15.46,
                ratio = 15.46 / 3.25,
                display = "15.46 KB (4.8x)",
                is_therapy = false,
            ),
            (
                label = "Qwik 1.12 (incl. prefetched runtime*)",
                bar_val = 23.92,
                ratio = 23.92 / 3.25,
                display = "23.92 KB (7.4x)",
                is_therapy = false,
            ),
        ]

        ssr_scaling_rows = [
            (name = "Therapy.jl v0.5.0", sub = "Distinct @islands", n1 = 3.25, n3 = 6.32, n5 = 9.36, n10 = 16.96, delta = "+1.52 KB", ready1 = "19.1 ± 3.7 ms", click1 = "42.3 ± 6.9 ms", is_therapy = true),
            (name = "Therapy.jl v0.5.0", sub = "Shared @island instances", n1 = 3.25, n3 = 3.27, n5 = 3.28, n10 = 3.31, delta = "+0.01 KB", ready1 = "21.0 ± 2.6 ms", click1 = "42.1 ± 4.0 ms", is_therapy = true),
            (name = "Astro 5 + Preact", sub = "client:load", n1 = 9.56, n3 = 10.25, n5 = 10.92, n10 = 12.61, delta = "+0.34 KB", ready1 = "22.0 ± 1.4 ms", click1 = "38.9 ± 1.0 ms", is_therapy = false),
            (name = "Astro 5 + SolidJS", sub = "client:load", n1 = 10.09, n3 = 10.82, n5 = 11.54, n10 = 13.34, delta = "+0.36 KB", ready1 = "21.4 ± 3.5 ms", click1 = "39.8 ± 5.4 ms", is_therapy = false),
            (name = "Astro 5 + Svelte 5", sub = "client:load", n1 = 15.46, n3 = 16.29, n5 = 17.11, n10 = 19.14, delta = "+0.41 KB", ready1 = "24.6 ± 6.6 ms", click1 = "38.1 ± 2.0 ms", is_therapy = false),
            (name = "Qwik 1.12", sub = "Resumable SSR*", n1 = 23.92, n3 = 24.03, n5 = 24.13, n10 = 24.36, delta = "+0.05 KB", ready1 = "22.9 ± 2.4 ms", click1 = "106.6 ± 28.8 ms", is_therapy = false),
        ]

        # ── Dataset 4: Cross-Browser (Chromium 158 V8 + WebKit 26.5 JavaScriptCore)
        # Source: benchmarks/results/cross_browser.json (n = 10 runs, click -> MessageChannel + sync layout)
        xb_rows = [
            (name = "Therapy.jl v0.5.0", is_therapy = true, c1k = "22.65", cRepl = "19.75", cUpd = "2.15", c10k = "215.0", w1k = "55.5", wRepl = "51.5", wUpd = "3.0", w10k = "773.5"),
            (name = "VanillaJS", is_therapy = false, c1k = "22.50", cRepl = "19.80", cUpd = "2.30", c10k = "208.0", w1k = "52.0", wRepl = "50.0", wUpd = "2.0", w10k = "740.0"),
            (name = "SolidJS 1.9", is_therapy = false, c1k = "24.00", cRepl = "21.10", cUpd = "2.00", c10k = "227.0", w1k = "53.0", wRepl = "53.0", wUpd = "2.0", w10k = "729.0"),
            (name = "Svelte 5.42", is_therapy = false, c1k = "27.05", cRepl = "23.55", cUpd = "2.75", c10k = "196.2", w1k = "53.5", wRepl = "60.0", wUpd = "2.0", w10k = "768.0"),
            (name = "Leptos 0.7 (Rust)", is_therapy = false, c1k = "33.60", cRepl = "29.70", cUpd = "2.55", c10k = "240.7", w1k = "61.0", wRepl = "62.0", wUpd = "3.0", w10k = "803.0"),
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
                        "Benchmarks · Chrome 158 & WebKit 26.5 · Official krausest PR #2181",
                    ),
                    H1(
                        :class => "tv-display text-4xl sm:text-5xl",
                        "Benchmarks & Trade-Offs",
                    ),
                    P(
                        :class => "tv-lede max-w-3xl",
                        "Therapy.jl sends static HTML immediately for everything on the page and compiles only interactive ",
                        c("@island"),
                        " widgets from pure Julia to WebAssembly (WasmGC) so controls wire up in the background. Below are complete measurements from the official ",
                        A(
                            :href => pr_url,
                            :target => "_blank",
                            :class => "tv-link",
                            "krausest/js-framework-benchmark (PR #2181)",
                        ),
                        " runner on Chrome 158, 10,000-row total browser memory accounting, 1-to-10 multi-island scaling alongside Astro 5 and Qwik 1.12, and cross-browser verification on WebKit 26.5 (Safari), plus the exact workloads where other frameworks beat Therapy.jl today.",
                    ),
                    Div(
                        :class => "grid grid-cols-1 sm:grid-cols-3 gap-4 pt-2",
                        metric_card(
                            "Official Keyed Speed",
                            "1.09x",
                            "Official krausest weighted CPU geomean in Chrome 158 (VanillaJS 1.04x, SolidJS 1.13x, Svelte 1.14x, NetWasm 1.15x, Vue 1.24x, Leptos 1.26x, React 1.41x).",
                        ),
                        metric_card(
                            "Total Browser Memory",
                            "1.02x",
                            "Official measureUserAgentSpecificMemory geomean (2.33 MB at 1k rows, 13.34 to 13.45 MB at 10k rows including Blink DOM, matching VanillaJS at 2.31 / 13.21 MB).",
                        ),
                        metric_card(
                            "Single-Island Page Size",
                            "3.25 KB",
                            "Total gzipped download for 40 static sections + 1 counter (2.9x smaller than Astro + Preact; flat 3.31 KB for 10 shared instances, crossover at 6 to 7 distinct islands).",
                        ),
                    ),
                ),
                # ── Official krausest Keyed Table Speed ──
                Section(
                    :class => sec_cls,
                    H2(:id => "keyed-reactivity", :class => h2_cls, "Official Keyed Table Speed (krausest Chrome 158)"),
                    p(
                        "How fast can a web framework create, update, highlight, swap, append, and remove rows in a large HTML table? We submitted ",
                        c("frameworks/keyed/therapy"),
                        " to ",
                        A(
                            :href => pr_url,
                            :target => "_blank",
                            :class => "tv-link",
                            "krausest/js-framework-benchmark (PR #2181)",
                        ),
                        ", passed upstream ",
                        c("npm run rebuild-ci keyed/therapy"),
                        " (smoketest, strict keyed DOM identity ",
                        c("isKeyed"),
                        ", and Content Security Policy checks), and ran the unmodified official ",
                        c("webdriver-ts"),
                        " runner on Google Chrome 158.0.8127.108 (macOS arm64 Apple Silicon) with official CPU throttling (2x to 4x on fast clicks) and 15 runs per test (25 on row selection). ",
                        Strong(:class => "text-[var(--text)]", "Total Frame"),
                        " measures button click to painted pixels, while ",
                        Strong(:class => "text-[var(--text)]", "Framework Execution Time"),
                        " isolates the framework's own JavaScript or WebAssembly code running before Chrome lays out and paints the page. Every cell shows median ± IQR and its ratio relative to the fastest framework in that row (",
                        c("1.00x"),
                        " = fastest, lower is better).",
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
                                "Framework code only (no layout/paint)",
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
                    # Horizontal Bar Summary (switches live with toggle)
                    render_bar_block(
                        "bench-bars-frame",
                        "Official Weighted Geometric Mean: Total Frame Duration",
                        "Lower is faster · Exact krausest webdriver-ts weights & throttling · Chrome 158",
                        frame_bar_items;
                        hidden = false,
                    ),
                    render_bar_block(
                        "bench-bars-cpu",
                        "Official Weighted Geometric Mean: Framework Execution Time Only",
                        "Lower is faster · Isolates framework code execution from Chrome layout & paint",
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
                                Tr(
                                    Td(
                                        :class =>
                                            "tv-op-col font-sans font-semibold text-[var(--text)] whitespace-nowrap",
                                        "Weighted GeoMean",
                                        Div(
                                            :class => "text-[10px] font-normal tv-muted",
                                            "Official krausest score",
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
                                Tr(
                                    Td(
                                        :class => "tv-op-col font-sans whitespace-nowrap",
                                        Div(
                                            :class => "font-semibold text-[var(--text)]",
                                            "Official Memory (MB)",
                                        ),
                                        Div(
                                            :class => "text-[10px] tv-muted",
                                            "ready / 1k / clear (UA)",
                                        ),
                                    ),
                                    [
                                        heat_ratio_cell(
                                            fw.mem_str,
                                            fw.mem_geo;
                                            show_ratio = true,
                                        )
                                        for fw in frame_fws
                                    ]...,
                                ),
                                Tr(
                                    Td(
                                        :class => "tv-op-col font-sans whitespace-nowrap",
                                        Div(
                                            :class => "font-semibold text-[var(--text)]",
                                            "Compressed Size",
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
                                Tr(
                                    Td(
                                        :class => "tv-op-col font-sans whitespace-nowrap",
                                        Div(
                                            :class => "font-semibold text-[var(--text)]",
                                            "First Paint",
                                        ),
                                        Div(
                                            :class => "text-[10px] tv-muted",
                                            "Cold startup (ms)",
                                        ),
                                    ),
                                    [
                                        Td(
                                            :class =>
                                                "text-right whitespace-nowrap tv-body",
                                            fw.fp,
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
                                                digits = 1,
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
                                        "Framework GeoMean",
                                        Div(
                                            :class => "text-[10px] font-normal tv-muted",
                                            "Framework code only",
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
                            "How official krausest compliance works: keyed DOM identity, CSP, and Wasm notes",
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
                                " element. Swapping two rows must move those existing ",
                                c("<tr>"),
                                " nodes rather than overwriting text in place, updating every 10th label must leave untouched rows alone, and replacing 1,000 rows with new IDs must allocate fresh ",
                                c("<tr>"),
                                " elements. Therapy.jl passed upstream ",
                                c("isKeyed"),
                                " and ",
                                c("checkCSP"),
                                " in PR #2181, and declares issue ",
                                c("#1139"),
                                " (pre-built ",
                                c(".wasm"),
                                " artifact shipped in ",
                                c("bundled-dist/"),
                                ", matching Leptos and NetWasm UI).",
                            ),
                            P(
                                Strong(
                                    :class => "text-[var(--text)]",
                                    "How Therapy.jl compares with NetWasm UI and Leptos: ",
                                ),
                                "We included two other compiled WebAssembly frameworks from upstream ",
                                c("krausest"),
                                ": ",
                                Strong(:class => "text-[var(--text)]", "NetWasm UI 0.16"),
                                " (C# compiled to WebAssembly) and ",
                                Strong(:class => "text-[var(--text)]", "Leptos 0.7"),
                                " (Rust compiled to linear-memory WebAssembly). Therapy.jl finished ahead of both on weighted frame speed (1.09x compared with 1.15x and 1.26x), official memory (1.02x compared with 1.87x and 1.24x), compressed bundle size (10.9 KB compared with 119.1 KB and 48.8 KB), and first paint (76.7 ms compared with 468.1 ms and 249.5 ms). Leptos 0.7 did win single-row selection (4.7 ms compared with 9.0 ms), and SolidJS and Svelte 5 both beat Therapy.jl on compressed size and first paint.",
                            ),
                        ),
                    ),
                ),
                # ── 10k Total Browser Memory & Ablation ──
                Section(
                    :class => sec_cls,
                    H2(
                        :id => "memory-ablation",
                        :class => h2_cls,
                        "10,000-Row Total Browser Memory & Per-Row Ablation",
                    ),
                    p(
                        "Chrome's V8 heap counter (",
                        c("JSHeapUsedSize"),
                        ") counts JavaScript objects and WasmGC structs, but leaves out Blink's shared DOM layer and Rust's separate linear WebAssembly memory. To compare all frameworks on one apples-to-apples scale at 10,000 rows, we measured Chrome's cross-origin-isolated ",
                        c("performance.measureUserAgentSpecificMemory()"),
                        " (the exact same API used by official ",
                        c("krausest"),
                        ") alongside ",
                        c("JSHeapUsedSize"),
                        " in Chrome 158. At 10,000 rows, Blink's DOM layer adds ~9.4 to 9.6 MB equally for every framework, and Therapy.jl's total browser memory (",
                        Strong(:class => "text-[var(--text)]", "13.34 to 13.45 MB"),
                        ") stays right next to VanillaJS (13.21 MB) while saving 32% compared with Leptos (19.73 MB), 35% to 36% compared with SolidJS (20.72 MB) and Svelte 5 (21.10 MB), and 55% to 57% compared with Vue 3 (29.56 MB) and React 19 (31.56 MB). Both the default batched build and the general ",
                        c("--no-batch"),
                        " per-row build perform nearly identically.",
                    ),
                    render_bar_block(
                        "bench-bars-mem10k",
                        "Total Browser Memory at 10,000 Rows (measureUserAgentSpecificMemory, MB)",
                        "Lower is better · Measures V8 JS + WasmGC + Blink DOM + Rust/C# linear Wasm memory together",
                        mem10k_bar_items;
                        hidden = false,
                    ),
                    Div(
                        :class => "tv-table-wrap",
                        Table(
                            :class => "tv-table tv-bench-table text-xs font-mono",
                            Thead(Tr(
                                Th(:class => "font-sans", "Framework"),
                                Th(:class => "text-right", "1k Total UA"),
                                Th(:class => "text-right", "10k V8 Heap"),
                                Th(:class => "text-right", "10k Total UA"),
                                Th(:class => "text-right", "Clear Total UA"),
                                Th(:class => "text-right", "10k Framework Time"),
                            )),
                            Tbody(
                                [
                                    Tr(
                                        :class => r.is_therapy ? "tv-row-highlight" : "",
                                        Td(
                                            :class => "font-sans whitespace-nowrap",
                                            Div(
                                                :class =>
                                                    r.is_therapy ?
                                                        "font-semibold text-[var(--text)]" :
                                                        "font-medium text-[var(--text)]",
                                                r.name,
                                            ),
                                            Div(:class => "text-[10px] tv-muted", r.sub),
                                        ),
                                        Td(:class => "text-right whitespace-nowrap", r.ua1k),
                                        heat_ratio_cell("$(fmt2(r.v8_10k)) MB", r.v8_10k / 3.73; show_ratio = false),
                                        heat_ratio_cell("$(fmt2(r.ua10k)) MB", r.ua10k / 13.21; show_ratio = true),
                                        Td(:class => "text-right whitespace-nowrap", r.clr_ua),
                                        Td(:class => "text-right whitespace-nowrap", r.script10k),
                                    )
                                    for r in mem10k_rows
                                ]...,
                            ),
                        ),
                    ),
                    P(
                        :class => "text-xs tv-muted leading-relaxed",
                        "Notes: 1k Total UA values come from official krausest Chrome 158 runs (*Therapy --no-batch matched default 1k V8 heap at 2.05 MB). 10k V8 Heap, 10k Total UA, and Clear Total UA come from ",
                        c("benchmarks/run_keyed_cdp.mjs"),
                        " in Chrome 158. †Vue 3 schedules 10k DOM work asynchronously across microtasks, so Vue's 10k Framework Time column reports the official krausest trace value (38.4 ms).",
                    ),
                ),
                # ── Page Size & Multi-Island Scaling (SSR + Islands) ──
                Section(
                    :class => sec_cls,
                    H2(
                        :id => "ssr-islands",
                        :class => h2_cls,
                        "Page Size & Multi-Island Scaling (1 to 10 Islands)",
                    ),
                    p(
                        "Server-side rendering sends readable HTML right away while interactive islands wire up click handlers in the background. A single counter island favors Therapy.jl, while pages with many separate widgets favor frameworks that share one JavaScript runtime. To measure the exact crossover point, we built identical 40-section static pages (",
                        c("Cache-Control: no-store"),
                        ", 15 uncached Chrome 158 loads) with ",
                        Strong(:class => "text-[var(--text)]", "1, 3, 5, and 10 distinct counter islands"),
                        ", plus a page with ",
                        Strong(:class => "text-[var(--text)]", "10 reused instances"),
                        " of one Therapy.jl ",
                        c("@island"),
                        ".",
                    ),
                    render_bar_block(
                        "bench-bars-ssr",
                        "Total Gzipped Page Payload: 40 Static Sections + 1 Counter (plus 10 Shared)",
                        "Lower is smaller · Chrome 158 cold loads (n = 15) · benchmarks/results/ssr_islands.json",
                        ssr_bar_items;
                        hidden = false,
                    ),
                    Div(
                        :class => "tv-table-wrap",
                        Table(
                            :class => "tv-table tv-bench-table text-xs font-mono",
                            Thead(Tr(
                                Th(:class => "font-sans", "Framework & Mode"),
                                Th(:class => "text-right", "1 Island"),
                                Th(:class => "text-right", "3 Islands"),
                                Th(:class => "text-right", "5 Islands"),
                                Th(:class => "text-right", "10 Islands"),
                                Th(:class => "text-right", "Per Added"),
                                Th(:class => "text-right", "1-Island Ready"),
                                Th(:class => "text-right", "1st Click"),
                            )),
                            Tbody(
                                [
                                    Tr(
                                        :class => r.is_therapy ? "tv-row-highlight" : "",
                                        Td(
                                            :class => "font-sans whitespace-nowrap",
                                            Div(
                                                :class =>
                                                    r.is_therapy ?
                                                        "font-semibold text-[var(--text)]" :
                                                        "font-medium text-[var(--text)]",
                                                r.name,
                                            ),
                                            Div(:class => "text-[10px] tv-muted", r.sub),
                                        ),
                                        heat_ratio_cell("$(fmt2(r.n1)) KB", r.n1 / 3.25; show_ratio = false),
                                        heat_ratio_cell("$(fmt2(r.n3)) KB", r.n3 / 3.27; show_ratio = false),
                                        heat_ratio_cell("$(fmt2(r.n5)) KB", r.n5 / 3.28; show_ratio = false),
                                        heat_ratio_cell("$(fmt2(r.n10)) KB", r.n10 / 3.31; show_ratio = false),
                                        Td(:class => "text-right whitespace-nowrap tv-body", r.delta),
                                        Td(:class => "text-right whitespace-nowrap tv-body", r.ready1),
                                        Td(:class => "text-right whitespace-nowrap tv-body", r.click1),
                                    )
                                    for r in ssr_scaling_rows
                                ]...,
                            ),
                        ),
                    ),
                    Details(
                        :class => "tv-note",
                        Summary(
                            "Exact multi-island crossover, v0.5.0 shared runtime, and Qwik resumability",
                        ),
                        Div(
                            :class => "tv-note-body space-y-2.5 text-sm tv-body",
                            P(
                                Strong(:class => "text-[var(--text)]", "Measured crossover (6 to 7 distinct islands): "),
                                "In Therapy.jl v0.5.0, the 1-island page totals 3.25 KB gzipped (0.79 KB HTML + 0.97 KB shared runtime + 0.96 KB island loader + 0.53 KB ",
                                c(".wasm"),
                                "). Each additional ",
                                Strong(:class => "text-[var(--text)]", "distinct"),
                                " island adds ~1.52 KB gzipped (0.96 KB loader + 0.53 KB ",
                                c(".wasm"),
                                "), whereas Astro 5 adds only ~0.34 to 0.36 KB per island on Preact or SolidJS. As a result, Astro + Preact and Astro + SolidJS become smaller than Therapy.jl between 6 and 7 distinct islands (12.61 and 13.34 KB compared with 16.96 KB at 10 distinct islands). Therapy.jl stays smaller than Astro + Svelte 5 (19.14 KB) and Qwik 1.12 (24.36 KB*) through 10 distinct islands.",
                            ),
                            P(
                                Strong(:class => "text-[var(--text)]", "Reused islands stay flat: "),
                                "When a page mounts 10 independent instances of the same ",
                                c("@island"),
                                " component (such as repeated buttons or cards), Therapy.jl downloads the ",
                                c(".wasm"),
                                " and loader once and keeps total page size flat at 3.31 KB gzipped.",
                            ),
                            P(
                                Strong(:class => "text-[var(--text)]", "Qwik 1.12 resumability: "),
                                "Qwik skips startup work by serializing listener state into HTML (1.49 KB at 1 island) and prefetching its 22.43 KB core runtime in the background. Total transfer rises by only 0.05 KB per added island (23.92 to 24.36 KB*), though cold first-click latency was 106.6 to 131.2 ms in our uncached localhost run.",
                            ),
                        ),
                    ),
                ),
                # ── Cross-Browser Verification ──
                Section(
                    :class => sec_cls,
                    H2(
                        :id => "cross-browser",
                        :class => h2_cls,
                        "Cross-Browser WasmGC Verification (Chrome & WebKit / Safari)",
                    ),
                    p(
                        "To test beyond V8, we ran the keyed table suite across both ",
                        Strong(:class => "text-[var(--text)]", "Chromium 158 (V8)"),
                        " and ",
                        Strong(:class => "text-[var(--text)]", "WebKit 26.5 (Safari / JavaScriptCore)"),
                        " using an identical in-page timer (click through microtask flush and synchronous layout, 10 runs after 2 warmups, zero Playwright polling overhead). Therapy.jl v0.5.0 compiled and passed strict keyed ",
                        c("<tr>"),
                        " DOM identity checks natively on both engines. On WebKit 26.5, Therapy.jl stayed right in the leading cluster alongside VanillaJS, SolidJS, and Svelte 5, beating Leptos on 1k create, 1k replace, 10k create, and clear, while VanillaJS and SolidJS edged slightly ahead on 10k create (740 and 729 ms compared with 773.5 ms). Headless Firefox could not launch inside our sandboxed macOS automation runner, so Firefox timing remains untested here and can be run locally with ",
                        c("benchmarks/run_cross_browser.mjs"),
                        ".",
                    ),
                    Div(
                        :class => "tv-table-wrap",
                        Table(
                            :class => "tv-table tv-bench-table text-xs font-mono",
                            Thead(Tr(
                                Th(:class => "font-sans", "Framework (keyed verified)"),
                                Th(:class => "text-right", "Chrome 1k"),
                                Th(:class => "text-right", "Chrome Repl"),
                                Th(:class => "text-right", "Chrome Upd"),
                                Th(:class => "text-right", "Chrome 10k"),
                                Th(:class => "text-right", "WebKit 1k"),
                                Th(:class => "text-right", "WebKit Repl"),
                                Th(:class => "text-right", "WebKit Upd"),
                                Th(:class => "text-right", "WebKit 10k"),
                            )),
                            Tbody(
                                [
                                    Tr(
                                        :class => r.is_therapy ? "tv-row-highlight" : "",
                                        Td(
                                            :class =>
                                                r.is_therapy ?
                                                    "font-sans font-semibold text-[var(--text)] whitespace-nowrap" :
                                                    "font-sans font-medium text-[var(--text)] whitespace-nowrap",
                                            r.name,
                                        ),
                                        Td(:class => "text-right whitespace-nowrap", r.c1k * " ms"),
                                        Td(:class => "text-right whitespace-nowrap", r.cRepl * " ms"),
                                        Td(:class => "text-right whitespace-nowrap", r.cUpd * " ms"),
                                        Td(:class => "text-right whitespace-nowrap", r.c10k * " ms"),
                                        Td(:class => "text-right whitespace-nowrap", r.w1k * " ms"),
                                        Td(:class => "text-right whitespace-nowrap", r.wRepl * " ms"),
                                        Td(:class => "text-right whitespace-nowrap", r.wUpd * " ms"),
                                        Td(:class => "text-right whitespace-nowrap", r.w10k * " ms"),
                                    )
                                    for r in xb_rows
                                ]...,
                            ),
                        ),
                    ),
                ),
                # ── Adversarial Stress Tests ──
                Section(
                    :class => sec_cls,
                    H2(:id => "stress-tests", :class => h2_cls, "Adversarial Stress Tests"),
                    p(
                        "Standard benchmarks only tell part of the story. We designed four targeted stress workloads specifically to test where WebAssembly string boundaries, binary data encoding, and compile-time static analysis struggle (Chromium 149, ",
                        Strong(:class => "text-[var(--text)]", "15 trials"),
                        ", medians).",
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
                                        "WasmTarget reuses a cached UTF-16 scratch buffer (_codeUnitsCache) with zero per-call Wasm array allocations, cutting Therapy.jl CPU time from 0.89 ms down to 0.51 ms (within 4% of hand-written UTF-16 VanillaJS).",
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
                                        "Both VanillaJS and SolidJS finish slightly faster when nearly every row (940 to 999 DOM nodes) moves in a single frame.",
                                    ),
                                ),
                                Tr(
                                    Td(Strong(
                                        :class => "text-[var(--text)]",
                                        "Large Static vs Dynamic Reactive Graphs",
                                    )),
                                    Td(c("solid"), ": 1,000-node dynamic chain in 66.8 ms"),
                                    Td(
                                        "Growable bitset lifts the old 64-effect cap (65- and 130-effect islands pass); runtime loops unsupported",
                                    ),
                                    Td(
                                        "Therapy.jl tracks dirty effects with a growable multi-word bitset so large static islands (Cap65Island, Cap130Island) compile cleanly, while SolidJS wins whenever signals must be created dynamically inside runtime loops.",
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
                                        "WasmTarget: 240.4 KB gz",
                                        Br(),
                                        "(256.4 KB raw .wasm), 50.4 ms ready",
                                    ),
                                    Td(
                                        "WasmTarget stores constant numeric arrays in passive binary data segments (array.new_data) instead of initialization instructions, transferring 12.5% less compressed data than inline JavaScript numbers while starting 3.3 ms slower.",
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
                                "7+ Distinct Islands on One Page",
                            ),
                            P(
                                :class => "text-sm tv-body m-0",
                                Strong(:class => "text-[var(--text)]", "Astro 5 with Preact or SolidJS"),
                                " crosses below Therapy.jl in total download size between 6 and 7 distinct islands (12.61 and 13.34 KB compared with 16.96 KB at 10 distinct islands) because Astro shares one JavaScript runtime across every island, whereas Therapy.jl currently ships a separate ",
                                c(".wasm"),
                                " file and loader per distinct ",
                                c("@island"),
                                ".",
                            ),
                        ),
                        Div(
                            :class => "tv-stage p-5 space-y-2",
                            H3(
                                :class => "text-base font-semibold text-[var(--text)]",
                                "Table Bundle Size & First Paint",
                            ),
                            P(
                                :class => "text-sm tv-body m-0",
                                Strong(:class => "text-[var(--text)]", "VanillaJS, SolidJS, and Svelte 5"),
                                " all ship smaller bundles for the 10,000-row table (2.5, 4.5, and 9.7 KB compressed compared with 10.9 KB for Therapy.jl) and paint faster on cold startup (38.3 to 49.1 ms compared with 76.7 ms). Ahead-of-time Julia compilation also takes seconds per complex island.",
                            ),
                        ),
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
                                "Full-List Shuffles & WebKit 10k Edge",
                            ),
                            P(
                                :class => "text-sm tv-body m-0",
                                Strong(
                                    :class => "text-[var(--text)]",
                                    "VanillaJS and SolidJS",
                                ),
                                " stay slightly ahead when shuffling 1,000 existing DOM nodes in one frame (7.52 and 7.87 ms compared with 8.07 ms), edge slightly faster on WebKit 10k row creation (740 and 729 ms compared with 773.5 ms), and work on older browsers without requiring WasmGC and ",
                                c("wasm:js-string"),
                                ".",
                            ),
                        ),
                    ),
                ),
                # ── Reproduce From Scratch ──
                Section(
                    :class => sec_cls,
                    H2(:id => "reproduce", :class => h2_cls, "Reproduce From Scratch"),
                    p(
                        "Every benchmark island, official krausest submission, multi-island SSR runner, cross-browser runner, raw JSON output, and permanent differential fuzzer lives directly in public GitHub repositories:",
                    ),
                    CodeBlock(
                        """# 1. Build the keyed krausest benchmark island (default batched + per-row --no-batch)
julia --project=. benchmarks/krausest_island.jl
julia --project=. benchmarks/krausest_island.jl benchmarks/dist/krausest-perrow --no-batch

# 2. Verify all 9 keyed operations and strict <tr> DOM identity in Chromium
node benchmarks/verify_keyed_compliance.mjs benchmarks/dist/krausest

# 3. Run 10k total browser memory (measureUserAgentSpecificMemory) + ablation
node benchmarks/run_keyed_cdp.mjs --runs 10 --krausest-dir ../js-framework-benchmark

# 4. Run cross-browser verification (Chromium, WebKit, and Firefox locally)
node benchmarks/run_cross_browser.mjs --runs 10 --krausest-dir ../js-framework-benchmark

# 5. Run the 1/3/5/10 multi-island SSR scaling benchmark
julia --project=. benchmarks/ssr/build_therapy_ssr.jl
node benchmarks/run_ssr_islands.mjs --runs 15

# 6. Run the permanent differential fuzzer and adversarial island suites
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
                        P(:class => "tv-eyebrow m-0", "Source Files & Raw Results on GitHub"),
                        Ul(
                            :class => "list-disc pl-5 space-y-1.5 text-sm tv-body m-0",
                            Li(
                                A(
                                    :href => pr_url,
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "krausest/js-framework-benchmark PR #2181",
                                ),
                                ": official upstream keyed/therapy submission passing rebuild-ci (smoketest, isKeyed, checkCSP).",
                            ),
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
                                    :href => "$(gh_base)/benchmarks/run_keyed_cdp.mjs",
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "benchmarks/run_keyed_cdp.mjs",
                                ),
                                ", ",
                                A(
                                    :href => "$(gh_base)/benchmarks/run_ssr_islands.mjs",
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "run_ssr_islands.mjs",
                                ),
                                ", and ",
                                A(
                                    :href => "$(gh_base)/benchmarks/run_cross_browser.mjs",
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "run_cross_browser.mjs",
                                ),
                                ": Playwright benchmark harnesses for 10k total browser memory, 1/3/5/10 multi-island SSR scaling, and cross-browser verification.",
                            ),
                            Li(
                                A(
                                    :href => "$(gh_base)/benchmarks/results",
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "benchmarks/results/",
                                ),
                                ": raw JSON outputs for Chrome 158 official krausest, 10k CDP memory, multi-island SSR scaling, and Chromium/WebKit cross-browser runs.",
                            ),
                            Li(
                                A(
                                    :href => "$(gh_base)/test/test_keyed_for_fuzz.jl",
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "test/test_keyed_for_fuzz.jl",
                                ),
                                " & ",
                                A(
                                    :href => "$(gh_base)/test/test_adversarial_islands.jl",
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "test/test_adversarial_islands.jl",
                                ),
                                ": permanent seeded differential fuzzer and adversarial island test suites.",
                            ),
                        ),
                    ),
                    RawHtml(BENCH_TOGGLE_JS),
                ),
            ),
        )
    end
end
