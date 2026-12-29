# Changelog

## [0.5.5](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.5.4...v0.5.5) (2026-12-28)

### Features

* **Islands run on WasmTarget 0.9:** An island gets everything a module compiled by WasmTarget 0.9 can ask for: standard output and error in the browser's console, clocks, random numbers and weak references. An island that would have to wait for a task stops with an error that says so.

### Bug Fixes

* **A plotting package loaded late:** WasmMakie can be loaded by a component file. Before, the page build stopped with a world-age error.

## [0.5.4](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.5.3...v0.5.4) (2026-12-24)

### Bug Fixes

* **Page switches show the new page at once:** The router starts islands after the browser has painted the new page. Before, an island that computes for a while at the start kept the previous page on the screen. Islands of a page that was left in the meantime no longer start.
* **Island effects run only in the browser:** Building the first HTML of an island no longer runs its `create_effect` functions on the server. Resources and `Suspense` still load on the server.

## [0.5.3](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.5.2...v0.5.3) (2026-12-07)

### Features

* **Thread-Safe Binary WebSockets & Channel Indexing:** Added `_WS_LOCK`-guarded `CHANNEL_SUBSCRIBERS` for O(room_size) channel fan-out, per-connection `send_lock` framing safety, bounded non-blocking broadcast fan-out (`async = true`, `ws_max_pending_sends` / `set_ws_max_pending_sends!`), configurable binary payload limits (`ws_max_binary_frame_bytes` / `set_ws_max_binary_frame_bytes!`), and first-class RFC 6455 binary APIs (`send_ws_binary`, `broadcast_channel_binary`, `broadcast_all_binary`, `on_channel_binary`, `off_channel_binary`, `on_ws_binary`, `off_ws_binary`).
* **O(1) Static Serving, ETag/304, HTTP Range/206, and `asset_url`:** Indexed static mounts in O(1) with lock-guarded synchronization, added strong/weak ETag (`If-None-Match` -> `304 Not Modified`), `Accept-Ranges: bytes` / `Range` -> `206 Partial Content` / `416`, RFC 9110 strong `If-Range` checks, `HEAD` support, copy-on-read cached body safety, and the exported `asset_url` cache-busting helper.
* **`HostExtension` Watch Files, Hot Reload, and `bindExports` Composition:** Added `watch_files` / `watch_paths` fingerprinting across Tier-1 and Tier-2 island Wasm caches, live dev-server hot reload for watched `HostExtension` `.jl` files with stale-cache guards, and multi-extension `bindExports` hook composition (`_io.bindExports(ex)`).

### Bug Fixes

* **SSR & Compiler World-Age Safety:** Wrapped dynamic closure, getter, `ForNode`, `SuspenseNode`, `ErrorBoundaryNode`, `IslandDef`, `Show`, `Outlet`, `Memo`, reflection, and render analysis calls in `Base.invokelatest`, and narrowed bare `catch` blocks in `SSR/Render.jl` so user exceptions propagate cleanly.
* **WebSocket Subscription Guard:** `subscribe(conn, channel)` now returns `Bool` (`false` without mutating indexes if `conn` is disconnected or unregistered).
* **Path Prefix Safety:** Enforced trailing path separators in `_is_project_local_file` to prevent sibling directory prefix false matches.
* **CI Workflow:** Added `julia-actions/setup-julia@v2` to `CompatHelper.yml` for Ubuntu 26.04 runners.

## [0.5.2](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.5.1...v0.5.2) (2026-12-05)

### Features

* **Secrets & ENV Guardrails:** Added `SecretValue` redaction, `.env` development loader, and build-time secret scanner.

### Bug Fixes

* **Windows & WebKit Compatibility:** Normalized both sides of `preview()` path guards with `_norm_path_key` on Windows and shimmed `OffscreenCanvas` for WinCairo WebKit E2E tests.

## [0.5.1](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.5.0...v0.5.1) (2026-12-04)

### Features & Bug Fixes

* **HostExtension Protocol & WasmTarget v0.8 Adoption:** Added the `HostExtension` protocol, String/Id keyed `For`, `Union{T,Nothing}` slots, boolean DOM props, router island teardown, `Dialog`/`BindModal` wiring, and `WasmTarget` v0.8 `Entry`/`Config` support with `ir_cache` and `exception_mode`.
* **Compiler & Cross-Platform Hardening:** Fixed `KeyedForRuntime` 48-bit key guard scoping, Windows Tailwind CLI path handling, `Base.invokelatest` dynamic prop evaluation, and `BINARYEN_CORES=1` on Windows CI.

