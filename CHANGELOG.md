# Changelog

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
