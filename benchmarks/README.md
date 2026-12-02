# Therapy.jl Reproducible Benchmarks

This directory contains the standalone benchmark island and compliance harness used to produce the published performance numbers on the [Therapy.jl Benchmarks](https://grouptherapyorg.github.io/Therapy.jl/benchmarks/) page.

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
```

## Methodology & Fairness Guarantees

All published measurements were collected on macOS arm64 (Apple Silicon) using Chromium `149.0.7827.55` via Chrome DevTools Protocol (CDP) traces (`EventDispatch` to final `Paint` / `Commit`), reporting the **median and interquartile range (IQR = Q75 - Q25)** across `n = 15` fresh browser contexts per operation with forced GC before each trial.

1. **Unmodified upstream peers:** `vanillajs`, `solid` (1.9.3), `svelte` (5.42.1), `vue` (3.5.39), `leptos` (0.7.0), and `react-hooks` (19.0.0) were built directly from `krausest/js-framework-benchmark` official sources on the same machine and measured by the same harness.
2. **Strict keyed DOM identity:** Every build passes `verify_keyed_compliance.mjs`: `swap rows` moves the physical `<tr>` nodes (`rows[1] === __tr998 && rows[998] === __tr1`), `partial update` mutates zero `<tr>` identities, `replace 1k` with disjoint IDs allocates fresh `<tr>` nodes (no non-keyed recycling), and `select row` maintains a single `tr.danger` class in O(1).
3. **No static string lookup tables:** Row labels are freshly allocated runtime Julia `String`s (`adj * " " * colour * " " * noun`) converted dynamically across WasmGC via `wasm:js-string.fromCharCodeArray`.
4. **Both general per-row and batched variants reported:** `--no-batch` compiles completely general per-row calls (`1.06x` total / `1.08x` script geomean), proving that the speedup comes from zero-allocation WasmGC keyed reconciliation, `<template>` cloning, and O(1) selector updates rather than benchmark-specific packing.

## Permanent Differential Fuzzer & Adversarial Suite

Therapy.jl also ships permanent correctness and stress suites inside `test/`:

- [`test/test_keyed_for_fuzz.jl`](../test/test_keyed_for_fuzz.jl): Seeded differential fuzzer running 240 randomized mutations (`create`, `replace`, `append`, `partial_update`, multibyte UTF-8/Emoji updates, `swap`, Fisher-Yates `shuffle`, `reverse`, `clear`, delegated `select`, delegated `remove`) across both batched and per-row builds plus multi-slot structs, asserting exact DOM text, selection state, and 0 spuriously recreated `<tr>` nodes against a reference Julia model.
- [`test/test_adversarial_islands.jl`](../test/test_adversarial_islands.jl): Verifies multi-word effect bitsets (65 and 130 effects in one island), mixed signal + sibling text binding preservation, `:eager` / `:idle` / `:visible` hydration strategies, diamond memo caching, external `.wasm` streaming, and `preview()` HTTP `.wasm` MIME delivery.

Run the entire suite with:

```bash
julia --project=. -e 'using Pkg; Pkg.test()'
```
