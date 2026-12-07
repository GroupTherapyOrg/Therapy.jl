# Thread-safety, O(room_size) CHANNEL_SUBSCRIBERS, disconnect cleanup, and RFC 6455 binary WebSocket tests

using Test
using HTTP
using HTTP.WebSockets
using JSON
using Sockets
using UUIDs
using Therapy

function _ws_find_free_port()
    srv = Sockets.listen(Sockets.IPv4("127.0.0.1"), 0)
    _, port = Sockets.getsockname(srv)
    close(srv)
    return Int(port)
end

function _ws_reset_state!()
    lock(Therapy._WS_LOCK) do
        empty!(WS_CONNECTIONS)
        empty!(CHANNEL_SUBSCRIBERS)
        empty!(Therapy.ON_CONNECT_CALLBACKS)
        empty!(Therapy.ON_DISCONNECT_CALLBACKS)
        empty!(Therapy.ON_CHANNEL_MESSAGE_CALLBACKS)
        empty!(Therapy.ON_CHANNEL_BINARY_CALLBACKS)
        empty!(Therapy.ON_WS_BINARY_CALLBACKS)
    end
end

@testset "WebSocket: Thread Safety, CHANNEL_SUBSCRIBERS Index, and Binary Framing" begin
    @testset "CHANNEL_SUBSCRIBERS index maintenance and cleanup" begin
        _ws_reset_state!()
        try
            c1 = WSConnection("c1", nothing, Set{String}(), Dict{String, Any}())
            c2 = WSConnection("c2", nothing, Set{String}(), Dict{String, Any}())
            c3 = WSConnection("c3", nothing, Set{String}(), Dict{String, Any}())
            lock(Therapy._WS_LOCK) do
                WS_CONNECTIONS["c1"] = c1
                WS_CONNECTIONS["c2"] = c2
                WS_CONNECTIONS["c3"] = c3
            end

            subscribe(c1, "room:alpha")
            subscribe(c2, "room:alpha")
            subscribe(c3, "room:beta")

            @test haskey(CHANNEL_SUBSCRIBERS, "room:alpha")
            @test haskey(CHANNEL_SUBSCRIBERS, "room:beta")
            @test length(CHANNEL_SUBSCRIBERS["room:alpha"]) == 2
            @test channel_count("room:alpha") == 2
            @test channel_count("room:beta") == 1

            # get_subscriptions returns a safe snapshot copy
            snap = get_subscriptions(c1)
            push!(snap, "mutated_locally")
            @test !("mutated_locally" in get_subscriptions(c1))

            # Unsubscribing last member deletes empty room entry
            unsubscribe(c3, "room:beta")
            @test !haskey(CHANNEL_SUBSCRIBERS, "room:beta")
            @test channel_count("room:beta") == 0

            unsubscribe(c1, "room:alpha")
            @test length(CHANNEL_SUBSCRIBERS["room:alpha"]) == 1
            unsubscribe(c2, "room:alpha")
            @test !haskey(CHANNEL_SUBSCRIBERS, "room:alpha")
        finally
            _ws_reset_state!()
        end
    end

    @testset "Concurrent subscribe, unsubscribe, and broadcast thread safety" begin
        _ws_reset_state!()
        try
            n_conns = 32
            conns = WSConnection[]
            lock(Therapy._WS_LOCK) do
                for i in 1:n_conns
                    c = WSConnection("conc-$i", nothing, Set{String}(), Dict{String, Any}())
                    WS_CONNECTIONS[c.id] = c
                    push!(conns, c)
                end
            end

            channels = ["room:$k" for k in 1:6]
            errors = Channel{Any}(100)

            tasks = Task[]
            for t in 1:8
                push!(
                    tasks,
                    (@async begin
                        try
                            for iter in 1:80
                                c = conns[mod1(t * 7 + iter, n_conns)]
                                ch = channels[mod1(t + iter, length(channels))]
                                subscribe(c, ch)
                                _ = get_subscriptions(c)
                                _ = channel_count(ch)
                                _ = channel_connections(ch)
                                broadcast_channel(ch, Dict("type" => "tick", "i" => iter))
                                broadcast_channel_binary(ch, UInt8[0x01, 0x02, UInt8(iter & 0xff)])
                                if iseven(iter)
                                    unsubscribe(c, ch)
                                end
                            end
                        catch e
                            put!(errors, e)
                        end
                    end),
                )
            end
            for task in tasks
                wait(task)
            end
            @test !isready(errors)

            # Unsubscribe all and verify index is completely clean
            for c in conns
                for ch in collect(get_subscriptions(c))
                    unsubscribe(c, ch)
                end
            end
            @test isempty(CHANNEL_SUBSCRIBERS)
        finally
            _ws_reset_state!()
        end
    end

    @testset "Real WebSocket: CHANNEL_SUBSCRIBERS cleanup on disconnect" begin
        _ws_reset_state!()
        port = _ws_find_free_port()
        disconnect_seen_subs = Set{String}()
        disconnect_room_count = Ref(-1)

        on_ws_disconnect() do conn
            union!(disconnect_seen_subs, get_subscriptions(conn))
            disconnect_room_count[] = channel_count("ephemeral-room")
        end

        stream_handler(stream::HTTP.Stream) = begin
            handle_ws_upgrade(stream) && return
            HTTP.setstatus(stream, 404)
            HTTP.startwrite(stream)
        end
        server = HTTP.listen!(stream_handler, "127.0.0.1", port)
        try
            WebSockets.open("ws://127.0.0.1:$port/ws") do ws
                WebSockets.receive(ws) # connected ack
                WebSockets.send(ws, JSON.json(Dict("type" => "subscribe", "channel" => "ephemeral-room")))
                ack = JSON.parse(String(WebSockets.receive(ws)))
                @test ack["type"] == "subscribed"
                @test channel_count("ephemeral-room") == 1
                @test haskey(CHANNEL_SUBSCRIBERS, "ephemeral-room")
            end

            # Wait briefly for server-side disconnect cleanup
            for _ in 1:40
                !haskey(CHANNEL_SUBSCRIBERS, "ephemeral-room") && ws_connection_count() == 0 && break
                sleep(0.05)
            end

            @test ws_connection_count() == 0
            @test channel_count("ephemeral-room") == 0
            @test !haskey(CHANNEL_SUBSCRIBERS, "ephemeral-room")
            # Disconnect callback saw clean room count AND knew which channel conn was in
            @test disconnect_room_count[] == 0
            @test "ephemeral-room" in disconnect_seen_subs
        finally
            _ws_reset_state!()
            close(server)
        end
    end

    @testset "Real WebSocket: RFC 6455 binary frames (send_ws_binary, broadcast_channel_binary, on_channel_binary, on_ws_binary)" begin
        _ws_reset_state!()
        port = _ws_find_free_port()

        ws_bin_log = Tuple{String, Vector{UInt8}}[]
        ch_bin_log = Tuple{String, String, Vector{UInt8}}[]
        log_lock = ReentrantLock()

        on_ws_binary() do conn, data
            lock(log_lock) do
                push!(ws_bin_log, (conn.id, copy(data)))
            end
        end
        on_channel_binary() do channel, conn, data
            lock(log_lock) do
                push!(ch_bin_log, (channel, conn.id, copy(data)))
            end
        end

        stream_handler(stream::HTTP.Stream) = begin
            handle_ws_upgrade(stream) && return
            HTTP.setstatus(stream, 404)
            HTTP.startwrite(stream)
        end
        server = HTTP.listen!(stream_handler, "127.0.0.1", port)
        try
            # Arbitrary non-UTF-8 binary payload with null bytes and 0xff bytes
            payload_c2s = UInt8[0x00, 0xde, 0xad, 0xbe, 0xef, 0xff, 0xfe, 0x42]
            payload_direct = UInt8[0xca, 0xfe, 0xba, 0xbe, 0x00, 0x01]
            payload_bcast = UInt8[0x10, 0x20, 0x30, 0x00, 0xff, 0x80, 0x7f]

            c1_recv = Any[]
            c2_recv = Any[]
            c1_id = Ref("")
            c2_id = Ref("")
            c1_ready = Base.Event()
            c2_ready = Base.Event()
            done_ev = Base.Event()

            t1 = @async WebSockets.open("ws://127.0.0.1:$port/ws") do ws
                ack = JSON.parse(String(WebSockets.receive(ws)))
                c1_id[] = ack["connection_id"]
                WebSockets.send(ws, JSON.json(Dict("type" => "subscribe", "channel" => "bin-room")))
                sub_ack = JSON.parse(String(WebSockets.receive(ws)))
                @test sub_ack["type"] == "subscribed"

                # Send client -> server RFC 6455 binary frame
                WebSockets.send(ws, payload_c2s)

                # Also verify JSON text frames still work on the same connection
                WebSockets.send(ws, JSON.json(Dict("type" => "ping")))
                pong = JSON.parse(String(WebSockets.receive(ws)))
                @test pong["type"] == "pong"

                notify(c1_ready)

                # Receive direct send_ws_binary + broadcast_channel_binary frames
                push!(c1_recv, WebSockets.receive(ws))
                push!(c1_recv, WebSockets.receive(ws))
                wait(done_ev)
            end

            t2 = @async WebSockets.open("ws://127.0.0.1:$port/ws") do ws
                ack = JSON.parse(String(WebSockets.receive(ws)))
                c2_id[] = ack["connection_id"]
                WebSockets.send(ws, JSON.json(Dict("type" => "subscribe", "channel" => "bin-room")))
                sub_ack = JSON.parse(String(WebSockets.receive(ws)))
                @test sub_ack["type"] == "subscribed"
                notify(c2_ready)

                # Receive broadcast_channel_binary frame (c2 is NOT excluded from broadcast 1)
                push!(c2_recv, WebSockets.receive(ws))
                wait(done_ev)
            end

            wait(c1_ready)
            wait(c2_ready)

            # Wait for client->server binary callback dispatch
            for _ in 1:40
                n = lock(log_lock) do
                    length(ch_bin_log)
                end
                n >= 1 && break
                sleep(0.05)
            end

            lock(log_lock) do
                @test length(ws_bin_log) == 1
                @test ws_bin_log[1][1] == c1_id[]
                @test ws_bin_log[1][2] == payload_c2s

                @test length(ch_bin_log) == 1
                @test ch_bin_log[1][1] == "bin-room"
                @test ch_bin_log[1][2] == c1_id[]
                @test ch_bin_log[1][3] == payload_c2s
            end

            # Server -> client direct binary frame (send_ws_binary)
            conn1 = lock(Therapy._WS_LOCK) do
                WS_CONNECTIONS[c1_id[]]
            end
            @test send_ws_binary(conn1, payload_direct) == true

            # Server -> room binary broadcast (broadcast_channel_binary)
            sent_n = broadcast_channel_binary("bin-room", payload_bcast)
            @test sent_n == 2

            # Test exclude kwarg sends only to the other subscriber
            conn2 = lock(Therapy._WS_LOCK) do
                WS_CONNECTIONS[c2_id[]]
            end
            for _ in 1:40
                (length(c1_recv) >= 2 && length(c2_recv) >= 1) && break
                sleep(0.05)
            end

            @test length(c1_recv) == 2
            @test c1_recv[1] isa Vector{UInt8}
            @test c1_recv[1] == payload_direct
            @test c1_recv[2] isa Vector{UInt8}
            @test c1_recv[2] == payload_bcast

            @test length(c2_recv) == 1
            @test c2_recv[1] isa Vector{UInt8}
            @test c2_recv[1] == payload_bcast

            # Verify broadcast_channel_binary with exclude skips excluded conn
            sent_excl = broadcast_channel_binary("bin-room", UInt8[0x99]; exclude = conn1)
            @test sent_excl == 1

            notify(done_ev)
            wait(t1)
            wait(t2)
        finally
            _ws_reset_state!()
            close(server)
        end
    end

    @testset "subscribe rejects unregistered and disconnected connections" begin
        _ws_reset_state!()
        try
            ghost = WSConnection("ghost-1", nothing, Set{String}(), Dict{String, Any}())
            @test subscribe(ghost, "room:ghost") == false
            @test isempty(get_subscriptions(ghost))
            @test !haskey(CHANNEL_SUBSCRIBERS, "room:ghost")

            # Register, subscribe, remove from WS_CONNECTIONS (disconnect), then attempt subscribe again
            c = WSConnection("ephemeral-1", nothing, Set{String}(), Dict{String, Any}())
            lock(Therapy._WS_LOCK) do
                WS_CONNECTIONS[c.id] = c
            end
            @test subscribe(c, "room:live") == true
            @test channel_count("room:live") == 1

            lock(Therapy._WS_LOCK) do
                Therapy._remove_connection_locked!(c; clear_subs = true)
            end
            @test subscribe(c, "room:after-dc") == false
            @test !haskey(CHANNEL_SUBSCRIBERS, "room:after-dc")
            @test isempty(get_subscriptions(c))
        finally
            _ws_reset_state!()
        end
    end

    @testset "max_binary_frame_bytes cap rejects oversized binary frames cleanly" begin
        _ws_reset_state!()
        prev_cap = ws_max_binary_frame_bytes()
        @test prev_cap == 1_048_576
        @test_throws ArgumentError set_ws_max_binary_frame_bytes!(0)
        @test_throws ArgumentError set_ws_max_binary_frame_bytes!(-10)

        port = _ws_find_free_port()
        ws_bin_hits = Vector{Vector{UInt8}}()
        ch_bin_hits = Vector{Vector{UInt8}}()
        hit_lock = ReentrantLock()

        on_ws_binary() do _conn, data
            lock(hit_lock) do
                push!(ws_bin_hits, copy(data))
            end
        end
        on_channel_binary() do _ch, _conn, data
            lock(hit_lock) do
                push!(ch_bin_hits, copy(data))
            end
        end

        stream_handler(stream::HTTP.Stream) = begin
            handle_ws_upgrade(stream) && return
            HTTP.setstatus(stream, 404)
            HTTP.startwrite(stream)
        end
        server = HTTP.listen!(stream_handler, "127.0.0.1", port)
        try
            set_ws_max_binary_frame_bytes!(64)
            @test ws_max_binary_frame_bytes() == 64

            WebSockets.open("ws://127.0.0.1:$port/ws") do ws
                WebSockets.receive(ws) # connected ack
                WebSockets.send(ws, JSON.json(Dict("type" => "subscribe", "channel" => "cap-room")))
                sub_ack = JSON.parse(String(WebSockets.receive(ws)))
                @test sub_ack["type"] == "subscribed"

                # 1. Exact cap (64 bytes) is accepted
                ok_payload = fill(UInt8(0xab), 64)
                WebSockets.send(ws, ok_payload)

                # 2. Oversized (65 bytes) is rejected with JSON error frame and does NOT fire callbacks
                big_payload = fill(UInt8(0xcd), 65)
                WebSockets.send(ws, big_payload)

                err_msg = JSON.parse(String(WebSockets.receive(ws)))
                @test err_msg["type"] == "error"
                @test occursin("maximum size", err_msg["message"])
            end

            lock(hit_lock) do
                @test length(ws_bin_hits) == 1
                @test length(ws_bin_hits[1]) == 64
                @test length(ch_bin_hits) == 1
                @test length(ch_bin_hits[1]) == 64
            end
        finally
            set_ws_max_binary_frame_bytes!(prev_cap)
            _ws_reset_state!()
            close(server)
        end
    end

    @testset "WSConnection.send_lock serializes concurrent sends and async bounded fan-out" begin
        _ws_reset_state!()
        port = _ws_find_free_port()
        stream_handler(stream::HTTP.Stream) = begin
            handle_ws_upgrade(stream) && return
            HTTP.setstatus(stream, 404)
            HTTP.startwrite(stream)
        end
        server = HTTP.listen!(stream_handler, "127.0.0.1", port)
        try
            n_senders = 6
            n_per_sender = 10
            expected_total = n_senders * n_per_sender
            received = Vector{Vector{UInt8}}()
            conn_id = Ref("")
            ready = Base.Event()
            done_ev = Base.Event()

            client_task = @async WebSockets.open("ws://127.0.0.1:$port/ws") do ws
                ack = JSON.parse(String(WebSockets.receive(ws)))
                conn_id[] = ack["connection_id"]
                WebSockets.send(ws, JSON.json(Dict("type" => "subscribe", "channel" => "conc-room")))
                sub_ack = JSON.parse(String(WebSockets.receive(ws)))
                @test sub_ack["type"] == "subscribed"
                notify(ready)

                # Receive all expected_total + 1 (from async broadcast) binary frames
                for _ in 1:(expected_total + 1)
                    frame = WebSockets.receive(ws)
                    push!(received, Vector{UInt8}(frame))
                end
                wait(done_ev)
            end

            wait(ready)
            conn = lock(Therapy._WS_LOCK) do
                WS_CONNECTIONS[conn_id[]]
            end
            @test conn.send_lock isa ReentrantLock

            # Launch concurrent tasks hammering the same WSConnection simultaneously
            send_tasks = Task[]
            for s in 1:n_senders
                push!(
                    send_tasks,
                    (@async begin
                        for k in 1:n_per_sender
                            # Each frame has a uniform tag byte and distinct length
                            tag = UInt8(s * 16 + k)
                            payload = fill(tag, 32 + s * 4)
                            @test send_ws_binary(conn, payload) == true
                        end
                    end),
                )
            end
            for st in send_tasks
                wait(st)
            end

            # Verify async bounded broadcast fan-out delivers cleanly too
            async_marker = fill(UInt8(0xee), 24)
            @test broadcast_channel_binary("conc-room", async_marker; async = true) == 1

            for _ in 1:60
                length(received) >= (expected_total + 1) && break
                sleep(0.05)
            end

            @test length(received) == expected_total + 1
            # Every single frame must be non-corrupted (all bytes identical to its own tag byte)
            for frame in received
                @test !isempty(frame)
                @test all(b -> b == frame[1], frame)
            end
            @test any(f -> length(f) == 24 && f[1] == 0xee, received)

            # Bounded backpressure: when pending_sends reaches max_pending, async fan-out drops instead of growing unbounded
            conn.pending_sends[] = 4
            try
                @test broadcast_channel_binary("conc-room", UInt8[0x01]; async = true, max_pending = 4) == 0
            finally
                conn.pending_sends[] = 0
            end

            notify(done_ev)
            wait(client_task)
        finally
            _ws_reset_state!()
            close(server)
        end
    end

    @testset "WebSocketClient.jl sendBinary returns boolean" begin
        script = websocket_client_script(; enable_hmr = false).content
        @test occursin("function sendBinary(bytes)", script)
        @test occursin("ws.send(bytes);
            return true;", script)
        @test occursin("return false;", script)
    end
end
