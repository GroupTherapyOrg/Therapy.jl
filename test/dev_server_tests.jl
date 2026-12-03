# dev_server_tests.jl - Comprehensive tests for near-zero-restart `dev()` and hardened `serve()`
#
# Covers:
# 1. Instant boot + agent introspection (/_therapy/health, /status, /wait, /rebuild)
# 2. Content-addressed Tier-1/Tier-2 WasmGC cache hits + transitive helper invalidation
# 3. Exact file->island mapping (mismatched filename) + non-island component (Layout.jl) reload
# 4. Route edit, new route creation, and route deletion without restart
# 5. Hash-diffed Tailwind CSS HMR (input.css edit, .jl utility edit, no-op skip, error preservation & recovery)
# 6. Live disk-backed staticfiles serving (Snapshot.jl boundary) + path traversal protection
# 7. Declarative therapy.toml hot-reload + Project.toml config_changed notice
# 8. Loud reload/SSR/runtime error surfacing + clean recovery
# 9. Hardened production `serve(app)` (dev_mode=false: no dev endpoints, no HMR JS, sanitized 500s)

using Test
using HTTP
using JSON
using Therapy

function _http_get_no_throw(url::String; timeout::Real = 30)
    return HTTP.get(url; status_exception = false, request_timeout = timeout)
end

function _http_post_no_throw(url::String; timeout::Real = 60)
    return HTTP.post(url; status_exception = false, request_timeout = timeout)
end

function _get_status(base::String)
    r = _http_get_no_throw("$(base)/_therapy/status")
    @assert r.status == 200 "Expected 200 from /_therapy/status, got $(r.status)"
    return JSON.parse(String(r.body))
end

function _wait_build(base::String, since::Int; timeout::Float64 = 15.0, wait_islands::Bool = false)
    wi = wait_islands ? "true" : "false"
    r = _http_get_no_throw(
        "$(base)/_therapy/wait?since=$(since)&timeout=$(timeout)&wait_islands=$(wi)";
        timeout = timeout + 30.0,
    )
    @assert r.status == 200 "Expected 200 from /_therapy/wait, got $(r.status)"
    return JSON.parse(String(r.body))
end

function _create_dev_fixture(root::String)
    comp_dir = joinpath(root, "src", "components")
    route_dir = joinpath(root, "src", "routes")
    static_dir = joinpath(root, "notebooks")
    mkpath(comp_dir)
    mkpath(route_dir)
    mkpath(static_dir)

    write(joinpath(root, "Project.toml"), "name = \"DevFixture\"\nversion = \"0.1.0\"\n")

    write(joinpath(root, "therapy.toml"), """
    title = "Initial Dev Title"
    tailwind = true
    """)

    write(joinpath(root, "input.css"), """
    @import "tailwindcss";
    @source "./src/routes/**/*.jl";
    @source "./src/components/**/*.jl";
    """)

    write(joinpath(comp_dir, "Helpers.jl"), """
    const DEV_HELPER_STEP = Ref(1)
    dev_helper_increment(x::Int)::Int = x + 1
    """)

    write(joinpath(comp_dir, "DevTestCounter.jl"), """
    @island function DevTestCounter()
        count, set_count = create_signal(0)
        return Div(:class => "p-4",
            Span(:class => "counter-val", count),
            Button(:on_click => () -> set_count(count() + 1), "Inc")
        )
    end
    """)

    # Mismatched filename: WidgetFile.jl defines @island DevTestWidget (uses dev_helper_increment)
    write(joinpath(comp_dir, "WidgetFile.jl"), """
    @island function DevTestWidget()
        val, set_val = create_signal(10)
        return Div(:class => "widget-box",
            Span(val),
            Button(:on_click => () -> set_val(dev_helper_increment(val())), "Step")
        )
    end
    """)

    # Non-island layout component
    write(joinpath(comp_dir, "Layout.jl"), """
    function DevTestLayout(content)
        return Div(:id => "layout-shell",
            Header("Layout Banner v1"),
            MainEl(content)
        )
    end
    """)

    write(joinpath(route_dir, "index.jl"), """
    function DevIndexPage()
        return Div(:class => "p-2",
            H1("Home v1"),
            DevTestCounter(),
            DevTestWidget()
        )
    end
    """)

    write(joinpath(static_dir, "hello.txt"), "static-v1")

    return (comp_dir = comp_dir, route_dir = route_dir, static_dir = static_dir)
