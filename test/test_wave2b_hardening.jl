# Wave 2B v0.5.1 Hardening Regression Suite (P0-1 through P0-10 & P1)

using Test
using HTTP
using JSON
using Sockets
using Therapy

@testset "Wave 2B v0.5.1 Hardening Regressions" begin
    saved_islands = copy(Therapy.ISLAND_REGISTRY)
    empty!(Therapy.ISLAND_REGISTRY)
    Therapy.clear_island_prop_variants!()

    try
        @testset "P1: Exports (Base.run unshadowed, Therapy.run + run_app preserved, unique on_mount)" begin
            @test !(:run in names(Therapy))
            @test :run_app in names(Therapy)
            @test :untrack in names(Therapy)
            @test count(==(:on_mount), names(Therapy)) == 1
            @test Base.run !== Therapy.run
            @test isdefined(Therapy, :run)
            @test success(`true`)

            tw_cdn = tailwind_cdn(plugins = ["forms", "typography"])
            @test occursin("cdn.tailwindcss.com/forms", tw_cdn)
            @test occursin("cdn.tailwindcss.com/typography", tw_cdn)
            @test !occursin("\$(p)", tw_cdn)
        end

        @testset "P0-6: Task-local ErrorBoundary stack, Router hooks, and atomic RESOURCE_ID_COUNTER" begin
            @test Therapy.RESOURCE_ID_COUNTER isa Threads.Atomic{UInt64}

            t1_ok = Ref(false)
            t2_ok = Ref(false)
            gate1 = Channel{Nothing}(1)
            gate2 = Channel{Nothing}(1)

            t1 = @async begin
                Therapy.set_route_path!("/alpha")
                Therapy.set_route_params!(Dict(:id => "101"))
                Therapy.set_route_query!(Dict(:tab => "overview"))
                put!(gate1, nothing)
                take!(gate2)
                t1_ok[] = (
                    Therapy.use_location() == "/alpha" &&
                    Therapy.use_params()[:id] == "101" &&
                    Therapy.use_query()[:tab] == "overview" &&
                    current_error_boundary() === nothing
                )
            end
            t2 = @async begin
                take!(gate1)
                Therapy.set_route_path!("/beta")
                Therapy.set_route_params!(Dict(:id => "202"))
                Therapy.set_route_query!(Dict(:tab => "settings"))
                node = ErrorBoundary(fallback = (err, _reset) -> P(string(err))) do
                    t2_inside = try
                        Therapy.use_location() == "/beta" &&
                        Therapy.use_params()[:id] == "202" &&
                        current_error_boundary() !== nothing
                    finally
                        put!(gate2, nothing)
                    end
                    return Div(t2_inside ? "ok" : "bad")
                end
                t2_ok[] = occursin("ok", render_to_string(node))
            end
            wait(t1)
            wait(t2)
            @test t1_ok[]
            @test t2_ok[]
        end

        @testset "P0-7: ErrorBoundary, Resource registration, and Effect error routing" begin
            # ErrorBoundary types & synchronous catch
            eb_html = render_to_string(
                ErrorBoundary(fallback = (err, _reset) -> Span(:class => "eb-fb", sprint(showerror, err))) do
                    error("boom-sync")
                end,
            )
            @test occursin("eb-fb", eb_html)
            @test occursin("boom-sync", eb_html)

            # Unhandled effect errors rethrow instead of swallowing
            src, set_src = create_signal(0)
            @test_throws ErrorException create_effect(() -> error("effect-fail-init"))
            create_effect(() -> src() > 0 && error("effect-fail"))
            @test_throws ErrorException set_src(1)

            # Effect inside ErrorBoundary routes error to boundary instead of silently ignoring
            caught_err = Ref{Any}(nothing)
            render_to_string(
                ErrorBoundary(fallback = (err, _reset) -> (caught_err[] = err; Span("caught"))) do
                    create_effect(() -> error("effect-to-boundary"))
                    Div("child")
                end,
            )
            @test caught_err[] !== nothing
            @test occursin("effect-to-boundary", sprint(showerror, caught_err[]))

            # Resource invoked via (r::Resource)() registers in active SuspenseContext
            src_sig, _ = create_signal(5)
            src_memo = create_memo(() -> src_sig() * 2)
            r_pending = Resource{Int}(
                UInt64(999),
                Therapy.RESOURCE_LOADING,
                nothing,
                nothing,
                nothing,
                () -> 1,
                nothing,
                Set{Any}(),
            )
            s_html = render_to_string(
                Suspense(fallback = () -> Div("loading-res")) do
                    val = r_pending()
                    Div(string(val))
                end,
            )
            @test occursin("loading-res", s_html)

            # MemoGetter & SignalGetter accepted as reactive resource source
            m_src = create_memo(() -> src_sig() + 1)
            r_from_memo = create_resource(m_src, x -> x * 10)
            @test r_from_memo() == 60
        end

        @testset "P0-9: reactivity semantics (diamond memos, batch, dispose!, untrack, lazy Show, isequal, runtime)" begin
            # Diamond memo glitch-freedom
            a, set_a = create_signal(2)
            b = create_memo(() -> a() + 1)
            c = create_memo(() -> a() * 10)
            d_calls = Ref(0)
            seen_d = Int[]
            d = create_memo(() -> (d_calls[] += 1; b() + c()))
            eff_vals = Int[]
            create_effect(() -> push!(eff_vals, d()))
            @test eff_vals == [23]
            @test d_calls[] == 1

            set_a(3) # b=4, c=30, d=34 evaluated once without intermediate glitch
            @test eff_vals == [23, 34]
            @test d_calls[] == 2

            # batch() defers memo-backed effects until end of batch
            set_a_calls = length(eff_vals)
            batch() do
                set_a(4)
                set_a(5)
                @test length(eff_vals) == set_a_calls
            end
            @test eff_vals[end] == 56
            @test length(eff_vals) == set_a_calls + 1

            # dispose!(memo) stops updates & cleans subscriptions
            before_dispose = d()
            dispose!(d)
            set_a(10)
            @test d() == before_dispose
            @test length(eff_vals) == set_a_calls + 1 # effect reading disposed memo does not re-fire erroneously

            # untrack(fn) avoids subscribing enclosing effect/memo
            u_sig, set_u = create_signal(1)
            tracked, set_tracked = create_signal(10)
            untracked_reads = Ref(0)
            create_effect(() -> begin
                untracked_reads[] += 1
                _ = tracked() + untrack(() -> u_sig())
            end)
            @test untracked_reads[] == 1
            set_u(99)
            @test untracked_reads[] == 1
            set_tracked(20)
            @test untracked_reads[] == 2

            # isequal semantics for NaN and -0.0 in Signal
            f_sig, set_f = create_signal(NaN)
            f_runs = Ref(0)
            create_effect(() -> (f_runs[] += 1; f_sig()))
            @test f_runs[] == 1
            set_f(NaN) # NaN isequal NaN -> should NOT trigger redundant flush
            @test f_runs[] == 1
            set_f(0.0)
            @test f_runs[] == 2
            set_f(-0.0) # !isequal(0.0, -0.0) -> distinguishes signed zero
            @test f_runs[] == 3

            # Lazy Show: false branch not evaluated outside @island analysis
            eval_false = Ref(false)
            hidden_html = render_to_string(Show(false) do
                eval_false[] = true
                P("hidden")
            end)
            @test !eval_false[]
            @test hidden_html == "<span data-show=\"true\" style=\"display:none\"></span>"

            # SSR reactive boolean attribute
            dis, _ = create_signal(true)
            btn_html = render_to_string(Button(:disabled => dis, "Submit"))
            @test occursin(" disabled", btn_html)
            not_dis, _ = create_signal(false)
            btn_html2 = render_to_string(Button(:disabled => not_dis, "Submit"))
            @test !occursin("disabled", btn_html2)

            # WasmReactiveRuntime emits flushing field, _rt_reset recovery, !isequal, and batch_depth clamp
            rt_expr = sprint(show, Therapy._emit_reactive_flush_expr([:eff_a]))
            @test occursin("was_flushing = _STATE.flushing", rt_expr)
            @test occursin("_rt_reset", rt_expr)
            @test occursin("_STATE.batch_depth <= Int32(0)", rt_expr)
        end

        @testset "P0-4 & P0-5 & P0-8: Scalar multi-prop islands, Safari .catch() + module cache, Wasm batch/cleanup, Node execution" begin
            @island function Wave2bMultiProp(; prefix::String = "def", initial::Int = 0)
                local_dummy, _ = create_signal("not-a-prop")
                label, set_label = create_signal(prefix)
                count, set_count = create_signal(initial)
                Div(
                    Span(:id => "lp", local_dummy),
                    Span(:id => "lbl", label),
                    Span(:id => "cnt", count),
                    Button(:id => "inc", :on_click => () -> batch(() -> begin
                        set_count(count() + 1)
                        set_label("clicked")
                    end), "+"),
                )
            end

            h1 = render_to_string(Wave2bMultiProp(prefix = "Alpha", initial = 5))
            h2 = render_to_string(Wave2bMultiProp(prefix = "Beta", initial = 20))
            @test occursin("data-props=", h1)
            @test occursin("Alpha", h1)
            @test occursin("Beta", h2)

            # Must compile cleanly without throwing prop-specialization error
            mktempdir() do tmpd
                wpath = joinpath(tmpd, "wave2bmultiprop.wasm")
                out = compile_island(
                    :Wave2bMultiProp;
                    optimize_wasm = false,
                    wasm_out_path = wpath,
                    wasm_url = "/_therapy/islands/wave2bmultiprop.wasm",
                )
                @test out.wasm_size > 0
                @test occursin("window.__therapyWasmMods", out.js)
                @test occursin("WebAssembly.compileStreaming", out.js)
                @test occursin("WebAssembly.compile(", out.js)
                @test occursin("WebAssembly.instantiate(", out.js)
                @test occursin("ex = (result.instance || result).exports", out.js)
                @test occursin("ex._rt_reset", out.js)
                # Props bind by exact name even with a leading local signal
                @test occursin("props.prefix", out.js)
                @test occursin("props.initial", out.js)
                @test occursin("ex._init_s1()", out.js)
                @test occursin("ex._init_s2(", out.js)
            end

            # Safari streaming-failure fallback & shared module compilation verified in Node.js VM
            has_node = try
                success(`node --version`)
            catch
                false
            end
            if has_node
                @island function Wave2bLifecycleWasm(; initial::Int = 0)
                    a, set_a = create_signal(initial)
                    b, set_b = create_signal(0)
                    eff_n, set_eff_n = create_signal(0)
                    mounted_flag, set_mounted = create_signal(0)
                    create_effect(() -> js("window.__eff_vals.push(\$1)", a() + b()))
                    on_mount(() -> set_mounted(1))
                    on_cleanup(() -> js("window.__cleanups.push('js_' + (\$1))", a()))
                    on_cleanup(() -> set_a(0))
                    Div(
                        Span(:class => "a", a),
                        Span(:class => "b", b),
                        Span(:class => "mounted", mounted_flag),
                        Button(:class => "go", :on_click => () -> batch(() -> begin
                            set_a(a() + 2)
                            set_b(b() + 3)
                        end), "go"),
                        Button(:class => "focusbtn", :on_focus => () -> set_b(b() + 100), "focus"),
                    )
                end

                # SSR must NOT execute on_mount on server
                ssr_html = render_to_string(Wave2bLifecycleWasm(initial = 10))
                @test occursin(">0<", ssr_html) # mounted_flag stays 0 in SSR

                mktempdir() do tmpd
                    wpath = joinpath(tmpd, "wave2blifecyclewasm.wasm")
                    out = compile_island(
                        :Wave2bLifecycleWasm;
                        optimize_wasm = true,
                        wasm_out_path = wpath,
                        wasm_url = "/_therapy/islands/wave2blifecyclewasm.wasm",
                    )
                    @test occursin("_therapyUnsubs", out.js)
                    # Non-bubbling focus listener attaches directly with addEventListener
                    @test occursin("addEventListener(\"focus\"", out.js)

                    node_script = joinpath(tmpd, "test_safari_fallback.mjs")
                    runtime_js = Therapy.signal_runtime_js() * Therapy.therapy_wasm_runtime_js()
                    write(
                        node_script,
                        """
                        import fs from 'fs';
                        import vm from 'vm';

                        const RealWebAssembly = globalThis.WebAssembly;
                        const wasmBytes = fs.readFileSync($(JSON.json(wpath)));
                        let compileStreamingCalls = 0;
                        let compileFallbackCalls = 0;
                        let instantiateFromModuleCalls = 0;
                        let fetchCount = 0;

                        const makeEl = (tag, attrs = {}, cls = '') => {
                          const el = {
                            tagName: tag.toUpperCase(),
                            nodeType: 1,
                            style: {},
                            dataset: { ...attrs },
                            className: cls,
                            children: [],
                            listeners: {},
                            isConnected: true,
                            firstChild: null,
                            textContent: '',
                            querySelector(sel) {
                              for (const c of el.children) {
                                const m = sel.match(/\\[data-hk="(\\d+)"\\]/);
                                if (m && String(c.dataset.hk) === m[1]) return c;
                              }
                              return null;
                            },
                            querySelectorAll() { return []; },
                            addEventListener(ev, fn) {
                              (el.listeners[ev] = el.listeners[ev] || []).push(fn);
                            },
                            getAttribute(k) { return el.dataset[k]; },
                            setAttribute(k, v) { el.dataset[k] = v; },
                          };
                          return el;
                        };

                        const isl1 = makeEl('therapy-island', { component: 'wave2blifecyclewasm', props: '{"initial":10}' });
                        isl1.children = [
                          makeEl('span', { hk: '2' }, 'a'),
                          makeEl('span', { hk: '3' }, 'b'),
                          makeEl('span', { hk: '4' }, 'mounted'),
                          makeEl('button', { hk: '5' }, 'go'),
                          makeEl('button', { hk: '6' }, 'focusbtn'),
                        ];
                        isl1.children.forEach(c => c.parentNode = isl1);

                        const isl2 = makeEl('therapy-island', { component: 'wave2blifecyclewasm', props: '{"initial":50}' });
                        isl2.children = [
                          makeEl('span', { hk: '2' }, 'a'),
                          makeEl('span', { hk: '3' }, 'b'),
                          makeEl('span', { hk: '4' }, 'mounted'),
                          makeEl('button', { hk: '5' }, 'go'),
                          makeEl('button', { hk: '6' }, 'focusbtn'),
                        ];
                        isl2.children.forEach(c => c.parentNode = isl2);

                        const sandbox = {
                          console,
                          BigInt,
                          Number,
                          Boolean,
                          String,
                          Object,
                          Array,
                          Promise,
                          Error,
                          Math,
                          Uint8Array,
                          AbortController,
                          queueMicrotask,
                          setTimeout,
                          document: {
                            readyState: 'complete',
                            documentElement: { classList: { contains: () => false } },
                            querySelectorAll(sel) {
                              if (sel.includes('wave2blifecyclewasm')) return [isl1, isl2];
                              return [];
                            },
                            createDocumentFragment() { return { firstChild: null, appendChild() {}, querySelector: () => null }; },
                            createElement(t) { return makeEl(t); },
                          },
                          fetch: async () => {
                            fetchCount++;
                            return { ok: true, status: 200, arrayBuffer: async () => wasmBytes.buffer.slice(wasmBytes.byteOffset, wasmBytes.byteOffset + wasmBytes.byteLength) };
                          },
                          WebAssembly: {
                            compileStreaming: async () => {
                              compileStreamingCalls++;
                              throw new TypeError('Safari 26.2 simulated builtins compileStreaming failure');
                            },
                            compile: async (buf, opts) => {
                              compileFallbackCalls++;
                              if (!opts || !Array.isArray(opts.builtins) || opts.builtins[0] !== 'js-string') {
                                throw new Error('missing js-string builtin option');
                              }
                              return await RealWebAssembly.compile(buf, opts);
                            },
                            instantiate: async (mod, io) => {
                              instantiateFromModuleCalls++;
                              return await RealWebAssembly.instantiate(mod, io);
                            },
                          },
                        };
                        sandbox.window = sandbox;
                        sandbox.window.__eff_vals = [];
                        sandbox.window.__cleanups = [];

                        vm.createContext(sandbox);
                        vm.runInContext($(JSON.json(runtime_js)), sandbox);
                        vm.runInContext($(JSON.json(out.js)), sandbox);

                        await Promise.all([isl1._hydrationPromise, isl2._hydrationPromise]);
                        await new Promise(r => setTimeout(r, 30));

                        const a1Init = isl1.children[0].textContent;
                        const a2Init = isl2.children[0].textContent;
                        const mounted1 = isl1.children[2].textContent;

                        const preLen = sandbox.__eff_vals.length;
                        // Click triggers batch() coalescing set_a & set_b into single effect flush!
                        isl1.children[3].listeners ? null : null;
                        isl1.listeners.click[0]({ target: isl1.children[3] });
                        const afterBatchVal = isl1.children[0].textContent + ',' + isl1.children[1].textContent;
                        const effDelta = sandbox.__eff_vals.length - preLen;

                        // Non-bubbling focus listener attached directly on button!
                        isl1.children[4].listeners.focus[0]({ target: isl1.children[4] });
                        const afterFocusB = isl1.children[1].textContent;

                        // Execute cleanups (js + Julia signal setter)
                        for (const u of isl1._therapyUnsubs) u();

                        console.log(JSON.stringify({
                          compileStreamingCalls,
                          compileFallbackCalls,
                          instantiateFromModuleCalls,
                          a1Init,
                          a2Init,
                          mounted1,
                          effDelta,
                          lastEff: sandbox.__eff_vals[sandbox.__eff_vals.length - 1],
                          afterBatchVal,
                          afterFocusB,
                          cleanups: sandbox.__cleanups,
                          a1AfterCleanup: isl1.children[0].textContent,
                        }));
                        """,
                    )
                    res_raw = read(`node $node_script`, String)
                    res = JSON.parse(res_raw)
                    @test res["compileStreamingCalls"] == 1 # compiled ONCE per URL!
                    @test res["compileFallbackCalls"] == 1  # Safari .catch() compiled ONCE!
                    @test res["instantiateFromModuleCalls"] == 2 # instantiated twice from cached module!
                    @test res["a1Init"] == "10"
                    @test res["a2Init"] == "50"
                    @test res["mounted1"] == "1" # ran on client after hydration, not SSR!
                    @test res["effDelta"] == 1   # batch coalesced 2 signal writes to 1 effect run!
                    @test res["afterBatchVal"] == "12,3"
                    @test res["afterFocusB"] == "103"
                    @test res["cleanups"] == ["js_12"]
                    @test res["a1AfterCleanup"] == "0"
                end
            end
        end

        @testset "P0-10 & P1: Security (escaping, RFC 8259 JSON, preview traversal) & SnapshotNotebook mtime cache" begin
            # HTML escaping in <title> and 404.html + style escaping
            xss_app = App(
                title = "<script>alert(1)</script>",
                google_fonts = false,
                tailwind = false,
            )
            page_html = Therapy.generate_page(
                xss_app,
                "/",
                () -> Div(:style => "color: red\" onload=\"alert(1)", "body"),
                Therapy.CompiledInteractive[];
                for_build = true,
            )
            @test !occursin("<title><script>", page_html)
            @test occursin("&lt;script&gt;alert(1)&lt;/script&gt;", page_html)
            @test !occursin("fonts.googleapis.com", page_html)
            @test !occursin("onload=\"alert", page_html)

            # RFC 8259 valid JSON in data-props (NaN, Inf, quotes, control chars, newlines)
            @island function JsonEdgeIsland(; f::Float64 = 0.0, s::String = "")
                Div(Span(f), Span(s))
            end
            edge_html = render_to_string(JsonEdgeIsland(f = NaN, s = "line1\nline2\x01\"quote\\"))
            m = match(r"data-props=\"([^\"]*)\"", edge_html)
            @test m !== nothing
            unescaped = replace(
                replace(
                    replace(
                        replace(
                            replace(m[1], "&quot;" => "\""),
                            "&#39;" => "'",
                        ),
                        "&lt;" => "<",
                    ),
                    "&gt;" => ">",
                ),
                "&amp;" => "&",
            )
            parsed = JSON.parse(unescaped)
            @test parsed["f"] === nothing
            @test parsed["s"] == "line1\nline2\x01\"quote\\"

            # preview() sibling directory prefix traversal blocked
            mktempdir() do tmpd
                dist_dir = joinpath(tmpd, "dist")
                sib_dir = joinpath(tmpd, "dist-secret")
                mkpath(dist_dir)
                mkpath(sib_dir)
                write(joinpath(sib_dir, "secret.txt"), "top-secret")
                symlink(joinpath(sib_dir, "secret.txt"), joinpath(dist_dir, "leak.txt"))
                @test Therapy._resolve_preview_file(dist_dir, "", "/../dist-secret/secret.txt") == (:forbidden, nothing)
                @test Therapy._resolve_preview_file(dist_dir, "", "/leak.txt") == (:forbidden, nothing)
            end

            # SnapshotNotebook mtime cache invalidation
            mktempdir() do tmpd
                frag = joinpath(tmpd, "nb.fragment.html")
                write(frag, "<p>__PI_ASSETS_BASE__/v1</p>")
                s1 = render_to_string(SnapshotNotebook(frag; assets_base = "/assets"))
                @test occursin("/assets/v1", s1)
                sleep(0.05)
                write(frag, "<p>__PI_ASSETS_BASE__/v2</p>")
                # Bump mtime explicitly in case filesystem granularity is coarse (portable BSD+GNU format)
                Base.run(`touch -t 209901010000 $frag`)
                s2 = render_to_string(SnapshotNotebook(frag; assets_base = "/assets"))
                @test occursin("/assets/v2", s2)
            end

            # DOMBridge readOnly & boolean attributes
            dom_js = Therapy.dom_shims_js()
            @test occursin("readonly:'readOnly'", dom_js)
            @test occursin("novalidate:'noValidate'", dom_js)
            @test occursin("hidden:'hidden'", dom_js)

            # WasmRuntime avoids detached canvas allocation while preserving canvas2d glue
            rt_js = Therapy.therapy_wasm_runtime_js()
            @test !occursin("document.createElement('canvas')", rt_js)
            @test occursin("window.__tw_canvas_glue?window.__tw_canvas_glue(_target):{}", rt_js)
        end

        @testset "P0-2 & P1: App dynamic routes, [ ...slug ], _layout.jl + Outlet, ApiRoutes, hash_assets" begin
            mktempdir() do tmpd
                routes_d = joinpath(tmpd, "src", "routes")
                comps_d = joinpath(tmpd, "src", "components")
                mkpath(joinpath(routes_d, "users"))
                mkpath(joinpath(routes_d, "docs"))
                mkpath(joinpath(routes_d, "api"))
                mkpath(comps_d)

                write(joinpath(routes_d, "_layout.jl"), """
                () -> Div(:id => "page-content", :class => "root-lay", Outlet())
                """)
                write(joinpath(routes_d, "users", "_layout.jl"), """
                (params) -> Section(:class => "users-lay", Header("Users Layout"), Outlet())
                """)
                write(joinpath(routes_d, "index.jl"), """
                () -> H1("Index Root")
                """)
                write(joinpath(routes_d, "users", "new.jl"), """
                () -> P("New User Static")
                """)
                write(joinpath(routes_d, "users", "[id].jl"), """
                (params) -> P("User:", params[:id], "|Hook:", use_params()[:id], "|Q:", get(use_query(), :tab, "none"))
                """)
                write(joinpath(routes_d, "docs", "[...slug].jl"), """
                (params) -> P("CatchAll:", params[:slug])
                """)
                write(joinpath(routes_d, "api", "items.jl"), """
                Dict(
                    "GET" => (req, params) -> Dict("ok" => true, "q" => get(query_params(req), "x", "")),
                    "POST" => (req, params) -> json_response(Dict("created" => 1); status = 201),
                )
                """)
                write(joinpath(comps_d, "HashedBtn.jl"), """
                @island hydrate = :eager function HashedBtn(; initial::Int = 1)
                    c, set_c = create_signal(initial)
                    Button(:on_click => () -> set_c(c() + 1), Span(c))
                end
                """)
                write(joinpath(routes_d, "btn.jl"), """
                () -> Div(HashedBtn(initial = 3))
                """)

                app = App(
                    routes_dir = routes_d,
                    components_dir = comps_d,
                    title = "Wave2b Route App",
                    tailwind = false,
                    google_fonts = false,
                    hash_assets = true,
                    output_dir = joinpath(tmpd, "dist"),
                )

                # Serve dynamic routes + nested _layout.jl + API routes
                srv_port = begin
                    s = Sockets.listen(Sockets.IPv4("127.0.0.1"), 0)
                    _, p = Sockets.getsockname(s)
                    close(s)
                    Int(p)
                end
                handle = serve(app; port = srv_port, host = "127.0.0.1", optimize_wasm = false, async = true)
                base = "http://127.0.0.1:$(handle.port)"
                try
                    r_static = HTTP.get("$(base)/users/new")
                    b_static = String(r_static.body)
                    @test occursin("New User Static", b_static)
                    @test occursin("root-lay", b_static)
                    @test occursin("users-lay", b_static)

                    r_dyn = HTTP.get("$(base)/users/42?tab=profile")
                    b_dyn = String(r_dyn.body)
                    @test occursin("User:42|Hook:42|Q:profile", b_dyn)
                    @test occursin("users-lay", b_dyn)

                    r_ca = HTTP.get("$(base)/docs/guide/getting/started")
                    @test occursin("CatchAll:guide/getting/started", String(r_ca.body))

                    r_api_get = HTTP.get("$(base)/api/items?x=hello")
                    @test r_api_get.status == 200
                    api_json = JSON.parse(String(r_api_get.body))
                    @test api_json["ok"] == true && api_json["q"] == "hello"

                    r_api_post = HTTP.post("$(base)/api/items")
                    @test r_api_post.status == 201

                    r_api_405 = HTTP.request("DELETE", "$(base)/api/items"; status_exception = false)
                    @test r_api_405.status == 405

                    # hashed .wasm served cleanly
                    r_btn = HTTP.get("$(base)/btn")
                    m_wasm = match(r"/_therapy/islands/hashedbtn\.[0-9a-f]{8}\.wasm", String(r_btn.body))
                    @test m_wasm !== nothing
                    r_w = HTTP.get("$(base)$(m_wasm.match)")
                    @test r_w.status == 200
                    @test HTTP.header(r_w, "Content-Type") == "application/wasm"
                finally
                    close(handle)
                end
            end
        end

        @testset "P0-3: ClientRouter safe fallback, history commit order, observer/hydrating cleanup, head diff" begin
            cr = render_to_string(client_router_script(content_selector = "#page-content"))
            @test occursin("document.querySelector(CONFIG.contentSelector)", cr)
            @test occursin("document.querySelector('#therapy-content')", cr)
            @test occursin("commitHistory()", cr)
            @test occursin("window._therapyObservers", cr)
            @test occursin("isl._therapyAbort.abort()", cr)
            @test occursin("m.remove()", cr)
            @test occursin("strat === 'idle'", cr)
            @test occursin("isSignalRuntime && window.__tw && window.__therapy", cr)
            # pushState must happen AFTER fetch+DOMParser (inside commitQueue, not in navigate before loadPage!)
            nav_pos = findfirst("async function navigate", cr)
            load_call = findnext("await loadPage", cr, first(nav_pos))
            push_pos = findnext("history.pushState", cr, first(nav_pos))
            @test first(load_call) < first(push_pos)
        end
    finally
        empty!(Therapy.ISLAND_REGISTRY)
        merge!(Therapy.ISLAND_REGISTRY, saved_islands)
        Therapy.clear_island_prop_variants!()
    end
end