## [0.5.0](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.4.0...v0.5.0) (2026-12-03)

### Features

* **Instant-Boot Near-Zero-Restart `dev(app)` Server:** `dev(app)` now binds HTTP immediately without blocking on upfront WasmGC compilation, compiling `@island` modules lazily on first request through a two-tier memory and disk cache (`.therapy/cache/islands/`) keyed by island source, transitive helper files, and `Therapy` / `WasmTarget` versions.
* **Live CSS HMR & Stylesheet Serving:** Added a long-lived `tailwindcss --watch` sidecar with atomic CSS updates, zero-reload `<link>` cache-busting swaps in the browser, and reliable `/styles.css` serving in both `dev` and `run` modes.
* **Live Routes, Components, Static Mounts, and `therapy.toml` Hot-Reload:** Adding, editing, or deleting files under `src/routes/`, `src/components/`, mounted static directories (`staticfiles` / `dynamicfiles`), or declarative `therapy.toml` (`config_file`) updates the running server live with no Julia restart.
* **Structured Error Overlay & Dev Diagnostics:** Compilation and reload errors render in a dismissible browser overlay and clear automatically on the next green save. Added `/_therapy/status`, `/_therapy/wait?since=<rev>&timeout=<ms>`, and `POST /_therapy/rebuild` endpoints plus `DevServerHandle` (`dev(app; async = true)` / `close(handle)`).
* **Hardened Production `serve(app)` Server:** Pre-compiles routes and islands at startup, serves mounted static assets, `/styles.css`, and external `/_therapy/islands/*.wasm` bundles cleanly, and exposes health and graceful shutdown behavior.

### Bug Fixes

* **Cross-Platform & Windows Path Safety:** Normalized watcher keys, island source dependency lookups, Tailwind `@source` globs, and static file containment checks across POSIX and Windows path separators, case-insensitive drives, and drive-letter traversal edge cases.
* **Compiler & Reactivity Isolation:** Preserved clean per-island compilation state and isolated `ISLAND_REGISTRY` mutations so incremental island reloads never leak state across rebuilds.

### Verification & Documentation

* Added `test/dev_server_tests.jl` (113 assertions) covering instant boot, lazy WasmGC compilation, persistent disk cache reuse, route add/edit/delete, helper-to-island invalidation, Tailwind CSS HMR, live static mounts, `therapy.toml` reload, `/_therapy/status`, `/_therapy/wait`, and `serve(app)` parity.
* Updated the `Therapy.jl` documentation site (`docs/app.jl` + `docs/therapy.toml`) to dogfood declarative `therapy.toml` hot-reload and document the `dev` / `serve` workflow.

## [0.4.0](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.3.0...v0.4.0) (2026-12-02)

### ⚠ BREAKING CHANGES

* Upgraded WasmGC island compilation to require `WasmTarget = "0.7"` (Julia 1.12 or 1.13).

### Features

* **Generalized Keyed `For` WasmGC Reconciler:** Keyed lists (`For(rows; key = r -> r.id)`) now compile to a zero-allocation WasmGC longest-increasing-subsequence (LIS) reconciler over pre-parsed HTML `<template>` clones, supporting arbitrary multi-field structs, direct item closure captures (`() -> remove_row(row.id)`) via delegated `<tbody>` listeners, and optional batched row insertion.
* **`create_selector` & `BindClass`:** O(1) reactive row selection (`create_selector(selected)` + `BindClass(is_selected, row.id, "danger", "")`) updates only the previously selected and newly selected DOM nodes.
* **External `.wasm` Streaming Loader:** Production `build(app)` now emits standalone `.wasm` assets under `_therapy/islands/*.wasm` loaded via `WebAssembly.instantiateStreaming` instead of inlining base64/byte arrays into HTML.
* **Island Hydration Strategies:** Added `@island hydrate = :eager | :idle | :visible` (`requestIdleCallback` for `:idle`, `IntersectionObserver` for `:visible`, immediate for `:eager`).
* **Native `opt_level` Forwarding (`WasmTarget v0.7`):** Added `opt_level::Symbol = :Os` (`:Os` default, `:O3`, `:O2`, `:Oz`) to `compile_island`, `compile_interactive_components`, and `build(app)` using `WasmTarget v0.7`'s built-in `Binaryen_jll` pipeline.
* **First-Class `App` `<head>` Metadata & Pure-Julia `preview()` Server:** Added `favicon`, `head_extra`, and `prism_languages` keyword arguments on `App(...)`, CLI `--port` / `--host` parsing, and `preview(app)` serving built static sites with `application/wasm` MIME.
* **Multi-Word Dirty Effect Bitset & Diamond Memo Caching:** Replaced the 64-effect `UInt64` cap with a growable multi-word bitset (`Cap65Island` and `Cap130Island` compile and run cleanly) and added diamond memo dirty tracking so shared memos evaluate once per signal update.

