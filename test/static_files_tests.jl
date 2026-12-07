# O(1) static mount lookup, ETag/304, HTTP Range/206, and asset_url tests

using Test
using HTTP
using Sockets
using Therapy

function _sf_find_free_port()
    srv = Sockets.listen(Sockets.IPv4("127.0.0.1"), 0)
    _, port = Sockets.getsockname(srv)
    close(srv)
    return Int(port)
end

@testset "Static Files: O(1) Lookup, ETag/304, Range/206, and asset_url" begin
    @testset "O(1) find_static_mount, ETag/304, Range/206, and HEAD on cached and dynamic mounts" begin
        mktempdir() do tmp
            pub = joinpath(tmp, "public")
            mkpath(pub)
            txt_path = joinpath(pub, "hello.txt")
            bin_path = joinpath(pub, "mesh.bin")
            write(txt_path, "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")
            raw_bytes = UInt8[UInt8(i % 256) for i in 0:511]
            write(bin_path, raw_bytes)

            app_static = App(; tailwind = false)
            staticfiles(app_static, pub, "static"; headers = ["Cache-Control" => "public, max-age=3600"])

            app_dyn = App(; tailwind = false)
            dynamicfiles(app_dyn, pub, "dyn")

            # O(1) dictionary lookup
            m_txt = Therapy.find_static_mount(app_static, "/static/hello.txt")
            m_bin = Therapy.find_static_mount(app_static, "/static/mesh.bin")
            @test m_txt !== nothing
            @test m_bin !== nothing
            @test Therapy.find_static_mount(app_static, "/static/missing.txt") === nothing
            @test haskey(app_static._static_mount_index, "/static/hello.txt")
            @test haskey(app_dyn._static_mount_index, "/dyn/mesh.bin")

            for (label, m) in (("staticfiles (cached)", m_txt), ("dynamicfiles (disk)", Therapy.find_static_mount(app_dyn, "/dyn/hello.txt")))
                # 1. Initial 200 OK with ETag and Accept-Ranges
                req_get = HTTP.Request("GET", m.mountpath)
                r200 = Therapy.serve_mount(m, req_get)
                @test r200.status == 200
                @test String(r200.body) == "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
                @test HTTP.header(r200, "Accept-Ranges") == "bytes"
                etag = HTTP.header(r200, "ETag")
                @test !isempty(etag)
                @test HTTP.header(r200, "Content-Length") == "36"

                # 2. If-None-Match exact -> 304 Not Modified
                req_304 = HTTP.Request("GET", m.mountpath, ["If-None-Match" => etag])
                r304 = Therapy.serve_mount(m, req_304)
                @test r304.status == 304
                @test isempty(r304.body)
                @test HTTP.header(r304, "ETag") == etag

                # 3. If-None-Match comma-separated list and wildcard -> 304
                req_304_list = HTTP.Request("GET", m.mountpath, ["If-None-Match" => "\"other\", $etag"])
                @test Therapy.serve_mount(m, req_304_list).status == 304
                req_304_star = HTTP.Request("GET", m.mountpath, ["If-None-Match" => "*"])
                @test Therapy.serve_mount(m, req_304_star).status == 304

                # 4. If-None-Match mismatch -> 200 OK
                req_miss = HTTP.Request("GET", m.mountpath, ["If-None-Match" => "\"stale-tag\""])
                @test Therapy.serve_mount(m, req_miss).status == 200

                # 5. Range: bytes=0-9 -> 206 Partial Content
                req_r1 = HTTP.Request("GET", m.mountpath, ["Range" => "bytes=0-9"])
                r206 = Therapy.serve_mount(m, req_r1)
                @test r206.status == 206
                @test String(r206.body) == "0123456789"
                @test HTTP.header(r206, "Content-Range") == "bytes 0-9/36"
                @test HTTP.header(r206, "Content-Length") == "10"
                @test HTTP.header(r206, "Accept-Ranges") == "bytes"
                @test HTTP.header(r206, "ETag") == etag

                # 6. Open-ended range: bytes=30-
                req_r2 = HTTP.Request("GET", m.mountpath, ["Range" => "bytes=30-"])
                r206_open = Therapy.serve_mount(m, req_r2)
                @test r206_open.status == 206
                @test String(r206_open.body) == "UVWXYZ"
                @test HTTP.header(r206_open, "Content-Range") == "bytes 30-35/36"

                # 7. Suffix range: bytes=-6
                req_r3 = HTTP.Request("GET", m.mountpath, ["Range" => "bytes=-6"])
                r206_suf = Therapy.serve_mount(m, req_r3)
                @test r206_suf.status == 206
                @test String(r206_suf.body) == "UVWXYZ"
                @test HTTP.header(r206_suf, "Content-Range") == "bytes 30-35/36"

                # 8. Clamped end range: bytes=32-9999
                req_r4 = HTTP.Request("GET", m.mountpath, ["Range" => "bytes=32-9999"])
                r206_clamp = Therapy.serve_mount(m, req_r4)
                @test r206_clamp.status == 206
                @test String(r206_clamp.body) == "WXYZ"
                @test HTTP.header(r206_clamp, "Content-Range") == "bytes 32-35/36"

                # 9. Out-of-bounds range -> 416 Range Not Satisfiable
                req_416 = HTTP.Request("GET", m.mountpath, ["Range" => "bytes=100-200"])
                r416 = Therapy.serve_mount(m, req_416)
                @test r416.status == 416
                @test HTTP.header(r416, "Content-Range") == "bytes */36"
                @test isempty(r416.body)

                # 10. If-Range mismatch -> falls back to 200 OK full body
                req_ifr = HTTP.Request("GET", m.mountpath, ["Range" => "bytes=0-4", "If-Range" => "\"old\""])
                r_ifr = Therapy.serve_mount(m, req_ifr)
                @test r_ifr.status == 200
                @test length(r_ifr.body) == 36

                # 11. HEAD request returns headers with empty body
                req_head = HTTP.Request("HEAD", m.mountpath)
                r_head = Therapy.serve_mount(m, req_head)
                @test r_head.status == 200
                @test isempty(r_head.body)
                @test HTTP.header(r_head, "Content-Length") == "36"
                @test HTTP.header(r_head, "ETag") == etag
            end

            # Binary asset byte-exact Range slicing (cached & disk-seeking)
            for m in (m_bin, Therapy.find_static_mount(app_dyn, "/dyn/mesh.bin"))
                r_slice = Therapy.serve_mount(m, HTTP.Request("GET", m.mountpath, ["Range" => "bytes=128-255"]))
                @test r_slice.status == 206
                @test r_slice.body == raw_bytes[129:256]
                @test HTTP.header(r_slice, "Content-Range") == "bytes 128-255/512"
            end
        end
    end

    @testset "asset_url cache-busting helper" begin
        mktempdir() do tmp
            pub = joinpath(tmp, "public")
            mkpath(pub)
            js_file = joinpath(pub, "app.js")
            write(js_file, "console.log('v1');")

            app = App(; tailwind = false, base_path = "/myapp")
            staticfiles(app, pub, "static")

            u1 = asset_url(app, "/static/app.js")
            @test startswith(u1, "/myapp/static/app.js?v=")
            @test length(split(u1, "?v=")[2]) == 8

            # Preserves existing query parameters
            u1_q = asset_url(app, "/static/app.js?mode=1")
            @test occursin("?mode=1&v=", u1_q)

            # Standalone asset_url with explicit file
            u_standalone = asset_url("static/app.js"; file = js_file)
            @test startswith(u_standalone, "/static/app.js?v=")
            @test split(u_standalone, "?v=")[2] == split(u1, "?v=")[2]

            # Updating file contents updates the hash
            sleep(0.02)
            write(js_file, "console.log('v2-updated');")
            u2 = asset_url(app, "/static/app.js")
            @test u2 != u1

            # Missing asset returns normalized path unchanged
            @test asset_url(app, "/static/does-not-exist.js") == "/myapp/static/does-not-exist.js"
        end
    end

    @testset "Live HTTP server ETag/304 and Range/206 in serve() and dev()" begin
        saved_islands = copy(Therapy.ISLAND_REGISTRY)
        empty!(Therapy.ISLAND_REGISTRY)
        try
        mktempdir() do tmp
            routes_dir = joinpath(tmp, "src", "routes")
            comps_dir = joinpath(tmp, "src", "components")
            pub_dir = joinpath(tmp, "public")
            mkpath(routes_dir)
            mkpath(comps_dir)
            mkpath(pub_dir)

            write(joinpath(routes_dir, "index.jl"), "() -> Div(H1(\"Home\"))")
            asset_bytes = UInt8[UInt8((i * 13) % 256) for i in 1:1024]
            write(joinpath(pub_dir, "data.bin"), asset_bytes)

            # Test production serve()
            port = _sf_find_free_port()
            app = App(; routes_dir = routes_dir, components_dir = comps_dir, tailwind = false)
            staticfiles(app, pub_dir, "assets")
            handle = serve(app; port = port, host = "127.0.0.1", async = true)
            try
                url = "http://127.0.0.1:$port/assets/data.bin"
                r1 = HTTP.get(url)
                @test r1.status == 200
                @test r1.body == asset_bytes
                @test HTTP.header(r1, "Accept-Ranges") == "bytes"
                etag = HTTP.header(r1, "ETag")
                @test !isempty(etag)

                r304 = HTTP.get(url, ["If-None-Match" => etag]; status_exception = false)
                @test r304.status == 304
                @test isempty(r304.body)

                r206 = HTTP.get(url, ["Range" => "bytes=100-199"]; status_exception = false)
                @test r206.status == 206
                @test r206.body == asset_bytes[101:200]
                @test HTTP.header(r206, "Content-Range") == "bytes 100-199/1024"
            finally
                close(handle)
            end

            # Test dev() live disk-backed static serving
            port_dev = _sf_find_free_port()
            app_dev = App(; routes_dir = routes_dir, components_dir = comps_dir, tailwind = false)
            staticfiles(app_dev, pub_dir, "assets")
            dev_handle = dev(app_dev; port = port_dev, host = "127.0.0.1", eager = false, async = true, watch_app_file = false)
            try
                url = "http://127.0.0.1:$port_dev/assets/data.bin"
                r1 = HTTP.get(url)
                @test r1.status == 200
                @test HTTP.header(r1, "Cache-Control") == "no-store"
                etag = HTTP.header(r1, "ETag")
                @test !isempty(etag)

                r304 = HTTP.get(url, ["If-None-Match" => etag]; status_exception = false)
                @test r304.status == 304

                r206 = HTTP.get(url, ["Range" => "bytes=0-63"]; status_exception = false)
                @test r206.status == 206
                @test r206.body == asset_bytes[1:64]
                @test HTTP.header(r206, "Content-Range") == "bytes 0-63/1024"
            finally
                close(dev_handle)
            end
        end
        finally
            empty!(Therapy.ISLAND_REGISTRY)
            merge!(Therapy.ISLAND_REGISTRY, saved_islands)
        end
    end
end
