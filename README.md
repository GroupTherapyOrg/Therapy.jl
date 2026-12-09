<div align="center">

<h1 align="center">
<img src="docs/assets/therapy.svg" width="32" alt="">
&nbsp;Therapy.jl
</h1>

Full-stack Julia web framework: SSR pages plus fine-grained SolidJS/Leptos-style reactive `@island` components compiled to compact WasmGC via [WasmTarget.jl](https://github.com/GroupTherapyOrg/WasmTarget.jl), with View Transitions and `wasm-opt` enabled by default.

[![CI](https://github.com/GroupTherapyOrg/Therapy.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/GroupTherapyOrg/Therapy.jl/actions/workflows/ci.yml)
[![Docs](https://img.shields.io/badge/docs-live-389826.svg)](https://grouptherapyorg.github.io/Therapy.jl/)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE.md)

[Getting Started](https://grouptherapyorg.github.io/Therapy.jl/getting-started/) · [Live Examples](https://grouptherapyorg.github.io/Therapy.jl/examples/) · [Pluto Notebooks](https://grouptherapyorg.github.io/Therapy.jl/notebooks/) · [API Reference](https://grouptherapyorg.github.io/Therapy.jl/api/)

</div>

## Installation

Install from the Julia General registry:

```julia
using Pkg
Pkg.add("Therapy")
```

## Quick Start

Define interactive client components with `@island` in `src/components/`, and compose them inside plain SSR route functions in `src/routes/`.

**1. Interactive island (`src/components/Counter.jl`)**

```julia
@island function Counter(; initial::Int = 0)
    count, set_count = create_signal(initial)
    doubled = create_memo(() -> count() * 2)

    return Div(
        Button(:on_click => () -> set_count(count() - 1), "-"),
        Span(count),
        Button(:on_click => () -> set_count(count() + 1), "+"),
        P("doubled: ", doubled),
    )
end
```

**2. SSR route (`src/routes/index.jl`)**

```julia
() -> MainEl(
    H1("Hello from Therapy.jl"),
    P("Server-rendered HTML with a compiled WasmGC island:"),
    Counter(initial = 0),
)
```

**3. App entry point (`app.jl`)**

```julia
using Therapy

app = App(
    routes_dir = "src/routes",
    components_dir = "src/components",
    title = "My Therapy App",
)

Therapy.run(app)
```

**4. Run or build**

```bash
# Development server with surgical HMR
julia --project=. app.jl dev

# Full-stack production server (SSR, API routes, WebSockets)
julia --project=. app.jl run

# Standalone interactive web app (optimized WasmGC islands via wasm-opt by default)
julia --project=. app.jl build

# Skip wasm-opt for faster local builds
julia --project=. app.jl build --no-optim
```

## Pluto Notebooks as Components (`Snapshot.jl`)

Pair Therapy.jl with [Snapshot.jl](https://github.com/GroupTherapyOrg/Snapshot.jl) to embed interactive Pluto.jl notebooks directly inside routes, dashboards, and documentation pages as native components (zero iframes, shared theme tokens, and WasmGC reactivity):

```julia
using Therapy

app = App(routes_dir = "src/routes", components_dir = "src/components")
staticfiles(app, joinpath(@__DIR__, "notebooks-static"), "notebooks-static")

# Inside any route (src/routes/notebooks/index.jl):
SnapshotNotebook(
    joinpath(@__DIR__, "..", "..", "notebooks-static", "svd_geometry.fragment.html");
    assets_base = "/notebooks-static",
)
```

See live interactive notebooks running inside Therapy at **[grouptherapyorg.github.io/Therapy.jl/notebooks](https://grouptherapyorg.github.io/Therapy.jl/notebooks/)**.

## Static Assets, Binary WebSockets, and Host Extensions

### Static Files and Cache-Busted `asset_url`

Register static directories with `staticfiles(app, folder, mountdir)` (in-memory cached) or `dynamicfiles(app, folder, mountdir)` (live disk reads). Both serve O(1) indexed mounts with `ETag` / `If-None-Match` (`304 Not Modified`), `Accept-Ranges: bytes`, RFC 9110 `Range` / `If-Range` (`206 Partial Content` / `416`), and `HEAD` support. Generate content-hashed URLs in SSR views with `asset_url`:

```julia
staticfiles(app, joinpath(@__DIR__, "public"), "static")
# -> "/static/app.js?v=a1b2c3d4" (honors app.base_path)
Script(:src => asset_url(app, "/static/app.js"))
```

### Binary WebSockets

The managed `/ws` endpoint supports RFC 6455 binary frames alongside JSON text frames with per-connection write locking (`WSConnection.send_lock`), O(room_size) channel pub/sub, and optional non-blocking bounded fan-out (`async = true`):

```julia
# Server-side binary callbacks and broadcasts
on_ws_binary() do conn, bytes::Vector{UInt8}
    # Fires once per incoming binary frame (preferred for multi-channel connections)
    broadcast_channel_binary("room:1", bytes; exclude = conn, async = true)
end

on_channel_binary() do channel, conn, bytes::Vector{UInt8}
    # Convenience hook invoked once per subscribed channel on conn
end

# Configure incoming binary frame limit (default: 1 MiB)
set_ws_max_binary_frame_bytes!(2_097_152)
```

In the browser, `window.TherapyWS.sendBinary(uint8Array)` sends a binary frame and returns `true` when sent (`false` if the socket is not open); incoming binary frames dispatch a `therapy:ws:binary` `CustomEvent` with a `Uint8Array` payload.

### WasmGC `HostExtension` (`watch_files` and `_io.bindExports`)

Companion packages can register custom WasmGC host modules via `HostExtension`:

```julia
register_host_extension!(HostExtension(;
    name = "MyExt",
    host_modules = ["myext"],
    runtime_js = () -> """
        window.__tw_ext["MyExt"] = function(el, io) {
            let mem = null;
            return {
                myext: { /* host imports using mem */ },
                bindExports: function(ex) { mem = ex.memory; }
            };
        };
    """,
    watch_files = [joinpath(@__DIR__, "runtime.js")],
))
```

Files or directories listed in `watch_files` (or `watch_paths`) automatically invalidate Tier-1 and Tier-2 Wasm caches and trigger live reloads in `dev(app)`. Any `bindExports(ex)` function returned by an extension is invoked immediately after `WebAssembly.instantiate` so host imports can access `ex.memory` and other Wasm exports without custom `hydrate_js` boilerplate.

## Documentation

Read the full guides, live WasmGC demos, and API docs at **[grouptherapyorg.github.io/Therapy.jl](https://grouptherapyorg.github.io/Therapy.jl/)**:

- **[Getting Started](https://grouptherapyorg.github.io/Therapy.jl/getting-started/)**: project structure, SSR components, `@island` reactivity, View Transitions, and deployment
- **[Live Examples](https://grouptherapyorg.github.io/Therapy.jl/examples/)**: interactive WasmGC islands and WasmMakie plots running in the browser
- **[API Reference](https://grouptherapyorg.github.io/Therapy.jl/api/)**: signals, control flow, HTML elements, routing, middleware, API routes, static files, and WebSockets

## Group Therapy Ecosystem

- **[WasmTarget.jl](https://github.com/GroupTherapyOrg/WasmTarget.jl)**: Julia-to-WebAssembly (WasmGC) compiler powering `@island` compilation
- **[WasmMakie.jl](https://github.com/GroupTherapyOrg/WasmMakie.jl)**: interactive Makie plotting backend targeting Canvas2D and WasmGC
- **[Snapshot.jl](https://github.com/GroupTherapyOrg/Snapshot.jl)**: standalone reactive notebooks compiled to WebAssembly
- **[Recollect.jl](https://github.com/GroupTherapyOrg/Recollect.jl)**: typed reactive database layer with SQLite, PostgreSQL, and live WebSocket sync

## License

MIT License. See [LICENSE.md](LICENSE.md).