### Performance (`WasmTarget v0.7.0` + `Therapy.jl v0.4.0`)

* **Keyed table speed:** `1.06x` Total Frame geometric mean (tied with hand-written VanillaJS across all 9 krausest operations) and `1.57 ms` / `15.23 ms` warmed CPU for 1k / 10k rows (`Per-row · -Os`).
* **1,000-row Multibyte UTF-8 & Emoji churn:** `0.51 ms` CPU (`12.45 ms` total) via `WasmTarget v0.7`'s reusable `_codeUnitsCache` scratch buffer, down from `0.89 ms` on v0.6 (within 4% of UTF-16 VanillaJS at `0.49 ms`).
* **32,000-float embedded LUT:** `240.4 KB` gzipped (`256.4 KB` raw `.wasm`), `50.4 ms` cold ready via `WasmTarget v0.7`'s passive `array.new_data` data segments, down from `317.1 KB` gz / `143.2 ms` on v0.6 (12.5% smaller gzipped than Pure JS at `274.7 KB` gz / `47.1 ms`).
* **SSR + Island transfer:** `2.63 KB` total gzipped page payload (40 static sections + 1 interactive Counter island).

### Bug Fixes

* Preserve sibling static text around mixed reactive expressions (e.g., `P("pi(", limit, ") = ", doubled)`) by wrapping non-sole reactive children in dedicated hydration spans.
* Fix client-side router rerun lifecycle and dark-mode/navigation cleanup across soft transitions.

### Verification & Documentation

* Added permanent seeded differential fuzzer (`test/test_keyed_for_fuzz.jl`, 480 randomized list mutations) and adversarial island suite (`test/test_adversarial_islands.jl`).
* Added reproducible `benchmarks/` directory (`krausest_island.jl`, `verify_keyed_compliance.mjs`, `README.md`) and `/benchmarks/` docs page with continuous krausest-style heatmaps and honest trade-offs.

## [0.3.0](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.2.6...v0.3.0) (2026-12-02)


### ⚠ BREAKING CHANGES

* Upgraded Wasm island compilation to `WasmTarget` v0.6 (WasmGC). Requires Julia 1.12 or 1.13 and `WasmTarget = "0.6"`.

### Features

* Enable View Transitions / soft navigation by default on `App(...)` with explicit opt-out (`view_transitions = false`) and per-link escape hatch (`data-therapy-reload`).
* Optimize compiled WasmGC island bundles with Binaryen `wasm-opt` by default in `build(app)` / `julia app.jl build`, with `--no-optim` to opt out for faster local builds (and `--optim` accepted for backwards compatibility).
* Emit `therapy:before-swap` and `therapy:after-swap` lifecycle events during soft navigation so scripts, observers, and TOC controllers clean up without leaks.
* Load Prism Bash syntax highlighting (`prism-bash.min.js`) and sensible defaults (`scroll-margin-top: 5.5rem`, `prefers-reduced-motion: reduce`) in the built-in HTML shell.

### Bug Fixes

* Preserve `?query` and `#hash` targets across soft navigation, position scroll inside the View Transition swap callback, and restore `scrollY` cleanly on browser Back/Forward (`popstate`).
* Skip unnecessary `#page-content` reloads on same-page `#hash` `popstate` navigation.
* Consolidate dark-mode initialization into a single `try/catch`-safe pre-CSS script setting `.dark`, `data-theme`, and `color-scheme` to eliminate theme FOUC.
* Omit the dev `/ws` WebSocket client in standalone `build` output.

## [0.2.6](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.2.5...v0.2.6) (2026-07-17)


### Bug Fixes

