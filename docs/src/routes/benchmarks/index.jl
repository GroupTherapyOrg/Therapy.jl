let BENCH_TOGGLE_JS = """<script data-therapy-rerun>(function(){
  var btnFrame = document.getElementById('bench-mode-frame');
  var btnCpu = document.getElementById('bench-mode-cpu');
  var panelFrame = document.getElementById('bench-panel-frame');
  var panelCpu = document.getElementById('bench-panel-cpu');
  if (!btnFrame || !btnCpu || btnFrame.dataset.bound) return;
  btnFrame.dataset.bound = '1';
  function setMode(mode) {
    var isFrame = mode === 'frame';
    panelFrame.style.display = isFrame ? '' : 'none';
    panelCpu.style.display = isFrame ? 'none' : '';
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
            ("keyed-reactivity", "Keyed DOM Reactivity"),
            ("ssr-islands", "SSR & Islands Payload"),
            ("stress-tests", "Adversarial Stress Tests"),
            ("trade-offs", "Where Others Beat Therapy"),
            ("reproduce", "Reproduce From Scratch"),
        ]

        gh_base = "https://github.com/GroupTherapyOrg/Therapy.jl/blob/main"

        metric_card(eyebrow, value, sub) = Div(
            :class => "tv-stage p-5 space-y-1.5",
            P(:class => "tv-eyebrow", eyebrow),
            P(:class => "tv-display text-3xl sm:text-4xl", value),
            P(:class => "text-xs tv-muted leading-relaxed m-0", sub),
        )

        # Table 1a: Total Frame Duration (click -> paint, ms, median +/- IQR, n = 15)
        frame_rows = [
            (
                "vanillajs",
                "JS (keyed baseline)",
                "20.5 +/- 0.5",
                "22.8 +/- 0.7",
                "6.8 +/- 0.8",
                "5.8 +/- 0.6",
                "7.1 +/- 0.4",
                "6.9 +/- 0.9",
                "221.4 +/- 9.3",
                "25.1 +/- 2.3",
                "6.2 +/- 0.2",
                "1.06x",
                "1.98 / 3.35 / 1.81",
                "2.96 KB",
                false,
                "tv-heat-best",
            ),
            (
                "Therapy.jl v0.4 (general per-row, -Os)",
                "Julia -> WasmGC",
                "21.8 +/- 1.3",
                "24.2 +/- 2.5",
                "6.8 +/- 0.5",
                "5.5 +/- 0.5",
                "7.2 +/- 0.2",
                "6.7 +/- 1.1",
                "228.4 +/- 11.4",
                "23.9 +/- 2.6",
                "6.1 +/- 0.3",
                "1.06x",
                "2.04 / 3.51 / 2.08",
                "11.09 KB (8.24 wasm)",
                true,
                "tv-heat-best",
            ),
            (
                "Therapy.jl v0.4 (batched, -O3)",
                "Julia -> WasmGC",
                "21.5 +/- 0.8",
                "23.4 +/- 1.5",
                "6.5 +/- 0.8",
                "5.5 +/- 0.8",
                "6.9 +/- 0.5",
                "6.8 +/- 1.1",
                "234.0 +/- 13.1",
                "25.7 +/- 2.3",
                "5.9 +/- 0.6",
                "1.06x",
                "2.05 / 3.88 / 2.08",
                "11.69 KB (8.83 wasm)",
                true,
                "tv-heat-best",
            ),
            (
                "SolidJS v1.9.3",
                "JS (fine-grained)",
                "21.2 +/- 0.3",
                "24.3 +/- 0.4",
                "7.0 +/- 0.2",
                "5.3 +/- 0.6",
                "7.2 +/- 0.8",
                "6.7 +/- 1.1",
                "246.2 +/- 9.0",
                "26.3 +/- 0.5",
                "5.8 +/- 0.3",
                "1.07x",
                "2.80 / 10.89 / 1.92",
                "4.88 KB",
                false,
                "tv-heat-best",
            ),
            (
                "Therapy.jl v0.4 (batched, -Os)",
                "Julia -> WasmGC",
                "20.9 +/- 0.4",
                "23.4 +/- 0.4",
                "6.8 +/- 0.3",
                "5.6 +/- 0.4",
                "7.3 +/- 0.3",
                "7.5 +/- 1.3",
                "230.5 +/- 13.6",
                "26.4 +/- 2.5",
                "6.2 +/- 0.2",
                "1.09x",
                "2.05 / 3.88 / 2.08",
                "11.64 KB (8.78 wasm)",
                true,
                "tv-heat-best",
            ),
            (
                "Svelte v5.42.1",
                "JS (runes)",
                "23.1 +/- 0.6",
                "26.8 +/- 0.4",
                "6.7 +/- 0.3",
                "5.6 +/- 0.6",
                "7.3 +/- 0.3",
                "6.5 +/- 0.9",
                "243.0 +/- 11.6",
                "27.8 +/- 2.1",
                "5.2 +/- 1.0",
                "1.09x",
                "2.97 / 11.23 / 2.08",
                "10.62 KB",
                false,
                "tv-heat-best",
            ),
            (
                "Leptos v0.7.0",
                "Rust -> Wasm",
                "25.7 +/- 0.3",
                "31.9 +/- 1.9",
                "6.7 +/- 0.5",
                "5.1 +/- 0.7",
                "7.2 +/- 0.1",
                "6.2 +/- 0.6",
                "280.5 +/- 12.5",
                "29.7 +/- 1.8",
                "6.1 +/- 0.4",
                "1.15x",
                "2.64 / 8.83* / 3.93",
                "62.74 KB (58.84 wasm)",
                false,
                "tv-heat-mid",
            ),
            (
                "Vue v3.5.39",
                "JS (VDOM + reactive)",
                "26.9 +/- 1.3",
                "29.5 +/- 1.7",
                "6.7 +/- 0.4",
                "5.4 +/- 0.3",
                "7.3 +/- 0.7",
                "6.6 +/- 0.2",
                "282.6 +/- 8.2",
                "30.7 +/- 1.4",
                "5.8 +/- 0.5",
                "1.16x",
                "3.97 / 19.71 / 2.25",
                "25.54 KB",
                false,
                "tv-heat-mid",
            ),
            (
                "React v19.0.0 (hooks)",
                "JS (VDOM)",
                "27.6 +/- 1.4",
                "32.6 +/- 2.4",
                "6.9 +/- 0.7",
                "5.5 +/- 0.5",
                "22.8 +/- 0.4",
                "6.7 +/- 0.6",
                "458.6 +/- 17.2",
                "32.1 +/- 1.8",
                "6.0 +/- 0.8",
                "1.43x",
                "4.38 / 21.54 / 4.95",
                "59.89 KB",
                false,
                "tv-heat-slow",
            ),
        ]

        # Table 1b: Script / Wasm CPU Only (ms, excluding Chrome paint floor, n = 15)
        cpu_rows = [
            (
                "Therapy.jl v0.4 (batched, -Os)",
                "1.58 +/- 0.02",
                "3.40 +/- 0.22",
                "0.15 +/- 0.02",
                "0.05 +/- 0.00",
                "0.09 +/- 0.01",
                "0.10 +/- 0.01",
                "15.71 +/- 0.48",
                "1.51 +/- 0.04",
                "1.96 +/- 0.14",
                "1.06x",
                true,
                "tv-heat-best",
            ),
            (
                "Therapy.jl v0.4 (general per-row, -Os)",
                "1.62 +/- 0.05",
                "3.65 +/- 0.12",
                "0.15 +/- 0.03",
                "0.05 +/- 0.00",
                "0.09 +/- 0.00",
                "0.10 +/- 0.01",
                "15.85 +/- 0.32",
                "1.57 +/- 0.04",
                "1.99 +/- 0.26",
                "1.08x",
                true,
                "tv-heat-best",
            ),
            (
                "Therapy.jl v0.4 (batched, -O3)",
                "1.54 +/- 0.07",
                "3.35 +/- 0.26",
                "0.16 +/- 0.01",
                "0.05 +/- 0.01",
                "0.09 +/- 0.01",
                "0.11 +/- 0.01",
                "15.31 +/- 0.70",
                "1.53 +/- 0.06",
                "2.17 +/- 0.32",
                "1.08x",
                true,
                "tv-heat-best",
            ),
            (
                "vanillajs (keyed)",
                "1.55 +/- 0.04",
                "3.24 +/- 0.18",
                "0.15 +/- 0.01",
                "0.07 +/- 0.01",
                "0.06 +/- 0.00",
                "0.13 +/- 0.01",
                "15.88 +/- 0.50",
                "1.63 +/- 0.05",
                "2.01 +/- 0.16",
                "1.09x",
                false,
                "tv-heat-best",
            ),
            (
                "SolidJS v1.9.3",
                "2.37 +/- 0.05",
                "4.91 +/- 0.19",
                "0.23 +/- 0.01",
                "0.17 +/- 0.01",
                "0.28 +/- 0.04",
                "0.18 +/- 0.01",
                "23.10 +/- 0.86",
                "2.76 +/- 0.10",
                "2.36 +/- 0.15",
                "1.91x",
                false,
                "tv-heat-mid",
            ),
            (
                "Svelte v5.42.1",
                "2.90 +/- 0.06",
                "5.99 +/- 0.21",
                "0.32 +/- 0.01",
                "0.43 +/- 0.04",
                "0.33 +/- 0.02",
                "0.28 +/- 0.02",
                "26.31 +/- 0.68",
                "3.21 +/- 0.19",
                "2.45 +/- 0.11",
                "2.55x",
                false,
                "tv-heat-mid",
            ),
            (
                "Leptos v0.7.0 (Rust/Wasm)",
                "5.53 +/- 0.14",
                "11.12 +/- 0.94",
                "0.27 +/- 0.02",
                "0.14 +/- 0.02",
                "0.13 +/- 0.01",
                "0.19 +/- 0.01",
                "55.40 +/- 2.63",
                "6.42 +/- 0.10",
                "3.46 +/- 0.26",
                "2.67x",
                false,
                "tv-heat-mid",
            ),
            (
                "Vue v3.5.39",
                "6.49 +/- 0.22",
                "8.23 +/- 0.42",
                "0.55 +/- 0.03",
                "0.30 +/- 0.01",
                "0.37 +/- 0.04",
                "1.10 +/- 0.03",
                "48.70 +/- 1.50",
                "5.25 +/- 0.24",
                "3.23 +/- 0.11",
                "4.05x",
                false,
                "tv-heat-slow",
            ),
            (
                "React v19.0.0 (hooks)",
                "7.46 +/- 0.30",
                "12.01 +/- 1.10",
                "0.94 +/- 0.06",
                "0.51 +/- 0.02",
                "4.54 +/- 0.22",
                "0.55 +/- 0.01",
                "225.70 +/- 6.63",
                "7.60 +/- 0.29",
                "3.98 +/- 0.64",
                "7.46x",
                false,
                "tv-heat-slow",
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
                    P(:class => "tv-eyebrow", "Benchmarks · Chromium 149 · n = 15 trials"),
                    H1(
                        :class => "tv-display text-4xl sm:text-5xl",
                        "Benchmarks & Trade-Offs",
                    ),
                    P(
                        :class => "tv-lede max-w-3xl",
                        "Therapy.jl compiles interactive ",
                        c("@island"),
                        " components from pure Julia to WasmGC while keeping everything outside an island as zero-JS HTML. Below are the full ",
                        Strong(:class => "text-[var(--text)]", "n = 15"),
                        " measurements alongside unmodified upstream peers, plus the workloads where other frameworks clearly win.",
                    ),
                    Div(
                        :class => "grid grid-cols-1 sm:grid-cols-3 gap-4 pt-2",
                        metric_card(
                            "Keyed Frame Geomean",
                            "1.06x",
                            "Tied with vanillajs on krausest (n = 15, Chrome 149) with strict keyed DOM identity.",
                        ),
                        metric_card(
                            "SSR + Island Transfer",
                            "2.63 KB",
                            "Gzipped total for 40 static sections + 1 Counter island (0.79 KB HTML + 1.30 KB JS + 0.53 KB Wasm).",
                        ),
                        metric_card(
                            "10,000-Row V8 Heap",
                            "3.51 MB",
                            "Includes both JS and WasmGC memory: 3.1x smaller than SolidJS and 6.1x smaller than React 19.",
                        ),
                    ),
                ),
                # ── Keyed DOM Reactivity ──
                Section(
                    :class => sec_cls,
                    H2(:id => "keyed-reactivity", :class => h2_cls, "Keyed DOM Reactivity"),
                    p(
                        "Measured on macOS arm64 (Apple Silicon) against unmodified official ",
                        A(
                            :href => "https://github.com/krausest/js-framework-benchmark",
                            :target => "_blank",
                            :class => "tv-link",
                            "krausest/js-framework-benchmark",
                        ),
                        " builds of VanillaJS, SolidJS 1.9.3, Svelte 5.42.1, Vue 3.5.39, Leptos 0.7.0, and React 19.0.0 on the exact same Chromium 149 binary via CDP traces (",
                        c("EventDispatch"),
                        " to final ",
                        c("Paint"),
                        "). Every value reports ",
                        Strong(
                            :class => "text-[var(--text)]",
                            "median +/- IQR (Q75 - Q25)",
                        ),
                        " across 15 fresh browser contexts per operation with forced GC before each run. Lower is better.",
                    ),
                    Div(
                        :class => "flex flex-wrap items-center gap-2 pt-1",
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
                    # Panel 1: Total Frame Duration
                    Div(
                        :id => "bench-panel-frame",
                        :class => "tv-table-wrap",
                        Table(
                            :class => "tv-table text-xs font-mono",
                            Thead(Tr(
                                Th("Framework"),
                                Th("create 1k"),
                                Th("replace 1k"),
                                Th("update 10th"),
                                Th("select"),
                                Th("swap"),
                                Th("remove"),
                                Th("create 10k"),
                                Th("append 1k"),
                                Th("clear"),
                                Th("GeoMean"),
                                Th("Heap 1k/10k/Clr (MB)"),
                                Th("Transfer (gzip)"),
                            )),
                            Tbody([
                                Tr(
                                    :class => r[15] ? "tv-row-highlight" : "",
                                    Td(
                                        :class => "font-sans whitespace-nowrap",
                                        Div(
                                            :class => "font-semibold text-[var(--text)]",
                                            r[1],
                                        ),
                                        Div(:class => "text-[11px] tv-muted", r[2]),
                                    ),
                                    Td(:class => "whitespace-nowrap", r[3]),
                                    Td(:class => "whitespace-nowrap", r[4]),
                                    Td(:class => "whitespace-nowrap", r[5]),
                                    Td(:class => "whitespace-nowrap", r[6]),
                                    Td(:class => "whitespace-nowrap", r[7]),
                                    Td(:class => "whitespace-nowrap", r[8]),
                                    Td(:class => "whitespace-nowrap", r[9]),
                                    Td(:class => "whitespace-nowrap", r[10]),
                                    Td(:class => "whitespace-nowrap", r[11]),
                                    Td(:class => "whitespace-nowrap $(r[16])", r[12]),
                                    Td(:class => "whitespace-nowrap", r[13]),
                                    Td(:class => "whitespace-nowrap", r[14]),
                                )
                                for r in frame_rows
                            ]...),
                        ),
                    ),
                    # Panel 2: Script / Wasm CPU Only
                    Div(
                        :id => "bench-panel-cpu",
                        :style => "display:none",
                        :class => "tv-table-wrap",
                        Table(
                            :class => "tv-table text-xs font-mono",
                            Thead(Tr(
                                Th("Framework"),
                                Th("create 1k"),
                                Th("replace 1k"),
                                Th("update 10th"),
                                Th("select"),
                                Th("swap"),
                                Th("remove"),
                                Th("create 10k"),
                                Th("append 1k"),
                                Th("clear"),
                                Th("Script GeoMean"),
                            )),
                            Tbody([
                                Tr(
                                    :class => r[12] ? "tv-row-highlight" : "",
                                    Td(
                                        :class =>
                                            "font-sans font-semibold text-[var(--text)] whitespace-nowrap",
                                        r[1],
                                    ),
                                    Td(:class => "whitespace-nowrap", r[2]),
                                    Td(:class => "whitespace-nowrap", r[3]),
                                    Td(:class => "whitespace-nowrap", r[4]),
                                    Td(:class => "whitespace-nowrap", r[5]),
                                    Td(:class => "whitespace-nowrap", r[6]),
                                    Td(:class => "whitespace-nowrap", r[7]),
                                    Td(:class => "whitespace-nowrap", r[8]),
                                    Td(:class => "whitespace-nowrap", r[9]),
                                    Td(:class => "whitespace-nowrap", r[10]),
                                    Td(:class => "whitespace-nowrap $(r[13])", r[11]),
                                )
                                for r in cpu_rows
                            ]...),
                        ),
                    ),
                    Details(
                        :class => "tv-note",
                        Summary(
                            "Fairness rules, strict keyed identity, and memory accounting",
                        ),
                        Div(
                            :class => "tv-note-body space-y-2.5 text-sm tv-body",
                            P(
                                Strong(
                                    :class => "text-[var(--text)]",
                                    "Strict keyed DOM identity: ",
                                ),
                                "Every Therapy.jl build passes full keyed compliance checks. Swapping rows physically moves the existing ",
                                c("<tr>"),
                                " nodes rather than recycling text, partial updates mutate zero row identities, replacing 1,000 rows with disjoint IDs allocates fresh ",
                                c("<tr>"),
                                " elements, and row labels are freshly allocated runtime Julia ",
                                c("String"),
                                " values (no static lookup table).",
                            ),
                            P(
                                Strong(
                                    :class => "text-[var(--text)]",
                                    "General per-row vs batched: ",
                                ),
                                "Both ",
                                c("general per-row"),
                                " (zero batch packing, 1.06x total / 1.08x script) and ",
                                c("batched"),
                                " variants are reported side by side. The speed comes from zero-allocation WasmGC keyed reconciliation, ",
                                c("<template>"),
                                " cloning, and O(1) ",
                                c("create_selector"),
                                " updates.",
                            ),
                            P(
                                Strong(
                                    :class => "text-[var(--text)]",
                                    "*Heap accounting note: ",
                                ),
                                "Because WasmGC objects live on the V8 managed heap, CDP ",
                                c("JSHeapUsedSize"),
                                " includes both JS and WasmGC memory for Therapy.jl (3.51 MB at 10,000 rows, returning to 2.08 MB on clear). For Leptos (linear-memory Wasm), 8.83 MB reflects JS ",
                                c("wasm-bindgen"),
                                " handles only and excludes Rust's linear Wasm memory.",
                            ),
                        ),
                    ),
                ),
                # ── SSR & Islands Payload ──
                Section(
                    :class => sec_cls,
                    H2(
                        :id => "ssr-islands",
                        :class => h2_cls,
                        "SSR & Islands Startup and Payload",
                    ),
                    p(
                        "Identical semantic page containing 40 server-rendered static ",
                        c("<article>"),
                        " sections (~136 DOM nodes) plus 1 interactive Counter island. Built with each framework's official production toolchain and measured across 15 empty-cache cold loads (",
                        c("Cache-Control: no-store"),
                        ").",
                    ),
                    Div(
                        :class => "tv-table-wrap",
                        Table(
                            :class => "tv-table text-xs font-mono",
                            Thead(Tr(
                                Th("Framework & Strategy"),
                                Th("SSR HTML (gzip)"),
                                Th("Client JS+Wasm (gzip)"),
                                Th("Total Page (gzip)"),
                                Th("FCP (ms)"),
                                Th("Hydrated (ms)"),
                                Th("1st Click (ms)"),
                            )),
                            Tbody(
                                Tr(
                                    :class => "tv-row-highlight",
                                    Td(
                                        :class =>
                                            "font-sans font-semibold text-[var(--text)] whitespace-nowrap",
                                        "Therapy.jl v0.4 (external .wasm, eager)",
                                    ),
                                    Td("0.79 KB"),
                                    Td("1.83 KB (1.30 JS + 0.53 Wasm)"),
                                    Td(:class => "tv-heat-best", "2.63 KB"),
                                    Td("68"),
                                    Td("58.8 +/- 4.1"),
                                    Td("17.7 +/- 1.4"),
                                ),
                                Tr(
                                    Td(
                                        :class => "font-sans whitespace-nowrap",
                                        "Astro 5 + Preact (client:load)",
                                    ),
                                    Td("2.31 KB"),
                                    Td("7.13 KB"),
                                    Td(:class => "tv-heat-mid", "9.44 KB (3.6x)"),
                                    Td("72"),
                                    Td("63.3 +/- 4.8"),
                                    Td("19.2 +/- 2.1"),
                                ),
                                Tr(
                                    Td(
                                        :class => "font-sans whitespace-nowrap",
                                        "Astro 5 + SolidJS (client:load)",
                                    ),
                                    Td("2.51 KB"),
                                    Td("7.58 KB"),
                                    Td(:class => "tv-heat-mid", "10.09 KB (3.8x)"),
                                    Td("68"),
                                    Td("60.7 +/- 3.5"),
                                    Td("21.5 +/- 2.4"),
                                ),
                                Tr(
                                    Td(
                                        :class => "font-sans whitespace-nowrap",
                                        "Astro 5 + Svelte 5 (client:load)",
                                    ),
                                    Td("2.32 KB"),
                                    Td("13.11 KB"),
                                    Td(:class => "tv-heat-mid", "15.43 KB (5.9x)"),
                                    Td("64"),
                                    Td("58.2 +/- 3.8"),
                                    Td("15.6 +/- 1.9"),
                                ),
                                Tr(
                                    Td(
                                        :class => "font-sans whitespace-nowrap",
                                        "Qwik 1.12 (Resumable SSR)",
                                    ),
                                    Td("1.50 KB (incl. Qwikloader)"),
                                    Td("22.38 KB* (prefetched, 0 ms eager exec)"),
                                    Td(:class => "tv-heat-slow", "23.87 KB (9.1x)"),
                                    Td("72"),
                                    Td("64.9 +/- 4.2"),
                                    Td("28.7 +/- 3.1"),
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
                                "Qwik's inline Qwikloader is ~1.5 KB gzipped and executes zero application hydration JS on load. Its default production build speculatively prefetches the core runtime (18.74 KB gzipped) in the background while deferring execution until interaction. On large pages with dozens of unclicked widgets, resumability avoids hydration work completely.",
                            ),
                            P(
                                Strong(:class => "text-[var(--text)]", "Astro 5: "),
                                "For a single island, Therapy.jl's 545-byte gzipped ",
                                c(".wasm"),
                                " yields a 3.6x to 5.9x smaller total transfer than Astro + Preact, Solid, or Svelte. On pages with 10+ distinct islands, Astro deduplicates one shared JS framework runtime across every island, whereas Therapy.jl currently emits a standalone ",
                                c(".wasm"),
                                " module per ",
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
                        "To avoid cherry-picking favorable benchmarks, we ran four adversarial workloads specifically designed to expose WasmGC and static compilation limits (Chrome 149, ",
                        Strong(:class => "text-[var(--text)]", "n = 15"),
                        ").",
                    ),
                    Div(
                        :class => "tv-table-wrap",
                        Table(
                            :class => "tv-table text-sm",
                            Thead(Tr(
                                Th("Workload"),
                                Th("Peer Result"),
                                Th("Therapy.jl Result"),
                                Th("Honest Assessment"),
                            )),
                            Tbody(
                                Tr(
                                    Td(Strong(
                                        :class => "text-[var(--text)]",
                                        "1,000-row Multibyte UTF-8 & Emoji Churn",
                                    )),
                                    Td(
                                        c("vanillajs"),
                                        ": 0.44 ms CPU",
                                        Br(),
                                        c("solid"),
                                        ": 1.09 ms CPU",
                                    ),
                                    Td("0.89 ms CPU (15.57 ms total)"),
                                    Td(
                                        "VanillaJS wins script by 2.02x (native UTF-16 avoids UTF-8 transcoding). Therapy still edges SolidJS by 18% on script.",
                                    ),
                                ),
                                Tr(
                                    Td(Strong(
                                        :class => "text-[var(--text)]",
                                        "1,000-row Fisher-Yates Shuffle & Full Reverse",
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
                                        "Both VanillaJS and SolidJS beat Therapy on total frame time when ~940 to 999 DOM nodes move in a single commit.",
                                    ),
                                ),
                                Tr(
                                    Td(Strong(
                                        :class => "text-[var(--text)]",
                                        "Large Static & Dynamic Reactive Graphs",
                                    )),
                                    Td(c("solid"), ": 1,000-node dynamic chain in 66.8 ms"),
                                    Td(
                                        "v0.4 lifts 64-effect cap (65 and 130+ effects pass); dynamic runtime loops unsupported",
                                    ),
                                    Td(
                                        "Therapy's multi-word bitset handles large static islands, but SolidJS wins when graphs are created dynamically inside loops.",
                                    ),
                                ),
                                Tr(
                                    Td(Strong(
                                        :class => "text-[var(--text)]",
                                        "Large Embedded Data (32k Float64 LUT)",
                                    )),
                                    Td("Pure JS: 115.9 KB gz, 89.5 ms ready"),
                                    Td("WasmTarget v0.6: 317.1 KB gz, 143.2 ms ready"),
                                    Td(
                                        "Pure JS wins on large constant numeric arrays until WasmTarget ships passive array.new_data segments.",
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
                        "Pick the right tool for the workload. Here is where mature JS and Rust frameworks outperform Therapy.jl today:",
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
                                " when your app dynamically allocates hundreds or thousands of signals, memos, or subscriptions at runtime inside arbitrary loops. Therapy.jl requires statically analyzable island graphs.",
                            ),
                        ),
                        Div(
                            :class => "tv-stage p-5 space-y-2",
                            H3(
                                :class => "text-base font-semibold text-[var(--text)]",
                                "Large Embedded Numeric Tables",
                            ),
                            P(
                                :class => "text-sm tv-body m-0",
                                "For islands bundling tens of thousands of constant floats directly in code, ",
                                Strong(:class => "text-[var(--text)]", "plain JS bundles"),
                                " currently compress ~2.7x smaller and start ~54 ms faster until WasmTarget adopts passive ",
                                c("array.new_data"),
                                " data segments.",
                            ),
                        ),
                        Div(
                            :class => "tv-stage p-5 space-y-2",
                            H3(
                                :class => "text-base font-semibold text-[var(--text)]",
                                "Heavy Multibyte UTF-8 Churn & Full Shuffles",
                            ),
                            P(
                                :class => "text-sm tv-body m-0",
                                Strong(
                                    :class => "text-[var(--text)]",
                                    "VanillaJS and SolidJS",
                                ),
                                " operate directly on V8's native UTF-16 strings without UTF-8 transcoding, running ~2x faster CPU on emoji/CJK text churn and slightly faster total frame times on 1,000-row random shuffles.",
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
                                " shares a single JS runtime across 10+ islands on one page, and ",
                                Strong(:class => "text-[var(--text)]", "Qwik"),
                                " executes zero hydration JS on load for huge pages full of unclicked widgets. Therapy.jl compiles one standalone ",
                                c(".wasm"),
                                " per island.",
                            ),
                        ),
                    ),
                ),
                # ── Reproduce From Scratch ──
                Section(
                    :class => sec_cls,
                    H2(:id => "reproduce", :class => h2_cls, "Reproduce From Scratch"),
                    p(
                        "Every benchmark island, keyed DOM compliance verifier, and permanent differential fuzzer lives directly in the Therapy.jl repository so anyone can build, audit, and verify every number locally:",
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
                        "The keyed list pattern used in the benchmark requires zero manual DOM code. Direct ",
                        c("row.id"),
                        " captures inside event handlers rewrite automatically to delegated listeners:",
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
                                ": full reproduction guide and methodology notes.",
                            ),
                            Li(
                                A(
                                    :href => "$(gh_base)/benchmarks/krausest_island.jl",
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "benchmarks/krausest_island.jl",
                                ),
                                ": standalone keyed WasmGC benchmark island and builder.",
                            ),
                            Li(
                                A(
                                    :href =>
                                        "$(gh_base)/benchmarks/verify_keyed_compliance.mjs",
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "benchmarks/verify_keyed_compliance.mjs",
                                ),
                                ": Playwright verifier for all 9 keyed operations and strict DOM node identity.",
                            ),
                            Li(
                                A(
                                    :href => "$(gh_base)/test/test_keyed_for_fuzz.jl",
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "test/test_keyed_for_fuzz.jl",
                                ),
                                ": permanent seeded differential fuzzer (480 randomized steps + UTF-8/Emoji + multi-slot structs).",
                            ),
                            Li(
                                A(
                                    :href => "$(gh_base)/test/test_adversarial_islands.jl",
                                    :target => "_blank",
                                    :class => "tv-link",
                                    "test/test_adversarial_islands.jl",
                                ),
                                ": adversarial tests for 65/130-effect bitsets, mixed sibling text, hydration strategies, memo diamonds, and preview().",
                            ),
                        ),
                    ),
                    RawHtml(BENCH_TOGGLE_JS),
                ),
            ),
        )
    end
end
