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

    @testset "Duplicate mountpaths, concurrent find_static_mount, and RFC 9110 strong If-Range" begin
        # Strong ETag helper checks (RFC 9110 Section 8.8.3.2 & Section 13.1.5)
        @test Therapy._etag_strong_matches("\"abc123\"", "\"abc123\"") == true
        @test Therapy._etag_strong_matches("\"abc123\"", "\"def456\"") == false
        @test Therapy._etag_strong_matches("W/\"abc123\"", "\"abc123\"") == false
        @test Therapy._etag_strong_matches("w/\"abc123\"", "\"abc123\"") == false
        @test Therapy._etag_strong_matches("\"abc123\"", "W/\"abc123\"") == false
        @test Therapy._etag_strong_matches("W/\"abc123\"", "W/\"abc123\"") == false
        @test Therapy._etag_strong_matches("*", "\"abc123\"") == false
        @test Therapy._etag_strong_matches("*", "W/\"abc123\"") == false
        @test Therapy._etag_strong_matches("\"abc123\", \"def456\"", "\"abc123\"") == false

        mktempdir() do tmp
            pub1 = joinpath(tmp, "pub1")
            pub2 = joinpath(tmp, "pub2")
            mkpath(pub1)
            mkpath(pub2)
            write(joinpath(pub1, "dup.txt"), "FIRST-VERSION-PAYLOAD")
            write(joinpath(pub2, "dup.txt"), "SECOND-VERSION-PAYLOAD")
            write(joinpath(pub1, "only1.txt"), "ONLY1")
            write(joinpath(pub2, "only2.txt"), "ONLY2")

            app = App(; tailwind = false)
            staticfiles(app, pub1, "static")
            staticfiles(app, pub2, "static")

            # Duplicate mountpath: length(app.static_mounts) > length(app._static_mount_index),
            # yet _static_mount_synced_len tracks static_mounts length so lookups stay O(1).
            @test length(app.static_mounts) == 4
            @test length(app._static_mount_index) == 3
            @test app._static_mount_synced_len == 4

            m_first = Therapy.find_static_mount(app, "/static/dup.txt")
            @test m_first !== nothing
            @test m_first.filepath == joinpath(pub1, "dup.txt")
            @test Therapy.find_static_mount(app, "/static/only2.txt").filepath == joinpath(pub2, "only2.txt")

            # Manual append of another duplicate still syncs once and preserves first-registered precedence
            push!(
                app.static_mounts,
                Therapy.StaticMount(
                    "/static/dup.txt",
                    joinpath(pub2, "dup.txt"),
                    Pair{String, String}[],
                    nothing,
                    false,
                    nothing,
                ),
            )
            @test Therapy.find_static_mount(app, "/static/dup.txt").filepath == joinpath(pub1, "dup.txt")
            @test app._static_mount_synced_len == length(app.static_mounts)

            # Concurrent find_static_mount calls under duplicate mountpaths never race or error
            errors = Channel{Any}(32)
            tasks = [
                @async try
                    for _ in 1:100
                        m1 = Therapy.find_static_mount(app, "/static/dup.txt")
                        m1 !== nothing && m1.filepath == joinpath(pub1, "dup.txt") || error("unexpected mount")
                        Therapy.find_static_mount(app, "/static/missing.txt") === nothing || error("unexpected hit")
                    end
                catch e
                    put!(errors, e)
                end
                for _ in 1:8
            ]
            for t in tasks
                wait(t)
            end
            @test !isready(errors)

            # RFC 9110 Section 13.1.5 If-Range behavior:
            # 1) Disk mount emits weak ETag W/"..." -> If-Range with same weak ETag or * MUST fall back to 200 OK
            r_weak = Therapy.serve_mount(m_first, HTTP.Request("GET", "/static/dup.txt"))
            weak_etag = HTTP.header(r_weak, "ETag")
            @test startswith(weak_etag, "W/")

            r_ifr_weak = Therapy.serve_mount(
                m_first,
                HTTP.Request("GET", "/static/dup.txt", ["Range" => "bytes=0-4", "If-Range" => weak_etag]),
            )
            @test r_ifr_weak.status == 200
            @test String(r_ifr_weak.body) == "FIRST-VERSION-PAYLOAD"

            r_ifr_star = Therapy.serve_mount(
                m_first,
                HTTP.Request("GET", "/static/dup.txt", ["Range" => "bytes=0-4", "If-Range" => "*"]),
            )
            @test r_ifr_star.status == 200
            @test String(r_ifr_star.body) == "FIRST-VERSION-PAYLOAD"

            # 2) Transformed mount (loadfile) emits strong ETag "..." -> matching strong If-Range gets 206,
            #    while weak W/ or * still falls back to 200 OK.
            app_strong = App(; tailwind = false)
            staticfiles(app_strong, pub1, "strong"; loadfile = fp -> read(fp))
            m_strong = Therapy.find_static_mount(app_strong, "/strong/dup.txt")
            r_s200 = Therapy.serve_mount(m_strong, HTTP.Request("GET", "/strong/dup.txt"))
            strong_etag = HTTP.header(r_s200, "ETag")
            @test startswith(strong_etag, "\"")
            @test !startswith(strong_etag, "W/")

            r_s206 = Therapy.serve_mount(
                m_strong,
                HTTP.Request("GET", "/strong/dup.txt", ["Range" => "bytes=0-4", "If-Range" => strong_etag]),
            )
            @test r_s206.status == 206
            @test String(r_s206.body) == "FIRST"

            r_s_weak_rej = Therapy.serve_mount(
                m_strong,
                HTTP.Request("GET", "/strong/dup.txt", ["Range" => "bytes=0-4", "If-Range" => "W/" * strong_etag]),
            )
            @test r_s_weak_rej.status == 200
            @test String(r_s_weak_rej.body) == "FIRST-VERSION-PAYLOAD"

            r_s_star_rej = Therapy.serve_mount(
                m_strong,
                HTTP.Request("GET", "/strong/dup.txt", ["Range" => "bytes=0-4", "If-Range" => "*"]),
            )
            @test r_s_star_rej.status == 200
            @test String(r_s_star_rej.body) == "FIRST-VERSION-PAYLOAD"

            # Uncached 200 OK Content-Length always equals length(body)
            app_uncached = App(; tailwind = false)
            dynamicfiles(app_uncached, pub1, "dyn")
            m_dyn = Therapy.find_static_mount(app_uncached, "/dyn/dup.txt")
            r_dyn = Therapy.serve_mount(m_dyn, HTTP.Request("GET", "/dyn/dup.txt"))
            @test r_dyn.status == 200
            @test parse(Int, HTTP.header(r_dyn, "Content-Length")) == length(r_dyn.body)
        end
    end

    @testset "Manual push! + _mount! index sync guard" begin
        mktempdir() do dir
            p1 = joinpath(dir, "manual.txt")
            p2 = joinpath(dir, "mounted.txt")
            write(p1, "manual-ok")
            write(p2, "mounted-ok")
            app = App()
            # Manually push before calling staticfiles/_mount!
            push!(app.static_mounts, Therapy.StaticMount("/manual.txt", p1, Pair{String,String}[], nothing, false, nothing))
            staticfiles(app, dir, "pub")
            m1 = Therapy.find_static_mount(app, "/manual.txt")
            m2 = Therapy.find_static_mount(app, "/pub/mounted.txt")
            @test m1 !== nothing && m1.filepath == p1
            @test m2 !== nothing && m2.filepath == p2
        end
    end

    @testset "Manual push! before staticfiles preserves first-mount-wins on overlapping route" begin
        mktempdir() do dir
            manual_dir = joinpath(dir, "manual")
            pub_dir = joinpath(dir, "pub")
            mkpath(manual_dir)
            mkpath(pub_dir)
            p_manual = joinpath(manual_dir, "shared.txt")
            p_mounted = joinpath(pub_dir, "shared.txt")
            p_other = joinpath(pub_dir, "other.txt")
            write(p_manual, "manual-first-wins")
            write(p_mounted, "mounted-second-loses")
            write(p_other, "mounted-other-ok")

            app = App(; tailwind = false)
            # Manually push an earlier mount on /pub/shared.txt before staticfiles() mounts pub_dir at /pub
            push!(
                app.static_mounts,
                Therapy.StaticMount("/pub/shared.txt", p_manual, Pair{String, String}[], nothing, false, nothing),
            )
            staticfiles(app, pub_dir, "pub")

            m_shared = Therapy.find_static_mount(app, "/pub/shared.txt")
            @test m_shared !== nothing
            @test m_shared.filepath == p_manual
            resp_shared = Therapy.serve_mount(m_shared, HTTP.Request("GET", "/pub/shared.txt"))
            @test resp_shared.status == 200
            @test String(resp_shared.body) == "manual-first-wins"

            m_other = Therapy.find_static_mount(app, "/pub/other.txt")
            @test m_other !== nothing
            @test m_other.filepath == p_other
            @test app._static_mount_synced_len == length(app.static_mounts)
        end
    end
end