* rerun opted-in scripts after soft navigation ([#21](https://github.com/GroupTherapyOrg/Therapy.jl/issues/21)) ([de947d0](https://github.com/GroupTherapyOrg/Therapy.jl/commit/de947d092ac3758f6a80e577f86e962295b92e69))

## [0.2.5](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.2.4...v0.2.5) (2026-07-14)


### Bug Fixes

* hydrate docs islands from rendered props ([e3e86da](https://github.com/GroupTherapyOrg/Therapy.jl/commit/e3e86da672faf22c721e2a234e2422dfe66f5d59))

## [0.2.4](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.2.3...v0.2.4) (2026-07-14)


### Features

* flush persistent canvas frames at reactive boundaries ([#18](https://github.com/GroupTherapyOrg/Therapy.jl/issues/18)) ([4afe592](https://github.com/GroupTherapyOrg/Therapy.jl/commit/4afe5921c0cdc01df856b38f315061d733a0bc32))

## [0.2.3](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.2.2...v0.2.3) (2026-07-13)


### Bug Fixes

* preserve canvas imports in static islands ([#16](https://github.com/GroupTherapyOrg/Therapy.jl/issues/16)) ([e953b4e](https://github.com/GroupTherapyOrg/Therapy.jl/commit/e953b4ef910f22ef74ff62191c3e887cdc79b259))

## [0.2.2](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.2.1...v0.2.2) (2026-07-13)


### Features

* finalize canonical WasmTarget 0.5 island compilation ([24f47ee](https://github.com/GroupTherapyOrg/Therapy.jl/commit/24f47eef061349aa8b13f4a4002264b386d2793d))

## [0.2.1](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.2.0...v0.2.1) (2026-07-02)


### Bug Fixes

* allow WasmTarget 0.4 (compat) ([401fbb4](https://github.com/GroupTherapyOrg/Therapy.jl/commit/401fbb427801d337eb13c4e5bc8cc0d69b8d0cb5))
* allow WasmTarget 0.4 (compat) ([cb38eb4](https://github.com/GroupTherapyOrg/Therapy.jl/commit/cb38eb47232e3a37689d1831b02bbf4e2005b9ff))

## [0.2.0](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.1.2...v0.2.0) (2026-06-23)


### ⚠ BREAKING CHANGES

* HTTP.jl 1.x is no longer supported; embedders must upgrade to HTTP.jl >= 2.4.

### Features

* require HTTP.jl &gt;= 2.4 (security) + migrate server to HTTP 2.x stream API ([#9](https://github.com/GroupTherapyOrg/Therapy.jl/issues/9)) ([db1a9a7](https://github.com/GroupTherapyOrg/Therapy.jl/commit/db1a9a7d1f653d0b502e5ef0aab9bf53a26533b6))


### Bug Fixes

* opt wasm islands into js-string builtins + stub the io bridge ([6675b1b](https://github.com/GroupTherapyOrg/Therapy.jl/commit/6675b1b3f98b3de0077cecc74eb609f8c7b4cc55))
* opt wasm islands into js-string builtins + stub the io bridge ([ca3e267](https://github.com/GroupTherapyOrg/Therapy.jl/commit/ca3e2673b6dfe9c225e7cd1bf29c219c72dc1362))

## [0.1.2](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.1.1...v0.1.2) (2026-06-11)


### Features

* WasmTarget 0.3 compat + Julia 1.13 support ([091d1cf](https://github.com/GroupTherapyOrg/Therapy.jl/commit/091d1cf98304cba8dce2c72e83f7c97936d65eb9))


### Bug Fixes

* drop accidental local-path [sources] entry for WasmTarget ([7c935b4](https://github.com/GroupTherapyOrg/Therapy.jl/commit/7c935b47a0cd2d036ba8eae7bc6d05b0d23a5f53))

## [0.1.1](https://github.com/GroupTherapyOrg/Therapy.jl/compare/v0.1.0...v0.1.1) (2026-06-10)


### Bug Fixes

* **deps:** bump WasmTarget compat to 0.2 ([d56afd6](https://github.com/GroupTherapyOrg/Therapy.jl/commit/d56afd6e0879305e39ffd708c6fca4f7706fc2b6))
* **deps:** bump WasmTarget compat to 0.2 (soundness + differential fuzzer release) ([aa6c300](https://github.com/GroupTherapyOrg/Therapy.jl/commit/aa6c3007654c1efd8eefc19a011eea14d2174e10))
