# HostExtension watch_files cache invalidation and dev-server watching tests

using Test
using HTTP
using JSON
using Sockets
using Therapy

@testset "HostExtension: watch_files, Cache Invalidation, and Dev Watcher" begin
    @testset "HostExtension constructors and watch_files/watch_paths normalization" begin
        # 5-argument backward-compatible positional constructor
        ext5 = HostExtension(
            "PosExt",
            ["pos_mod"],
            () -> "",
            (_a, _s, _m) -> (Expr[], Expr[]),
            (_a, _s, _c) -> String[],
        )
        @test ext5.name == "PosExt"
        @test ext5.host_modules == ["pos_mod"]
        @test isempty(ext5.watch_files)

        # Keyword constructor merges and deduplicates watch_files + watch_paths
        mktempdir() do tmp
            f1 = joinpath(tmp, "runtime.js")
            f2 = joinpath(tmp, "shader.wgsl")
            write(f1, "// v1")
            write(f2, "// wgsl v1")
            ext = HostExtension(;
                name = "KwExt",
                host_modules = ["kw_mod"],
                watch_files = [f1, f2],
                watch_paths = [f1, tmp],
            )
            @test length(ext.watch_files) == 3
            @test abspath(f1) in ext.watch_files
            @test abspath(f2) in ext.watch_files
            @test abspath(tmp) in ext.watch_files

            expanded = Therapy._expand_host_extension_watch_files([ext])
            @test abspath(f1) in expanded
            @test abspath(f2) in expanded
        end
    end

    @testset "Tier-1 and Tier-2 Wasm cache invalidation on watch_files edits" begin
        mktempdir() do tmp
            cache_dir = joinpath(tmp, "cache")
            mkpath(cache_dir)
            watched_js = joinpath(tmp, "ext_runtime.js")
            watched_dir = joinpath(tmp, "ext_assets")
            mkpath(watched_dir)
            dir_asset = joinpath(watched_dir, "helper.js")
            island_file = joinpath(tmp, "HostExtCacheIsland.jl")

            write(watched_js, "window.__testExtVer = 1;")
            write(dir_asset, "const HELPER_V = 1;")
            write(
                island_file,
                """
                @island function HostExtCacheIsland()
                    count, set_count = create_signal(0)
                    Div(
                        Button(:on_click => () -> set_count(count() + 1), "Inc"),
                        Span(count),
                    )
                end
                """,
            )

            prev_cache_dir = get(ENV, "THERAPY_CACHE_DIR", nothing)
            prev_cache_flag = get(ENV, "THERAPY_CACHE", nothing)
            ext_name = "TestWatchExt_$(rand(UInt32))"

            try
                ENV["THERAPY_CACHE_DIR"] = cache_dir
                ENV["THERAPY_CACHE"] = "1"

                Base.include(Main, island_file)

                ext = HostExtension(;
                    name = ext_name,
                    host_modules = String[],
                    runtime_js = () -> read(watched_js, String),
                    watch_files = [watched_js],
                    watch_paths = [watched_dir],
                )
                register_host_extension!(ext)

                # 1. Cold compile -> live
                tel1 = Ref{Any}(nothing)
                out1 = compile_island(:HostExtCacheIsland; optimize_wasm = false, use_preanalysis_cache = true, telemetry = tel1)
                @test out1.wasm_size > 0
                @test tel1[] !== nothing
                @test tel1[].from_cache == false
                @test tel1[].cache_tier == "live"
                key1 = tel1[].cache_key
                @test abspath(watched_js) in tel1[].dep_files
                @test abspath(dir_asset) in tel1[].dep_files

                # 2. Immediate recompile -> Tier-1 cache hit
                tel2 = Ref{Any}(nothing)
                out2 = compile_island(:HostExtCacheIsland; optimize_wasm = false, use_preanalysis_cache = true, telemetry = tel2)
                @test tel2[].from_cache == true
                @test tel2[].cache_tier == "tier1"
                @test tel2[].cache_key == key1
                @test out2.wasm_bytes == out1.wasm_bytes

                # 3. Bypass Tier-1 -> Tier-2 cache hit
                tel2b = Ref{Any}(nothing)
                compile_island(
                    :HostExtCacheIsland;
                    optimize_wasm = false,
                    use_preanalysis_cache = false,
                    telemetry = tel2b,
                )
                @test tel2b[].from_cache == true
                @test tel2b[].cache_tier == "tier2"
                @test tel2b[].cache_key == key1

                # 4. Edit watched_js -> invalidates BOTH Tier-1 and Tier-2!
                write(watched_js, "window.__testExtVer = 2;")
                tel3 = Ref{Any}(nothing)
                compile_island(:HostExtCacheIsland; optimize_wasm = false, use_preanalysis_cache = true, telemetry = tel3)
                @test tel3[].from_cache == false
                @test tel3[].cache_tier == "live"
                key3 = tel3[].cache_key
                @test key3 != key1

                # 5. Subsequent recompile -> Tier-1 hit on new key
                tel4 = Ref{Any}(nothing)
                compile_island(:HostExtCacheIsland; optimize_wasm = false, use_preanalysis_cache = true, telemetry = tel4)
                @test tel4[].from_cache == true
                @test tel4[].cache_tier == "tier1"
                @test tel4[].cache_key == key3

                # 6. Edit file inside watch_paths directory -> invalidates cache again!
                write(dir_asset, "const HELPER_V = 2;")
                tel5 = Ref{Any}(nothing)
                compile_island(:HostExtCacheIsland; optimize_wasm = false, use_preanalysis_cache = true, telemetry = tel5)
                @test tel5[].from_cache == false
                @test tel5[].cache_tier == "live"
                @test tel5[].cache_key != key3
            finally
                delete!(Therapy.ISLAND_REGISTRY, :HostExtCacheIsland)
                unregister_host_extension!(ext_name)
                if prev_cache_dir === nothing
                    delete!(ENV, "THERAPY_CACHE_DIR")
                else
                    ENV["THERAPY_CACHE_DIR"] = prev_cache_dir
                end
                if prev_cache_flag === nothing
                    delete!(ENV, "THERAPY_CACHE")
                else
                    ENV["THERAPY_CACHE"] = prev_cache_flag
                end
            end
        end
    end

    @testset "Tier-2 cache key changes when keep_exprs or phase2_exprs change" begin
        k_a = Therapy._compute_island_cache_key(;
            component_name = "KeyTest",
            island_mod_name = :ModA,
            phase2_exprs = Expr[:(const _X = 1)],
            keep_exprs = Expr[:(_ext_hook_a())],
            host_modules = String["dom"],
            host_extensions_desc = "ext-v1",
            optimize = false,
            opt_level = :Os,
            platform = DEFAULT_WASM_PLATFORM,
            canvas_provider_name = "none",
            source_fns = Any[],
        )
        k_b = Therapy._compute_island_cache_key(;
            component_name = "KeyTest",
            island_mod_name = :ModB,
            phase2_exprs = Expr[:(const _X = 1)],
            keep_exprs = Expr[:(_ext_hook_b())],
            host_modules = String["dom"],
            host_extensions_desc = "ext-v1",
            optimize = false,
            opt_level = :Os,
            platform = DEFAULT_WASM_PLATFORM,
            canvas_provider_name = "none",
            source_fns = Any[],
        )
        k_c = Therapy._compute_island_cache_key(;
            component_name = "KeyTest",
            island_mod_name = :ModC,
            phase2_exprs = Expr[:(const _X = 1)],
            keep_exprs = Expr[:(_ext_hook_a())],
            host_modules = String["dom"],
            host_extensions_desc = "ext-v2",
            optimize = false,
            opt_level = :Os,
            platform = DEFAULT_WASM_PLATFORM,
            canvas_provider_name = "none",
            source_fns = Any[],
        )
        @test k_a != k_b
        @test k_a != k_c
    end

    @testset "dev() file watcher triggers rebuild on HostExtension watch_files edit" begin
        saved_islands = copy(Therapy.ISLAND_REGISTRY)
        empty!(Therapy.ISLAND_REGISTRY)
        try
        mktempdir() do tmp
            routes_dir = joinpath(tmp, "src", "routes")
            comps_dir = joinpath(tmp, "src", "components")
            ext_dir = joinpath(tmp, "ext_runtime")
            mkpath(routes_dir)
            mkpath(comps_dir)
            mkpath(ext_dir)

            watched_file = joinpath(ext_dir, "bridge.js")
            write(watched_file, "window.__bridgeVer = 1;")

            write(
                joinpath(routes_dir, "index.jl"),
                """
                function IndexPage()
                    Div(H1("HostExt Dev Test"), Therapy.signal_runtime_script())
                end
                IndexPage
                """,
            )

            ext_name = "DevWatchExt_$(rand(UInt32))"
            ext = HostExtension(;
                name = ext_name,
                runtime_js = () -> read(watched_file, String),
                watch_files = [watched_file],
            )
            register_host_extension!(ext)

            srv = Sockets.listen(Sockets.IPv4("127.0.0.1"), 0)
            _, port = Sockets.getsockname(srv)
            close(srv)
            port = Int(port)

            app = App(;
                routes_dir = routes_dir,
                components_dir = comps_dir,
                tailwind = false,
                title = "HostExt Dev Watch",
            )
            handle = dev(app; port = port, host = "127.0.0.1", eager = false, async = true, watch_app_file = false)
            try
                base_url = "http://127.0.0.1:$port"
                r1 = HTTP.get("$base_url/")
                @test r1.status == 200
                @test occursin("__bridgeVer = 1", String(r1.body))

                st1 = JSON.parse(String(HTTP.get("$base_url/_therapy/status").body))
                bid1 = Int(st1["build_id"])

                # Edit the watched extension file on disk and wait for HMR rebuild
                wait_task = @async HTTP.get("$base_url/_therapy/wait?since=$bid1&timeout=5")
                sleep(0.15)
                write(watched_file, "window.__bridgeVer = 2;")

                wresp = fetch(wait_task)
                @test wresp.status == 200
                st2 = JSON.parse(String(wresp.body))
                @test Int(st2["build_id"]) > bid1

                r2 = HTTP.get("$base_url/")
                @test r2.status == 200
                @test occursin("__bridgeVer = 2", String(r2.body))
            finally
                close(handle)
                unregister_host_extension!(ext_name)
            end
        end
        finally
            empty!(Therapy.ISLAND_REGISTRY)
            merge!(Therapy.ISLAND_REGISTRY, saved_islands)
        end
    end

    @testset "_is_project_local_file enforces trailing path separator" begin
        mktempdir() do tmp
            proj = joinpath(tmp, "myproj")
            sibling = joinpath(tmp, "myproj_sibling")
            sibling2 = joinpath(tmp, "myproj2")
            mkpath(joinpath(proj, "src"))
            mkpath(joinpath(sibling, "src"))
            mkpath(joinpath(sibling2, "src"))

            @test Therapy._is_project_local_file(joinpath(proj, "src", "app.jl"), proj) == true
            @test Therapy._is_project_local_file(proj, proj) == true
            @test Therapy._is_project_local_file(joinpath(sibling, "src", "other.jl"), proj) == false
            @test Therapy._is_project_local_file(joinpath(sibling2, "src", "other.jl"), proj) == false
            @test Therapy._is_project_local_file("", proj) == false
            @test Therapy._is_project_local_file(joinpath(abspath(Sys.STDLIB), "Test", "src", "Test.jl"), proj) == false
        end
    end

    @testset "_io.bindExports hook emitted after WebAssembly.instantiate" begin
        @island function BindExportsProbeIsland()
            n, set_n = create_signal(1)
            Div(Button(:on_click => () -> set_n(n() + 1), Span(n)))
        end
        try
            out = compile_island(:BindExportsProbeIsland; optimize_wasm = false)
            @test occursin("ex = (result.instance || result).exports;", out.js)
            @test occursin("if (_io && typeof _io.bindExports === 'function') _io.bindExports(ex);", out.js)

            # Verify bindExports is emitted immediately after ex assignment and before _init()
            pos_ex = findfirst("ex = (result.instance || result).exports;", out.js)
            pos_bind = findfirst("if (_io && typeof _io.bindExports === 'function') _io.bindExports(ex);", out.js)
            pos_init = findfirst("ex._init();", out.js)
            @test pos_ex !== nothing && pos_bind !== nothing && pos_init !== nothing
            @test first(pos_ex) < first(pos_bind) < first(pos_init)

            # Verify WasmRuntime.jl chains multiple extension bindExports hooks cleanly
            rt_js = Therapy.therapy_wasm_runtime_js()
            @test occursin("mk==='bindExports'", rt_js)
        @test occursin("_bxs.push", rt_js)
        # Execute generated runtime JS in Node with 3 distinct bindExports hooks (catches var-scoping recursion!)
        node_bin = Sys.which("node")
        if node_bin !== nothing
            node_script = """
            globalThis.window = {};
            globalThis.document = { querySelector: () => null };
            """ * rt_js * """
            const order = [];
            window.__tw_ext = {
                extA: () => ({ bindExports: (ex) => order.push('A:' + ex.tag) }),
                extB: () => ({ bindExports: (ex) => order.push('B:' + ex.tag) }),
                extC: () => ({ bindExports: (ex) => order.push('C:' + ex.tag) }),
            };
            const io = window.__tw.io({ querySelector: () => null });
            io.bindExports({ tag: 42 });
            process.stdout.write(order.join(','));
            """
            out = read(Cmd([node_bin, "-e", node_script]), String)
            @test out == "A:42,B:42,C:42"

            # Mixed attached io.bindExports + returned { bindExports } + attached io.bindExports
            mixed_script = """
            globalThis.window = {};
            globalThis.document = { querySelector: () => null };
            """ * rt_js * """
            const order = [];
            window.__tw_ext = {
                extA: (el, io) => { io.bindExports = (ex) => order.push('A:' + ex.tag); },
                extB: () => ({ bindExports: (ex) => order.push('B:' + ex.tag), modB: 1 }),
                extC: (el, io) => { io.bindExports = (ex) => order.push('C:' + ex.tag); return { modC: 2 }; },
            };
            const io = window.__tw.io({ querySelector: () => null });
            io.bindExports({ tag: 7 });
            process.stdout.write(order.join(',') + '|' + io.modB + '|' + io.modC);
            """
            mixed_out = read(Cmd([node_bin, "-e", mixed_script]), String)
            @test mixed_out == "A:7,B:7,C:7|1|2"
        end
        finally
            delete!(Therapy.ISLAND_REGISTRY, :BindExportsProbeIsland)
        end
    end

    @testset "HostExtension .jl hot-reload and cache-poisoning prevention" begin
        mktempdir() do tmp
            # Sandbox module so tests never pollute Main
            mod = Core.eval(Main, :(module $(Symbol("HostExtReloadTestMod_", rand(UInt32))) end))

            fn_file = joinpath(tmp, "ext_fns.jl")
            write(fn_file, "ext_val() = 111\n")
            res1 = Therapy._reload_host_extension_file(mod, fn_file)
            @test res1.status == :ok
            @test Base.invokelatest(() -> getfield(mod, :ext_val)()) == 111

            # Function-only edit hot-reloads cleanly into the target module
            write(fn_file, "ext_val() = 222\n")
            res2 = Therapy._reload_host_extension_file(mod, fn_file)
            @test res2.status == :ok
            @test Base.invokelatest(() -> getfield(mod, :ext_val)()) == 222

            # Struct redefinition succeeds on Julia 1.12+ or returns :restart_required on Julia 1.11
            st_file = joinpath(tmp, "ext_structs.jl")
            write(st_file, "struct HotReloadProbeStruct\n    x::Int\nend\n")
            @test Therapy._reload_host_extension_file(mod, st_file).status == :ok
            write(st_file, "struct HotReloadProbeStruct\n    x::Int\n    y::Int\nend\n")
            res_st = Therapy._reload_host_extension_file(mod, st_file)
            @test res_st.status in (:ok, :restart_required)

            # Attempting to reload into a closed/imported binding returns :restart_required
            closed_file = joinpath(tmp, "ext_closed.jl")
            write(closed_file, "Base.sin = 1\n")
            res_closed = Therapy._reload_host_extension_file(mod, closed_file)
            @test res_closed.status == :restart_required

            # Syntax/load error returns :error
            bad_file = joinpath(tmp, "ext_bad.jl")
            write(bad_file, "function broken(\n")
            res_bad = Therapy._reload_host_extension_file(mod, bad_file)
            @test res_bad.status == :error

            # Non-.jl asset files succeed immediately without Base.include
            wgsl_file = joinpath(tmp, "shader.wgsl")
            write(wgsl_file, "@fragment fn main() -> @location(0) vec4<f32> { return vec4<f32>(1.0); }\n")
            @test Therapy._reload_host_extension_file(mod, wgsl_file).status == :ok

            # persist_cache = false prevents writing stale Tier-1/Tier-2 cache artifacts
            cache_dir = joinpath(tmp, "wasm_cache")
            withenv("THERAPY_CACHE_DIR" => cache_dir) do
                @island function PersistCacheProbeIsland()
                    c, set_c = create_signal(0)
                    Div(Button(:on_click => () -> set_c(c() + 1), Span(c)))
                end
                try
                    out = compile_island(:PersistCacheProbeIsland; optimize_wasm = false, persist_cache = false)
                    @test out.wasm_size > 0
                    cached_wasms = isdir(cache_dir) ? filter(f -> endswith(f, ".wasm"), readdir(cache_dir)) : String[]
                    cached_t1 = isdir(joinpath(cache_dir, "islands")) ? readdir(joinpath(cache_dir, "islands")) : String[]
                    @test isempty(cached_wasms)
                    @test isempty(cached_t1)

                    # Positive control: persist_cache = true populates cache_dir
                    out_cached = compile_island(:PersistCacheProbeIsland; optimize_wasm = false, persist_cache = true)
                    @test out_cached.wasm_size > 0
                    cached_wasms_after = isdir(cache_dir) ? filter(f -> endswith(f, ".wasm"), readdir(cache_dir)) : String[]
                    cached_t1_after = isdir(joinpath(cache_dir, "islands")) ? readdir(joinpath(cache_dir, "islands")) : String[]
                    @test !isempty(cached_wasms_after)
                    @test !isempty(cached_t1_after)
                finally
                    delete!(Therapy.ISLAND_REGISTRY, :PersistCacheProbeIsland)
                end
            end
        end
    end

    @testset "_resolve_host_extension_reload_module skips Therapy default closures" begin
        mktempdir() do tmp
            user_mod = Core.eval(Main, :(module $(Symbol("HostExtResolveUserMod_", rand(UInt32))) end))
            cb_file = joinpath(tmp, "user_runtime.jl")
            helper_file = joinpath(tmp, "user_helper.jl")
            default_only_file = joinpath(tmp, "default_only.jl")
            write(cb_file, "make_runtime_js() = \"\"\n")
            write(helper_file, "helper_val() = 1\n")
            write(default_only_file, "default_val() = 2\n")
            Base.include(user_mod, cb_file)
            user_rt_fn = Base.invokelatest(getfield, user_mod, :make_runtime_js)

            ext_user_name = "ResolveModUserExt_" * string(rand(UInt32))
            ext_default_name = "ResolveModDefaultExt_" * string(rand(UInt32))
            try
                # Extension defaults phase2_exprs (closure lives in module Therapy)
                # and provides runtime_js in user_mod.
                register_host_extension!(HostExtension(
                    name = ext_user_name,
                    runtime_js = user_rt_fn,
                    watch_files = [cb_file, helper_file],
                ))

                # Exact callback file match resolves to user_mod, never Therapy
                resolved_cb = Therapy._resolve_host_extension_reload_module(cb_file)
                @test resolved_cb === user_mod
                @test resolved_cb !== Therapy

                # Watched helper file resolves via ext_mod to user_mod, never Therapy
                resolved_helper = Therapy._resolve_host_extension_reload_module(helper_file)
                @test resolved_helper === user_mod
                @test resolved_helper !== Therapy

                # HostExtension.jl (where Therapy default closures are defined) must never resolve to Therapy
                host_ext_src = joinpath(pkgdir(Therapy), "src", "Compiler", "HostExtension.jl")
                resolved_internal = Therapy._resolve_host_extension_reload_module(host_ext_src)
                @test resolved_internal !== Therapy
                @test resolved_internal === Main

                # Extension with all default callbacks falls back to Main, never Therapy
                register_host_extension!(HostExtension(
                    name = ext_default_name,
                    watch_files = [default_only_file],
                ))
                resolved_default = Therapy._resolve_host_extension_reload_module(default_only_file)
                @test resolved_default === Main
                @test resolved_default !== Therapy
            finally
                unregister_host_extension!(ext_user_name)
                unregister_host_extension!(ext_default_name)
            end
        end
    end
end
