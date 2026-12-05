# Therapy.jl Reproducible Benchmarks

This directory contains every benchmark application, measurement script, and raw JSON result behind the [Therapy.jl Benchmarks](https://grouptherapyorg.github.io/Therapy.jl/benchmarks/) page.

- **Official `krausest/js-framework-benchmark` submission:** [PR #2181 (`frameworks/keyed/therapy`)](https://github.com/krausest/js-framework-benchmark/pull/2181)
- **Recorded results (Chrome `158.0.8127.108` & WebKit `26.5`, macOS arm64 Apple Silicon, Therapy.jl `v0.5.0` + WasmTarget.jl `v0.8.0`):**
  - [`results/krausest_official_chrome158.json`](results/krausest_official_chrome158.json): Full official `webdriver-ts` suite (total frame duration + framework execution time excluding layout/paint + official `measureUserAgentSpecificMemory()` + compressed/uncompressed bundle size + first paint) across 8 frameworks (`vanillajs`, `therapy`, `solid`, `svelte`, `netwasm-ui`, `vue`, `leptos`, `react-hooks`).
  - [`results/keyed_cdp.json`](results/keyed_cdp.json): Extended Chrome DevTools Protocol run measuring both V8 `JSHeapUsedSize` and total browser memory (`performance.measureUserAgentSpecificMemory()`) at **10,000 rows**, plus Therapy.jl batched vs `--no-batch` ablation.
  - [`results/ssr_islands.json`](results/ssr_islands.json): 40-section static page + 1, 3, 5, and 10 distinct interactive islands (plus 10 shared instances of one `@island`) comparing Therapy.jl `v0.5.0`, Astro 5 (Preact, SolidJS, Svelte 5), and Qwik 1.12.
  - [`results/cross_browser.json`](results/cross_browser.json): Cross-browser keyed WasmGC verification and click-to-layout timings across Chromium (V8) and WebKit (Safari / JavaScriptCore).

## Quick Start

From the `Therapy.jl` repository root:

```bash
# 1. Build the keyed krausest benchmark island (external .wasm + streaming loader)
julia --project=. benchmarks/krausest_island.jl

# Optional: build the general per-row variant (no batch packing) or -O3 variant
julia --project=. benchmarks/krausest_island.jl benchmarks/dist/krausest-perrow --no-batch
julia --project=. benchmarks/krausest_island.jl benchmarks/dist/krausest-o3 --o3

# 2. Verify all 9 keyed operations + strict <tr> DOM node identity in Chromium
node benchmarks/verify_keyed_compliance.mjs benchmarks/dist/krausest

# 3. Run the 10k-row total browser memory (measureUserAgentSpecificMemory) + ablation runner
node benchmarks/run_keyed_cdp.mjs --runs 10 --krausest-dir ../js-framework-benchmark

# 4. Run cross-browser WasmGC verification (Chromium, WebKit, and Firefox when available)
node benchmarks/run_cross_browser.mjs --runs 10 --krausest-dir ../js-framework-benchmark

# 5. Build and run the 1/3/5/10 multi-island SSR scaling benchmark
julia --project=. benchmarks/ssr/build_therapy_ssr.jl
(cd benchmarks/ssr/astro && npm install && npm run build)
(cd benchmarks/ssr/qwik && npm install && npm run build)
node benchmarks/run_ssr_islands.mjs --runs 15
```

## Official `krausest/js-framework-benchmark` Reproduction

Using [PR #2181](https://github.com/krausest/js-framework-benchmark/pull/2181):

```bash
# Verify smoketest, strict keyed DOM compliance (isKeyed), and CSP checks
npm run rebuild-ci keyed/therapy

# Run the full official webdriver-ts suite (CPU, Memory, and Size/Startup)
cd webdriver-ts
npm run bench -- --headless --framework keyed/therapy keyed/vanillajs keyed/solid keyed/svelte keyed/netwasm-ui keyed/vue keyed/leptos keyed/react-hooks
```

## Methodology & Fairness Guarantees

1. **Official `krausest/js-framework-benchmark` runner:** Headline keyed table numbers come directly from upstream `webdriver-ts` (Playwright headless Chrome `158.0.8127.108`, macOS arm64 Apple Silicon) with official CPU throttling (`2x` to `4x` on fast operations), 15 iterations per test (25 on row selection), official weighted geometric mean weights, and official `performance.measureUserAgentSpecificMemory()` accounting (which captures V8 JS heap, WasmGC objects, Blink DOM nodes, and Rust/C# linear WebAssembly memory together).
2. **Strict keyed DOM identity:** Every build passes both upstream `isKeyed` and `verify_keyed_compliance.mjs`: `swap rows` moves the physical `<tr>` nodes, `partial update` mutates zero `<tr>` identities, `replace 1k` with disjoint IDs allocates fresh `<tr>` nodes, and `select row` maintains a single `tr.danger` class in O(1).
3. **No static string lookup tables:** Row labels are freshly allocated runtime Julia `String`s (`adj * " " * colour * " " * noun`) converted dynamically across WasmGC via `wasm:js-string.fromCharCodeArray`.
4. **Both general per-row and batched variants reported:** `run_keyed_cdp.mjs` compares default batched output with `--no-batch` side by side (`13.45 MB` vs `13.34 MB` at 10k rows; `14.08 ms` vs `14.21 ms` 10k framework execution time), showing performance does not rely on benchmark-specific batching.

## Permanent Differential Fuzzer & Adversarial Suite

Therapy.jl also ships permanent correctness and stress suites inside `test/`:

- [`test/test_keyed_for_fuzz.jl`](../test/test_keyed_for_fuzz.jl): Seeded differential fuzzer running randomized mutations (`create`, `replace`, `append`, `partial_update`, multibyte UTF-8/Emoji updates, `swap`, Fisher-Yates `shuffle`, `reverse`, `clear`, delegated `select`, delegated `remove`) across both batched and per-row builds plus multi-slot structs, asserting exact DOM text, selection state, and 0 spuriously recreated `<tr>` nodes compared with a reference Julia model.
- [`test/test_adversarial_islands.jl`](../test/test_adversarial_islands.jl): Verifies multi-word effect bitsets (65 and 130 effects in one island), mixed signal + sibling text binding preservation, `:eager` / `:idle` / `:visible` hydration strategies, diamond memo caching, external `.wasm` streaming, and `preview()` HTTP `.wasm` MIME delivery.

Run the entire suite with:

```bash
julia --project=. -e 'using Pkg; Pkg.test()'
```