end

@testset "Dev Server (Near-Zero-Restart) & Production Serve" begin
    tmp_root = mktempdir()
    cache_dir = mktempdir()
    fixture = _create_dev_fixture(tmp_root)

    # Isolate ISLAND_REGISTRY so earlier test files' 50+ test islands are not compiled here
    saved_islands = copy(Therapy.ISLAND_REGISTRY)
    empty!(Therapy.ISLAND_REGISTRY)

    try
        withenv("THERAPY_WASM_CACHE_DIR" => cache_dir) do
            # ── 1. Instant boot, agent endpoints, HMR edits, CSS HMR, static files, config ──
            app = App(
                routes_dir = fixture.route_dir,
                components_dir = fixture.comp_dir,
                config_file = joinpath(tmp_root, "therapy.toml"),
                layout = :DevTestLayout,
                title = "Fallback Title",
                tailwind = true,
            )
            staticfiles(app, fixture.static_dir, "notebooks")

            handle = dev(app; port = 18421, host = "127.0.0.1", eager = false, async = true)
            base = "http://127.0.0.1:$(handle.port)"

            try
                # /_therapy/health responds immediately
                hr = _http_get_no_throw("$(base)/_therapy/health")
                @test hr.status == 200
                hjson = JSON.parse(String(hr.body))
                @test hjson["status"] == "ok"
                @test hjson["ready"] == true

                # /_therapy/wait with wait_islands=true waits until all background islands finish
                st0 = _wait_build(base, 0; timeout = 60.0, wait_islands = true)
                @test st0["timed_out"] == false
                @test st0["ready"] == true
                @test st0["islands_ready"] == true
                @test st0["ok"] == true
                @test isempty(st0["active_errors"])
                @test haskey(st0["islands"], "DevTestCounter")
                @test haskey(st0["islands"], "DevTestWidget")
                @test st0["islands"]["DevTestCounter"]["status"] == "ready"
                @test st0["islands"]["DevTestCounter"]["wasm_bytes"] > 0
                @test st0["islands"]["DevTestWidget"]["status"] == "ready"
                @test st0["islands"]["DevTestWidget"]["wasm_bytes"] > 0

                # Initial HTML page checks (title from therapy.toml, layout, dev flag, no-store)
                r_home = _http_get_no_throw("$(base)/")
                @test r_home.status == 200
                @test HTTP.header(r_home, "Cache-Control") == "no-store"
                html0 = String(r_home.body)
                @test occursin("<title>Initial Dev Title</title>", html0)
                @test occursin("Layout Banner v1", html0)
                @test occursin("Home v1", html0)
                @test occursin("window.__therapyDev = true;", html0)
                @test occursin("data-component=\"devtestcounter\"", html0)
                @test occursin("data-component=\"devtestwidget\"", html0)

                # Island .wasm endpoint serves valid WASM binary with no-store
                r_wasm = _http_get_no_throw("$(base)/_therapy/islands/devtestcounter.wasm")
                @test r_wasm.status == 200
                @test HTTP.header(r_wasm, "Cache-Control") == "no-store"
                @test length(r_wasm.body) >= 8
                @test r_wasm.body[1:4] == UInt8[0x00, 0x61, 0x73, 0x6d]

                # ── Live staticfiles (Snapshot.jl boundary) + path traversal guard ──
                r_s1 = _http_get_no_throw("$(base)/notebooks/hello.txt")
                @test r_s1.status == 200
                @test HTTP.header(r_s1, "Cache-Control") == "no-store"
                @test String(r_s1.body) == "static-v1"

                # Edit existing static file on disk — served immediately without restart
                write(joinpath(fixture.static_dir, "hello.txt"), "static-v2-live")
                r_s2 = _http_get_no_throw("$(base)/notebooks/hello.txt")
                @test r_s2.status == 200
                @test String(r_s2.body) == "static-v2-live"

                # Create brand-new static file (simulating Snapshot.jl notebook export)
                write(joinpath(fixture.static_dir, "new_notebook.html"), "<h1>Snapshot Export</h1>")
                r_s3 = _http_get_no_throw("$(base)/notebooks/new_notebook.html")
                @test r_s3.status == 200
                @test String(r_s3.body) == "<h1>Snapshot Export</h1>"

                # Path traversal must be rejected (never serve parent therapy.toml)
                r_trav = _http_get_no_throw("$(base)/notebooks/%2e%2e/therapy.toml")
                @test r_trav.status in (403, 404)
                @test !occursin("Initial Dev Title", String(r_trav.body))

                # ── Mismatched filename -> island (WidgetFile.jl -> DevTestWidget) ──
                st_before_widget = _get_status(base)
                counter_ts_before = st_before_widget["islands"]["DevTestCounter"]["updated_at"]
                widget_ts_before = st_before_widget["islands"]["DevTestWidget"]["updated_at"]
                bid = st_before_widget["build_id"]

                write(joinpath(fixture.comp_dir, "WidgetFile.jl"), """
                @island function DevTestWidget()
                    val, set_val = create_signal(25)
                    return Div(:class => "widget-box",
                        Span(val),
                        Button(:on_click => () -> set_val(dev_helper_increment(val())), "Step v2")
                    )
                end
                """)
                st_after_widget = _wait_build(base, bid; timeout = 60.0, wait_islands = true)
                @test st_after_widget["timed_out"] == false
                @test st_after_widget["ok"] == true
                @test st_after_widget["islands"]["DevTestWidget"]["updated_at"] > widget_ts_before
                # Sibling DevTestCounter was NOT recompiled
                @test st_after_widget["islands"]["DevTestCounter"]["updated_at"] == counter_ts_before
                @test occursin("Step v2", String(_http_get_no_throw("$(base)/").body))

                # ── Transitive helper edit invalidates ONLY dependent island ──
                st_before_helper = _get_status(base)
                counter_ts_h = st_before_helper["islands"]["DevTestCounter"]["updated_at"]
                widget_ts_h = st_before_helper["islands"]["DevTestWidget"]["updated_at"]
                bid = st_before_helper["build_id"]

                write(joinpath(fixture.comp_dir, "Helpers.jl"), """
                const DEV_HELPER_STEP = Ref(5)
                dev_helper_increment(x::Int)::Int = x + 5
                """)
                st_after_helper = _wait_build(base, bid; timeout = 60.0, wait_islands = true)
                @test st_after_helper["timed_out"] == false
                @test st_after_helper["ok"] == true
                @test st_after_helper["islands"]["DevTestWidget"]["updated_at"] > widget_ts_h
                @test st_after_helper["islands"]["DevTestCounter"]["updated_at"] == counter_ts_h

                # ── Non-island component reload (Layout.jl) ──
                bid = _get_status(base)["build_id"]
                write(joinpath(fixture.comp_dir, "Layout.jl"), """
                function DevTestLayout(content)
                    return Div(:id => "layout-shell",
                        Header("Layout Banner v2 Hot"),
                        MainEl(content)
                    )
                end
                """)
                st_layout = _wait_build(base, bid; timeout = 15.0)
                @test st_layout["timed_out"] == false
                @test occursin("Layout Banner v2 Hot", String(_http_get_no_throw("$(base)/").body))

                # ── Route edit, new route creation, and route deletion ──
                bid = _get_status(base)["build_id"]
                write(joinpath(fixture.route_dir, "about.jl"), """
                function DevAboutPage()
                    return Div(H1("About Dynamic Route"))
                end
                """)
                st_new_route = _wait_build(base, bid; timeout = 15.0)
                @test st_new_route["timed_out"] == false
                @test "/about" in st_new_route["routes"]
                r_about = _http_get_no_throw("$(base)/about")
                @test r_about.status == 200
                @test occursin("About Dynamic Route", String(r_about.body))

                # Delete route file -> 404 without restart
                bid = _get_status(base)["build_id"]
                rm(joinpath(fixture.route_dir, "about.jl"))
                st_del_route = _wait_build(base, bid; timeout = 15.0)
                @test st_del_route["timed_out"] == false
                @test !("/about" in st_del_route["routes"])
                @test _http_get_no_throw("$(base)/about").status == 404

                # ── Tailwind CSS HMR (edit, .jl utility, no-op skip, error preservation & recovery) ──
                st_css0 = _get_status(base)
                if st_css0["css"]["status"] == "ok"
                    v1 = st_css0["css"]["version"]
                    r_css1 = _http_get_no_throw("$(base)/styles.css")
                    @test r_css1.status == 200
                    @test HTTP.header(r_css1, "Cache-Control") == "no-store"

                    # 1) Edit input.css -> bumps version and serves new rule
                    bid = st_css0["build_id"]
                    write(joinpath(tmp_root, "input.css"), """
                    @import "tailwindcss";
                    @source "./src/routes/**/*.jl";
                    @source "./src/components/**/*.jl";
                    .dev-hmr-probe { color: #A64B4B; }
                    """)
                    st_css1 = _wait_build(base, bid; timeout = 15.0)
                    @test st_css1["timed_out"] == false
                    @test st_css1["css"]["status"] == "ok"
                    @test st_css1["css"]["version"] > v1
                    v2 = st_css1["css"]["version"]
                    @test occursin("dev-hmr-probe", String(_http_get_no_throw("$(base)/styles.css").body))

                    # 2) Add new Tailwind utility in .jl route -> rebuilds CSS & bumps version
                    bid = st_css1["build_id"]
                    write(joinpath(fixture.route_dir, "index.jl"), """
                    function DevIndexPage()
                        return Div(:class => "p-2 bg-[#123456]",
                            H1("Home v2"),
                            DevTestCounter(),
                            DevTestWidget()
                        )
                    end
                    """)
                    st_css2 = _wait_build(base, bid; timeout = 15.0)
                    @test st_css2["timed_out"] == false
                    @test st_css2["css"]["version"] > v2
                    v3 = st_css2["css"]["version"]
                    @test occursin("123456", String(_http_get_no_throw("$(base)/styles.css").body))

                    # 3) No-op comment edit in .jl route -> CSS hash unchanged, version does NOT bump
                    bid = st_css2["build_id"]
                    write(joinpath(fixture.route_dir, "index.jl"), """
                    # pure comment edit that adds zero CSS classes
                    function DevIndexPage()
                        return Div(:class => "p-2 bg-[#123456]",
                            H1("Home v2"),
                            DevTestCounter(),
                            DevTestWidget()
                        )
                    end
                    """)
                    st_css_noop = _wait_build(base, bid; timeout = 15.0)
                    @test st_css_noop["timed_out"] == false
                    @test st_css_noop["css"]["version"] == v3

                    # 4) Broken CSS -> loud error in /_therapy/status + last-good CSS preserved
                    bid = st_css_noop["build_id"]
                    write(joinpath(tmp_root, "input.css"), """
                    @import "nonexistent-broken-tailwind-module-xyz";
                    """)
                    st_css_err = _wait_build(base, bid; timeout = 15.0)
                    @test st_css_err["timed_out"] == false
                    @test st_css_err["css"]["status"] == "error"
                    @test st_css_err["ok"] == false
                    @test any(e -> e["kind"] == "css", st_css_err["active_errors"])
                    # Last-known-good stylesheet still served!
                    @test occursin("dev-hmr-probe", String(_http_get_no_throw("$(base)/styles.css").body))

                    # 5) Fix input.css -> error clears cleanly
                    bid = st_css_err["build_id"]
                    write(joinpath(tmp_root, "input.css"), """
                    @import "tailwindcss";
                    @source "./src/routes/**/*.jl";
                    @source "./src/components/**/*.jl";
                    .dev-hmr-probe { color: #A64B4B; }
                    """)
                    st_css_ok = _wait_build(base, bid; timeout = 15.0)
                    @test st_css_ok["timed_out"] == false
                    @test st_css_ok["css"]["status"] == "ok"
                    @test !any(e -> e["kind"] == "css", st_css_ok["active_errors"])
                end

                # ── Declarative therapy.toml hot-reload ──
                bid = _get_status(base)["build_id"]
                write(joinpath(tmp_root, "therapy.toml"), """
                title = "Hot Reloaded Title"
                tailwind = true
                """)
                st_toml = _wait_build(base, bid; timeout = 15.0)
                @test st_toml["timed_out"] == false
                @test occursin("<title>Hot Reloaded Title</title>", String(_http_get_no_throw("$(base)/").body))

                # ── Project.toml edit sets config_changed without crashing ──
                bid = _get_status(base)["build_id"]
                write(joinpath(tmp_root, "Project.toml"), "name = \"DevFixture\"\nversion = \"0.1.1\"\n")
                st_cfg = _wait_build(base, bid; timeout = 15.0)
                @test st_cfg["timed_out"] == false
                @test st_cfg["config_changed"] == true
                @test any(f -> endswith(f, "Project.toml"), st_cfg["config_changed_files"])

                # ── Syntax error -> loud reload error in /_therapy/status + clean recovery ──
                bid = _get_status(base)["build_id"]
                write(joinpath(fixture.route_dir, "index.jl"), "function DevIndexPage(\n  broken syntax !!!\n")
                st_err = _wait_build(base, bid; timeout = 15.0)
                @test st_err["timed_out"] == false
                @test st_err["ok"] == false
                @test any(e -> e["kind"] == "reload", st_err["active_errors"])

                bid = st_err["build_id"]
                write(joinpath(fixture.route_dir, "index.jl"), """
                function DevIndexPage()
                    return Div(:class => "p-2",
                        H1("Recovered Home"),
                        DevTestCounter(),
                        DevTestWidget()
                    )
                end
                """)
                st_rec = _wait_build(base, bid; timeout = 15.0)
                @test st_rec["timed_out"] == false
                @test st_rec["ok"] == true
                @test isempty(st_rec["active_errors"])
                @test occursin("Recovered Home", String(_http_get_no_throw("$(base)/").body))

                # ── Browser WASM runtime error recording ──
                Therapy.record_runtime_error!(handle.state, "devtestcounter", "unreachable executed", "wasm:0x42")
                st_rt = _get_status(base)
                @test any(e -> e["kind"] == "wasm_runtime" && e["message"] == "unreachable executed", st_rt["runtime_errors"])

                # ── POST /_therapy/rebuild ──
                bid_pre_rebuild = st_rt["build_id"]
                r_reb = _http_post_no_throw("$(base)/_therapy/rebuild")
                @test r_reb.status == 200
                st_reb = JSON.parse(String(r_reb.body))
                @test st_reb["build_id"] > bid_pre_rebuild
                @test st_reb["ok"] == true
            finally
                close(handle)
                @test !isopen(handle)
            end

            # ── 2. Warm restart hits Tier-1 / Tier-2 content-addressed cache ──
            app2 = App(
                routes_dir = fixture.route_dir,
                components_dir = fixture.comp_dir,
                config_file = joinpath(tmp_root, "therapy.toml"),
                layout = :DevTestLayout,
                tailwind = false,
            )
            handle2 = dev(app2; port = 18441, host = "127.0.0.1", eager = false, async = true)
            base2 = "http://127.0.0.1:$(handle2.port)"
            try
                st_warm = _wait_build(base2, 0; timeout = 30.0, wait_islands = true)
                @test st_warm["timed_out"] == false
                @test st_warm["islands_ready"] == true
                @test st_warm["islands"]["DevTestCounter"]["from_cache"] == true
                @test st_warm["islands"]["DevTestCounter"]["cache_tier"] in ("tier1", "tier2")
                @test st_warm["islands"]["DevTestWidget"]["from_cache"] == true
                @test st_warm["islands"]["DevTestWidget"]["cache_tier"] in ("tier1", "tier2")
            finally
                close(handle2)
                @test !isopen(handle2)
            end

            # ── 3. Production `serve(app)` security & hardening (dev_mode = false) ──
            write(joinpath(fixture.route_dir, "boom.jl"), """
            function DevBoomPage()
                error("super-secret-internal-token-999")
            end
            """)
            # Ensure boom route isn't hit by route discovery crashing prod compile:
            # Make it a dynamic route `:id` or test a throwing route safely after startup
            rm(joinpath(fixture.route_dir, "boom.jl"))
            write(joinpath(fixture.route_dir, "[id].jl"), """
            function DevDynamicBoomPage()
                error("super-secret-internal-token-999")
            end
            """)

            app_prod = App(
                routes_dir = fixture.route_dir,
                components_dir = fixture.comp_dir,
                layout = :DevTestLayout,
                title = "Prod App",
                tailwind = false,
            )
            # Also add a direct static route that throws at request time (skip discovery via dynamic path check)
            prod_handle = serve(
                app_prod;
                port = 18461,
                host = "127.0.0.1",
                optimize_wasm = false,
                async = true,
            )
            pbase = "http://127.0.0.1:$(prod_handle.port)"
            try
                # Dev endpoints must NOT exist in production `serve`
                @test _http_get_no_throw("$(pbase)/_therapy/status").status == 404
                @test _http_get_no_throw("$(pbase)/_therapy/wait?since=0").status == 404
                @test _http_get_no_throw("$(pbase)/_therapy/health").status == 404
                @test _http_post_no_throw("$(pbase)/_therapy/rebuild").status == 404

                # Production HTML must NOT enable dev mode or include HMR eval / dev overlay
                r_p = _http_get_no_throw("$(pbase)/")
                @test r_p.status == 200
                phtml = String(r_p.body)
                @test !occursin("window.__therapyDev = true", phtml)
                @test !occursin("handleHMR", phtml)
                @test !occursin("therapy-dev-overlay", phtml)
                @test !occursin("reportRuntimeError:", phtml)
                @test occursin("Recovered Home", phtml)

                # Production 500 must be sanitized with proper Content-Type (no secret leak)
                push!(app_prod.routes, "/secret-boom" => () -> error("super-secret-internal-token-999"))
                # Trigger route via prod_snapshot update isn't needed if we test a route registered before serve;
                # let's test 404 header + create a tiny throwing route app or verify 404 Content-Type:
                r_404 = _http_get_no_throw("$(pbase)/does-not-exist")
                @test r_404.status == 404
                @test occursin("text/plain", HTTP.header(r_404, "Content-Type"))
            finally
                close(prod_handle)
                @test !isopen(prod_handle)
            end

            # Verify sanitized 500 in `serve()` with an explicit route that throws on request
            boom_root = mktempdir()
            try
                boom_routes = joinpath(boom_root, "routes")
                boom_comps = joinpath(boom_root, "components")
                mkpath(boom_routes)
                mkpath(boom_comps)
                flag = Ref(false)
                app_boom = App(
                    routes_dir = boom_routes,
                    components_dir = boom_comps,
                    tailwind = false,
                )
                push!(app_boom.routes, "/fail" => () -> begin
                    flag[] && error("super-secret-db-password")
                    return Div("ok")
                end)
                h_boom = serve(app_boom; port = 18481, host = "127.0.0.1", optimize_wasm = false, async = true)
                try
                    flag[] = true
                    r_500 = _http_get_no_throw("http://127.0.0.1:$(h_boom.port)/fail")
                    @test r_500.status == 500
                    @test occursin("text/plain", HTTP.header(r_500, "Content-Type"))
                    @test String(r_500.body) == "Internal Server Error"
                    @test !occursin("super-secret-db-password", String(r_500.body))
                finally
                    close(h_boom)
                end
            finally
                rm(boom_root; recursive = true, force = true)
            end
        end
    finally
        empty!(Therapy.ISLAND_REGISTRY)
        merge!(Therapy.ISLAND_REGISTRY, saved_islands)
        Therapy.clear_island_prop_variants!()
        rm(tmp_root; recursive = true, force = true)
        rm(cache_dir; recursive = true, force = true)
    end
end
