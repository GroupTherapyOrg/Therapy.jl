using Test
using Therapy

@island function BackendCacheDemoIsland(; start::Int = 5)
    v, set_v = create_signal(start)
    return Div(
        Button(:on_click => () -> set_v(v() + 1), "+"),
        Span(v),
    )
end

@testset "Wasm Backend Adapter & Cache (Backend.jl)" begin
    @testset "WasmPlatformSpec & Julia PR #64675 triplet" begin
        spec = WasmPlatformSpec()
        @test spec.arch === :wasm32
        @test spec.os === :unknown
        @test spec.libc === :unknown
        @test spec.abi === :gc
        @test wasm_platform_triplet(spec) == "wasm32-unknown-unknown-gc"

        wasi = WasmPlatformSpec(arch = :wasm32, os = :wasi, libc = :musl, abi = :preview2)
        @test wasm_platform_triplet(wasi) == "wasm32-wasi-musl-preview2"

        fp1 = wasm_backend_fingerprint()
        fp2 = wasm_backend_fingerprint()
        @test length(fp1) == 64
        @test fp1 == fp2
    end

    @testset "Content-addressed island WASM cache hit & invalidation" begin
        mktempdir() do cache_dir
            withenv("THERAPY_CACHE" => "1", "THERAPY_CACHE_DIR" => cache_dir) do
                @test wasm_cache_dir() == abspath(cache_dir)
                @test clear_wasm_cache!() == 0

                out1 = compile_island(:BackendCacheDemoIsland; optimize_wasm = false)
                @test out1.wasm_size > 0
                cached_files = filter(f -> endswith(f, ".wasm"), readdir(cache_dir))
                @test length(cached_files) == 1

                # Second compile hits disk cache and returns byte-identical WASM
                out2 = compile_island(:BackendCacheDemoIsland; optimize_wasm = false)
                @test out2.wasm_bytes == out1.wasm_bytes
                @test length(filter(f -> endswith(f, ".wasm"), readdir(cache_dir))) == 1

                # Different opt setting writes a distinct cache entry
                out3 = compile_island(:BackendCacheDemoIsland; optimize_wasm = true)
                @test out3.wasm_size > 0
                @test length(filter(f -> endswith(f, ".wasm"), readdir(cache_dir))) == 2

                @test clear_wasm_cache!() == 2
                @test isempty(filter(f -> endswith(f, ".wasm"), readdir(cache_dir)))
            end

            withenv("THERAPY_CACHE" => "0", "THERAPY_CACHE_DIR" => cache_dir) do
                @test wasm_cache_dir() === nothing
            end
        end
    end
end

@testset "SnapshotNotebook Component" begin
    mktempdir() do dir
        frag = joinpath(dir, "demo.fragment.html")
        write(
            frag,
            """<pluto-notebook><script data-therapy-rerun src="__PI_ASSETS_BASE__/demo.islands/shim.js"></script><div id="out-1">hello</div></pluto-notebook>""",
        )

        node = SnapshotNotebook(frag; assets_base = "/Therapy.jl/notebooks-static/")
        html = render_to_string(node)
        @test occursin("therapy-snapshot-notebook", html)
        @test occursin("data-snapshot-notebook=\"demo\"", html)
        @test occursin("/Therapy.jl/notebooks-static/demo.islands/shim.js", html)
        @test !occursin("__PI_ASSETS_BASE__", html)

        missing_node = SnapshotNotebook(joinpath(dir, "nope.fragment.html"))
        missing_html = render_to_string(missing_node)
        @test occursin("data-snapshot-missing=\"true\"", missing_html)
        @test occursin("Snapshot notebook fragment not found", missing_html)

        @test isempty(load_snapshot_notebooks(dir))
        write(
            joinpath(dir, "index.json"),
            """[{"slug":"demo","title":"Demo Lab","status":"interactive"}]""",
        )
        items = load_snapshot_notebooks(dir)
        @test length(items) == 1
        @test items[1]["slug"] == "demo"
        @test items[1]["title"] == "Demo Lab"
    end
end
