# WebSocket.jl - Thread-safe, binary-capable WebSocket server for Therapy.jl
#
# Provides WebSocket server functionality for Therapy.jl apps.
# Handles connection lifecycle, O(room_size) channel pub/sub, JSON text frames,
# RFC 6455 binary frames (opcode 0x02), and route-based custom WebSocket handlers.
#
# Two modes:
# 1. Managed connections: handle_websocket() with WSConnection, lifecycle
#    callbacks, channel pub/sub, JSON text dispatch, and binary frame dispatch
#    on the default /ws endpoint.
# 2. Route-based (Oxygen pattern): websocket(path, handler) for custom
#    WebSocket endpoints with raw WebSocket access.

using HTTP
using JSON
using UUIDs

# WebSocket connection wrapper
mutable struct WSConnection
    id::String
    socket::Union{HTTP.WebSockets.WebSocket, Nothing}
    subscriptions::Set{String}         # Channel names this connection is subscribed to (guarded by _WS_LOCK)
    metadata::Dict{String, Any}        # Custom data (e.g., user info)
    send_lock::ReentrantLock           # Serializes RFC 6455 frame writes on this connection
    pending_sends::Threads.Atomic{Int} # Bounded counter of in-flight async broadcast tasks
end

# Backward-compatible 4-argument constructor
WSConnection(
    id::String,
    socket::Union{HTTP.WebSockets.WebSocket, Nothing},
    subscriptions::Set{String},
    metadata::Dict{String, Any},
) = WSConnection(id, socket, subscriptions, metadata, ReentrantLock(), Threads.Atomic{Int}(0))

# Configurable incoming binary frame cap (default 1 MiB) and per-peer async fan-out bound
const _WS_MAX_BINARY_FRAME_BYTES = Threads.Atomic{Int}(1_048_576)
const _WS_MAX_PENDING_SENDS = Threads.Atomic{Int}(16)

"""
    ws_max_binary_frame_bytes() -> Int

Return the maximum allowed size in bytes for incoming RFC 6455 binary frames on
the managed `/ws` endpoint (default: `1_048_576`, i.e. 1 MiB).
"""
ws_max_binary_frame_bytes()::Int = _WS_MAX_BINARY_FRAME_BYTES[]

"""
    set_ws_max_binary_frame_bytes!(n::Int) -> Int

Set the maximum allowed size in bytes for incoming RFC 6455 binary frames on
the managed `/ws` endpoint. Frames larger than `n` bytes are rejected cleanly
without invoking binary callbacks.
"""
function set_ws_max_binary_frame_bytes!(n::Int)::Int
    n > 0 || throw(ArgumentError("max_binary_frame_bytes must be positive, got $n"))
    _WS_MAX_BINARY_FRAME_BYTES[] = n
    return n
end

"""
    ws_max_pending_sends() -> Int

Return the maximum number of queued in-flight async broadcast writes permitted
per connection before slow-peer backpressure drops frames (default: `16`).
"""
ws_max_pending_sends()::Int = _WS_MAX_PENDING_SENDS[]

"""
    set_ws_max_pending_sends!(n::Int) -> Int

Set the maximum number of queued in-flight async broadcast writes permitted per
connection when broadcasting with `async = true`.
"""
function set_ws_max_pending_sends!(n::Int)::Int
    n > 0 || throw(ArgumentError("max_pending_sends must be positive, got $n"))
    _WS_MAX_PENDING_SENDS[] = n
    return n
end

# Global connection and channel subscriber registries (all guarded by _WS_LOCK)
const _WS_LOCK = ReentrantLock()
const WS_CONNECTIONS = Dict{String, WSConnection}()
const CHANNEL_SUBSCRIBERS = Dict{String, Set{WSConnection}}()

# Callbacks for connection lifecycle and message dispatch (all guarded by _WS_LOCK)
const ON_CONNECT_CALLBACKS = Function[]
const ON_DISCONNECT_CALLBACKS = Function[]
const ON_DEV_RUNTIME_ERROR_CALLBACKS = Function[]
const ON_CHANNEL_MESSAGE_CALLBACKS = Function[]
const ON_CHANNEL_BINARY_CALLBACKS = Function[]
const ON_WS_BINARY_CALLBACKS = Function[]

"""
Register a callback to run when a WebSocket connects.
"""
function on_ws_connect(fn::Function)
    lock(_WS_LOCK) do
        push!(ON_CONNECT_CALLBACKS, fn)
    end
    return nothing
end

function off_ws_connect(fn::Function)
    lock(_WS_LOCK) do
        filter!(cb -> cb !== fn, ON_CONNECT_CALLBACKS)
    end
    return nothing
end

"""
Register a callback to run when a WebSocket disconnects.
"""
function on_ws_disconnect(fn::Function)
    lock(_WS_LOCK) do
        push!(ON_DISCONNECT_CALLBACKS, fn)
    end
    return nothing
end

function off_ws_disconnect(fn::Function)
    lock(_WS_LOCK) do
        filter!(cb -> cb !== fn, ON_DISCONNECT_CALLBACKS)
    end
    return nothing
end

function on_dev_runtime_error(fn::Function)
    lock(_WS_LOCK) do
        push!(ON_DEV_RUNTIME_ERROR_CALLBACKS, fn)
    end
    return nothing
end

function off_dev_runtime_error(fn::Function)
    lock(_WS_LOCK) do
        filter!(cb -> cb !== fn, ON_DEV_RUNTIME_ERROR_CALLBACKS)
    end
    return nothing
end

# Internal helper: remove a connection from WS_CONNECTIONS and CHANNEL_SUBSCRIBERS.
# Caller MUST hold _WS_LOCK. Does NOT empty conn.subscriptions when clear_subs=false
# so on_ws_disconnect callbacks can inspect the channels the connection belonged to.
function _remove_connection_locked!(conn::WSConnection; clear_subs::Bool = true)
    if get(WS_CONNECTIONS, conn.id, nothing) === conn
        delete!(WS_CONNECTIONS, conn.id)
    end
    for ch in conn.subscriptions
        subs = get(CHANNEL_SUBSCRIBERS, ch, nothing)
        if subs !== nothing
            delete!(subs, conn)
            isempty(subs) && delete!(CHANNEL_SUBSCRIBERS, ch)
        end
    end
    if clear_subs
        empty!(conn.subscriptions)
    end
    return nothing
end

# Internal helper: clean up a dead/closed connection discovered during send/broadcast.
# Never holds _WS_LOCK while closing the socket.
function _cleanup_dead_connection!(conn::WSConnection)
    lock(_WS_LOCK) do
        _remove_connection_locked!(conn; clear_subs = true)
    end
    sock = conn.socket
    if sock !== nothing
        try
            if !HTTP.WebSockets.isclosed(sock)
                close(sock)
            end
        catch
        end
    end
    return nothing
end

# Internal helper: send a text (String) or binary (Vector{UInt8}) frame cleanly.
# Never called while holding _WS_LOCK. Acquires per-connection `conn.send_lock`
# so concurrent sends to the same peer never interleave RFC 6455 frame bytes.
# Releases `conn.send_lock` before calling `_cleanup_dead_connection!` to avoid
# any lock-ordering inversion with `_WS_LOCK`.
function _send_ws_raw(conn::WSConnection, payload)::Bool
    sock = conn.socket
    sock === nothing && return false
    dead = false
    ok = lock(conn.send_lock) do
        if HTTP.WebSockets.isclosed(sock)
            dead = true
            return false
        end
        try
            HTTP.WebSockets.send(sock, payload)
            return true
        catch e
            if !(e isa EOFError || e isa Base.IOError || e isa HTTP.WebSockets.WebSocketError)
                @warn "Failed to send WebSocket frame" exception = e connection = conn.id
            end
            dead = true
            return false
        end
    end
    if dead
        _cleanup_dead_connection!(conn)
    end
    return ok
end

# Internal helper: broadcast a serialized text or binary payload across a
# snapshotted list of connections.
# - `async = false` (default): synchronous per-peer send with error isolation
#   and dead-socket cleanup; returns the exact number of delivered frames.
# - `async = true`: non-blocking bounded fan-out that dispatches one task per
#   peer up to `max_pending` in-flight writes per connection so a single slow
#   or stalled peer cannot freeze the room or accumulate unbounded tasks.
function _broadcast_fanout(
    conns::Vector{WSConnection},
    payload;
    async::Bool = false,
    max_pending::Int = ws_max_pending_sends(),
)::Int
    isempty(conns) && return 0
    if !async
        sent = 0
        for conn in conns
            if _send_ws_raw(conn, payload)
                sent += 1
            end
        end
        return sent
    end

    cap = max(1, max_pending)
    dispatched = 0
    for conn in conns
        conn.socket === nothing && continue
        prev = Threads.atomic_add!(conn.pending_sends, 1)
        if prev >= cap
            Threads.atomic_sub!(conn.pending_sends, 1)
            continue
        end
        dispatched += 1
        @async try
            _send_ws_raw(conn, payload)
        finally
            Threads.atomic_sub!(conn.pending_sends, 1)
        end
    end
    return dispatched
end

"""
Handle an HTTP stream that should be upgraded to WebSocket.
"""
function handle_websocket(
    stream::HTTP.Stream;
    max_binary_frame_bytes::Union{Int, Nothing} = nothing,
)
    HTTP.WebSockets.upgrade(stream) do ws
        conn_id = string(uuid4())
        conn = WSConnection(conn_id, ws, Set{String}(), Dict{String, Any}())
        connect_cbs = lock(_WS_LOCK) do
            WS_CONNECTIONS[conn_id] = conn
            copy(ON_CONNECT_CALLBACKS)
        end

        try
            # Send initial connection acknowledgment first so client knows it's connected
            send_ws_message(conn, Dict("type" => "connected", "connection_id" => conn_id))

            # Run connect callbacks (e.g., replay active dev errors to newly connected browser)
            for cb in connect_cbs
                try
                    cb(conn)
                catch e
                    @warn "WebSocket on_connect callback error" exception = e
                end
            end

            # Message loop (supports both RFC 6455 text frames and binary frames)
            while !HTTP.WebSockets.isclosed(ws)
                try
                    data = HTTP.WebSockets.receive(ws)
                    if data isa AbstractVector{UInt8}
                        bytes = data isa Vector{UInt8} ? data : Vector{UInt8}(data)
                        limit = max_binary_frame_bytes === nothing ?
                            ws_max_binary_frame_bytes() :
                            max_binary_frame_bytes
                        handle_ws_binary(conn, bytes; max_bytes = limit)
                    elseif !isempty(data)
                        msg_str = String(data)
                        try
                            msg = JSON.parse(msg_str)
                            handle_ws_message(conn, msg)
                        catch e
                            @warn "WebSocket message parse error" exception = e message = msg_str
                            send_ws_error(conn, "Invalid JSON message")
                        end
                    end
                catch e
                    if e isa HTTP.WebSockets.WebSocketError || e isa EOFError
                        break # Clean close
                    end
                    rethrow(e)
                end
            end
        catch e
            if !(e isa EOFError || e isa HTTP.WebSockets.WebSocketError)
                @warn "WebSocket error" exception = e
            end
        finally
            disconnect_cbs = lock(_WS_LOCK) do
                _remove_connection_locked!(conn; clear_subs = false)
                copy(ON_DISCONNECT_CALLBACKS)
            end
            # Run disconnect callbacks outside _WS_LOCK
            for cb in disconnect_cbs
                try
                    cb(conn)
                catch e
                    @warn "WebSocket on_disconnect callback error" exception = e
                end
            end
            lock(_WS_LOCK) do
                empty!(conn.subscriptions)
            end
        end
    end
end

"""
    handle_ws_binary(conn::WSConnection, data::AbstractVector{UInt8}; max_bytes=ws_max_binary_frame_bytes()) -> Bool

Handle an incoming binary WebSocket frame (RFC 6455 opcode 0x02).

Rejects frames larger than `max_bytes` (default `ws_max_binary_frame_bytes()`,
1 MiB) by logging a warning, sending a JSON error frame to the client, and
returning `false` without invoking callbacks.

For accepted frames, dispatches:
- Once to each `on_ws_binary` callback with `(conn, data)`.
- Once per subscribed channel on `conn` to each `on_channel_binary` callback
  with `(channel, conn, data)`. Because raw RFC 6455 binary frames carry no
  built-in channel envelope, a connection subscribed to N channels triggers
  `on_channel_binary` N times per frame; prefer `on_ws_binary` with an
  in-payload topic/channel header for multi-channel connections.

Callbacks are snapshotted under `_WS_LOCK` and invoked outside the lock.
Returns `true` if the frame was accepted and dispatched, `false` if rejected.
"""
function handle_ws_binary(
    conn::WSConnection,
    data::AbstractVector{UInt8};
    max_bytes::Int = ws_max_binary_frame_bytes(),
)::Bool
    if max_bytes > 0 && length(data) > max_bytes
        @warn "Rejected oversized WebSocket binary frame" size = length(data) max_bytes = max_bytes connection = conn.id
        send_ws_error(conn, "Binary frame exceeds maximum size of $(max_bytes) bytes")
        return false
    end

    bytes = data isa Vector{UInt8} ? data : Vector{UInt8}(data)
    ws_cbs, ch_cbs, subs = lock(_WS_LOCK) do
        (
            copy(ON_WS_BINARY_CALLBACKS),
            copy(ON_CHANNEL_BINARY_CALLBACKS),
            collect(conn.subscriptions),
        )
    end

    for cb in ws_cbs
        try
            cb(conn, bytes)
        catch e
            @warn "WebSocket binary callback error" exception = e connection = conn.id
        end
    end

    if !isempty(ch_cbs) && !isempty(subs)
        for ch in subs
            for cb in ch_cbs
                try
                    cb(ch, conn, bytes)
                catch e
                    @warn "Channel binary callback error" exception = e channel = ch connection = conn.id
                end
            end
        end
    end
    return true
end

"""
Handle an incoming JSON WebSocket text message.
Dispatches by message type. Extensible via custom action handlers.
"""
function handle_ws_message(conn::WSConnection, msg::AbstractDict)
    msg_type = get(msg, "type", nothing)

    if msg_type == "action"
        # Custom client action (extensible by application code)
        handle_client_action(conn, msg)
    elseif msg_type == "ping"
        # Keepalive ping
        send_ws_message(conn, Dict("type" => "pong"))
    elseif msg_type == "dev_runtime_error"
        # Browser-reported WASM or hydration trap in dev mode
        cbs = lock(_WS_LOCK) do
            copy(ON_DEV_RUNTIME_ERROR_CALLBACKS)
        end
        for cb in cbs
            try
                cb(conn, msg)
            catch e
                @warn "Dev runtime error callback failed" exception = e
            end
        end
    elseif msg_type == "subscribe"
        # Subscribe to a channel
        channel = get(msg, "channel", nothing)
        if channel !== nothing
            ch = String(channel)
            if subscribe(conn, ch)
                send_ws_message(conn, Dict("type" => "subscribed", "channel" => ch))
            end
        else
            send_ws_error(conn, "subscribe requires 'channel' field")
        end
    elseif msg_type == "unsubscribe"
        # Unsubscribe from a channel
        channel = get(msg, "channel", nothing)
        if channel !== nothing
            ch = String(channel)
            unsubscribe(conn, ch)
            send_ws_message(conn, Dict("type" => "unsubscribed", "channel" => ch))
        else
            send_ws_error(conn, "unsubscribe requires 'channel' field")
        end
    elseif msg_type == "channel_message"
        # Message to a channel: check subscription and copy callbacks under lock
        channel = get(msg, "channel", nothing)
        if channel !== nothing
            ch = String(channel)
            is_sub, cbs = lock(_WS_LOCK) do
                (ch in conn.subscriptions, copy(ON_CHANNEL_MESSAGE_CALLBACKS))
            end
            if is_sub
                for cb in cbs
                    try
                        cb(ch, conn, msg)
                    catch e
                        @warn "Channel message callback error" exception = e channel = ch
                    end
                end
            else
                send_ws_error(conn, "Not subscribed to channel: $ch")
            end
        else
            send_ws_error(conn, "channel_message requires 'channel' field")
        end
    else
        # Dispatch as custom event for application-level handling
        send_ws_error(conn, "Unknown message type: $msg_type")
    end
end

"""
Handle a client action.
"""
function handle_client_action(conn::WSConnection, msg::AbstractDict)
    action = get(msg, "action", nothing)
    payload = get(msg, "payload", nothing)

    # Default implementation: log and ignore
    @info "Client action" connection = conn.id action = action payload = payload
end

"""
    send_ws_message(conn::WSConnection, msg::AbstractDict) -> Bool

Send a JSON-encoded text frame (RFC 6455 opcode 0x01) to a specific WebSocket
connection. Returns `true` if sent, `false` if the connection is closed or
unavailable.
"""
function send_ws_message(conn::WSConnection, msg::AbstractDict)::Bool
    conn.socket === nothing && return false
    json_msg = JSON.json(msg)
    return _send_ws_raw(conn, json_msg)
end

"""
    send_ws_binary(conn::WSConnection, data::AbstractVector{UInt8}) -> Bool

Send a raw binary frame (RFC 6455 opcode 0x02) to a specific WebSocket
connection. Returns `true` if sent, `false` if the connection is closed or
unavailable.
"""
function send_ws_binary(conn::WSConnection, data::AbstractVector{UInt8})::Bool
    conn.socket === nothing && return false
    bytes = data isa Vector{UInt8} ? data : Vector{UInt8}(data)
    return _send_ws_raw(conn, bytes)
end

"""
Send an error message to a WebSocket connection.
"""
function send_ws_error(conn::WSConnection, error_msg::AbstractString)
    send_ws_message(conn, Dict("type" => "error", "message" => String(error_msg)))
end

"""
    broadcast_all(msg::AbstractDict; async=false, max_pending=ws_max_pending_sends()) -> Int

Broadcast a JSON message to all connected WebSockets.
Serializes JSON once and releases `_WS_LOCK` before performing socket I/O.
Set `async = true` for non-blocking bounded fan-out so one slow peer cannot
stall the caller or other clients.
"""
function broadcast_all(
    msg::AbstractDict;
    async::Bool = false,
    max_pending::Int = ws_max_pending_sends(),
)::Int
    conns = lock(_WS_LOCK) do
        collect(values(WS_CONNECTIONS))
    end
    isempty(conns) && return 0
    json_msg = JSON.json(msg)
    return _broadcast_fanout(conns, json_msg; async = async, max_pending = max_pending)
end

"""
    broadcast_all_binary(data::AbstractVector{UInt8}; exclude=nothing, async=false, max_pending=ws_max_pending_sends()) -> Int

Broadcast a binary WebSocket frame (RFC 6455 opcode 0x02) to all connected
WebSockets, optionally excluding one connection. Set `async = true` for
non-blocking bounded fan-out.
"""
function broadcast_all_binary(
    data::AbstractVector{UInt8};
    exclude::Union{WSConnection, Nothing} = nothing,
    async::Bool = false,
    max_pending::Int = ws_max_pending_sends(),
)::Int
    conns = lock(_WS_LOCK) do
        if exclude === nothing
            collect(values(WS_CONNECTIONS))
        else
            WSConnection[c for c in values(WS_CONNECTIONS) if c.id != exclude.id]
        end
    end
    isempty(conns) && return 0
    bytes = data isa Vector{UInt8} ? data : Vector{UInt8}(data)
    return _broadcast_fanout(conns, bytes; async = async, max_pending = max_pending)
end

"""
Get the number of active WebSocket connections.
"""
function ws_connection_count()
    lock(_WS_LOCK) do
        length(WS_CONNECTIONS)
    end
end

"""
Get all active connection IDs.
"""
function ws_connection_ids()
    lock(_WS_LOCK) do
        collect(keys(WS_CONNECTIONS))
    end
end

# =============================================================================
# Channel/Room Subscriptions - O(room_size), thread-safe first-class feature
# =============================================================================

"""
    subscribe(conn::WSConnection, channel::AbstractString) -> Bool

Subscribe an active connection to a channel. Updates both `conn.subscriptions`
and `CHANNEL_SUBSCRIBERS[channel]` atomically under `_WS_LOCK`.

Returns `false` without mutating any index if `conn` is disconnected or not
currently registered in `WS_CONNECTIONS` (prevents stale zombie entries).
"""
function subscribe(conn::WSConnection, channel::AbstractString)::Bool
    ch = String(channel)
    return lock(_WS_LOCK) do
        if get(WS_CONNECTIONS, conn.id, nothing) !== conn
            return false
        end
        push!(conn.subscriptions, ch)
        subs = get!(CHANNEL_SUBSCRIBERS, ch) do
            Set{WSConnection}()
        end
        push!(subs, conn)
        return true
    end
end

"""
    unsubscribe(conn::WSConnection, channel::AbstractString)

Unsubscribe a connection from a channel. Removes the channel entry from
`CHANNEL_SUBSCRIBERS` once its last subscriber leaves.
"""
function unsubscribe(conn::WSConnection, channel::AbstractString)
    ch = String(channel)
    lock(_WS_LOCK) do
        delete!(conn.subscriptions, ch)
        subs = get(CHANNEL_SUBSCRIBERS, ch, nothing)
        if subs !== nothing
            delete!(subs, conn)
            isempty(subs) && delete!(CHANNEL_SUBSCRIBERS, ch)
        end
    end
    return nothing
end

"""
    get_subscriptions(conn::WSConnection) -> Set{String}

Return a thread-safe snapshot copy of the channels a connection is subscribed to.
"""
function get_subscriptions(conn::WSConnection)::Set{String}
    lock(_WS_LOCK) do
        copy(conn.subscriptions)
    end
end

# Internal helper: O(room_size) snapshot of live subscribers for a channel.
# Lazily prunes any connections removed directly from WS_CONNECTIONS.
function _channel_subscribers_snapshot(
    channel::AbstractString;
    exclude::Union{WSConnection, Nothing} = nothing,
)::Vector{WSConnection}
    ch = String(channel)
    lock(_WS_LOCK) do
        subs = get(CHANNEL_SUBSCRIBERS, ch, nothing)
        subs === nothing && return WSConnection[]
        result = WSConnection[]
        sizehint!(result, length(subs))
        stale = nothing
        for conn in subs
            if get(WS_CONNECTIONS, conn.id, nothing) !== conn
                if stale === nothing
                    stale = WSConnection[]
                end
                push!(stale, conn)
                continue
            end
            if exclude === nothing || conn.id != exclude.id
                push!(result, conn)
            end
        end
        if stale !== nothing
            for c in stale
                delete!(subs, c)
            end
            isempty(subs) && delete!(CHANNEL_SUBSCRIBERS, ch)
        end
        return result
    end
end

"""
    broadcast_channel(channel::AbstractString, msg::AbstractDict; exclude=nothing, async=false, max_pending=ws_max_pending_sends()) -> Int

Broadcast a JSON message to all connections subscribed to `channel` in
O(room_size) time. Serializes JSON once, releases `_WS_LOCK` before socket I/O,
and isolates/cleans up closed sockets. Set `async = true` for non-blocking
bounded fan-out so one slow peer cannot freeze the room.
"""
function broadcast_channel(
    channel::AbstractString,
    msg::AbstractDict;
    exclude::Union{WSConnection, Nothing} = nothing,
    async::Bool = false,
    max_pending::Int = ws_max_pending_sends(),
)::Int
    conns = _channel_subscribers_snapshot(channel; exclude = exclude)
    isempty(conns) && return 0
    json_msg = JSON.json(msg)
    return _broadcast_fanout(conns, json_msg; async = async, max_pending = max_pending)
end

"""
    broadcast_channel(channel::AbstractString, msg::AbstractDict, exclude::WSConnection; async=false, max_pending=ws_max_pending_sends()) -> Int

Broadcast to all subscribers of a channel, excluding one connection.
"""
function broadcast_channel(
    channel::AbstractString,
    msg::AbstractDict,
    exclude::WSConnection;
    async::Bool = false,
    max_pending::Int = ws_max_pending_sends(),
)::Int
    return broadcast_channel(channel, msg; exclude = exclude, async = async, max_pending = max_pending)
end

"""
    broadcast_channel_binary(channel::AbstractString, data::AbstractVector{UInt8}; exclude=nothing, async=false, max_pending=ws_max_pending_sends()) -> Int

Broadcast a raw binary frame (RFC 6455 opcode 0x02) to all connections
subscribed to `channel` in O(room_size) time, optionally excluding one
connection. Releases `_WS_LOCK` before socket I/O, serializes per-connection
frame writes via `conn.send_lock`, and cleans up closed sockets. Set
`async = true` for non-blocking bounded fan-out.
"""
function broadcast_channel_binary(
    channel::AbstractString,
    data::AbstractVector{UInt8};
    exclude::Union{WSConnection, Nothing} = nothing,
    async::Bool = false,
    max_pending::Int = ws_max_pending_sends(),
)::Int
    conns = _channel_subscribers_snapshot(channel; exclude = exclude)
    isempty(conns) && return 0
    bytes = data isa Vector{UInt8} ? data : Vector{UInt8}(data)
    return _broadcast_fanout(conns, bytes; async = async, max_pending = max_pending)
end

function broadcast_channel_binary(
    channel::AbstractString,
    data::AbstractVector{UInt8},
    exclude::WSConnection;
    async::Bool = false,
    max_pending::Int = ws_max_pending_sends(),
)::Int
    return broadcast_channel_binary(channel, data; exclude = exclude, async = async, max_pending = max_pending)
end

"""
    channel_connections(channel::AbstractString) -> Vector{WSConnection}

Get all active connections subscribed to a channel in O(room_size) time.
"""
function channel_connections(channel::AbstractString)::Vector{WSConnection}
    return _channel_subscribers_snapshot(channel)
end

"""
    channel_count(channel::AbstractString) -> Int

Get the number of active connections subscribed to a channel in O(room_size) time.
"""
function channel_count(channel::AbstractString)::Int
    ch = String(channel)
    lock(_WS_LOCK) do
        subs = get(CHANNEL_SUBSCRIBERS, ch, nothing)
        subs === nothing && return 0
        n = 0
        stale = nothing
        for conn in subs
            if get(WS_CONNECTIONS, conn.id, nothing) !== conn
                if stale === nothing
                    stale = WSConnection[]
                end
                push!(stale, conn)
            else
                n += 1
            end
        end
        if stale !== nothing
            for c in stale
                delete!(subs, c)
            end
            isempty(subs) && delete!(CHANNEL_SUBSCRIBERS, ch)
        end
        return n
    end
end

"""
    on_channel_message(fn::Function)

Register a callback for JSON channel messages. The callback receives
`(channel::String, conn::WSConnection, msg::AbstractDict)`.

Invoked when a JSON text message with `"type" => "channel_message"` and a
subscribed `"channel"` field is received on the managed WebSocket endpoint.
"""
function on_channel_message(fn::Function)
    lock(_WS_LOCK) do
        push!(ON_CHANNEL_MESSAGE_CALLBACKS, fn)
    end
    return nothing
end

"""
    off_channel_message(fn::Function)

Unregister a previously registered `on_channel_message` callback.
"""
function off_channel_message(fn::Function)
    lock(_WS_LOCK) do
        filter!(cb -> cb !== fn, ON_CHANNEL_MESSAGE_CALLBACKS)
    end
    return nothing
end

"""
    on_channel_binary(fn::Function)

Register a callback for binary WebSocket frames (RFC 6455 opcode 0x02) on
subscribed channels. The callback receives
`(channel::String, conn::WSConnection, data::Vector{UInt8})`.

Note on multi-channel connections: raw RFC 6455 binary frames carry no channel
header, so `on_channel_binary` is invoked once for every channel `conn` is
currently subscribed to. Use `on_channel_binary` when each connection joins a
single room/channel, and prefer `on_ws_binary` (which fires once per frame)
when a connection subscribes to multiple channels and encodes routing metadata
inside the binary payload.
"""
function on_channel_binary(fn::Function)
    lock(_WS_LOCK) do
        push!(ON_CHANNEL_BINARY_CALLBACKS, fn)
    end
    return nothing
end

"""
    off_channel_binary(fn::Function)

Unregister a previously registered `on_channel_binary` callback.
"""
function off_channel_binary(fn::Function)
    lock(_WS_LOCK) do
        filter!(cb -> cb !== fn, ON_CHANNEL_BINARY_CALLBACKS)
    end
    return nothing
end

"""
    on_ws_binary(fn::Function)

Register a connection-level callback for all incoming binary WebSocket frames
(RFC 6455 opcode 0x02) on the managed `/ws` endpoint. The callback receives
`(conn::WSConnection, data::Vector{UInt8})` exactly once per incoming binary
frame regardless of how many channels `conn` is subscribed to. Prefer
`on_ws_binary` over `on_channel_binary` for connections subscribed to multiple
channels.
"""
function on_ws_binary(fn::Function)
    lock(_WS_LOCK) do
        push!(ON_WS_BINARY_CALLBACKS, fn)
    end
    return nothing
end

"""
    off_ws_binary(fn::Function)

Unregister a previously registered `on_ws_binary` callback.
"""
function off_ws_binary(fn::Function)
    lock(_WS_LOCK) do
        filter!(cb -> cb !== fn, ON_WS_BINARY_CALLBACKS)
    end
    return nothing
end

# =============================================================================
# WebSocket Route Registration - ported from Oxygen.jl's @websocket pattern
# =============================================================================

struct WSRoute
    pattern::String
    segments::Vector{String}
    param_names::Vector{Symbol}
    handler::Function
    middleware::Vector{Function} # Middleware applied to upgrade request
end

# Global route registry (guarded by _WS_LOCK)
const WS_ROUTE_REGISTRY = WSRoute[]

"""
    websocket(path::String, handler::Function; middleware=[])

Register a WebSocket route. Ported from Oxygen.jl's underlying websocket
registration function (what `@websocket` expands to).

The handler receives a `HTTP.WebSockets.WebSocket` object (and optionally
a `Dict{Symbol,String}` of path params for parameterized routes).
"""
function websocket(path::String, handler::Function; middleware::Vector = Function[])
    segments = collect(String, split(path, "/"; keepempty = false))
    param_names = Symbol[]
    for seg in segments
        if startswith(seg, ":")
            push!(param_names, Symbol(seg[2:end]))
        end
    end
    route = WSRoute(path, segments, param_names, handler, Function[mw for mw in middleware])
    lock(_WS_LOCK) do
        push!(WS_ROUTE_REGISTRY, route)
    end
    return nothing
end

# do-block support (Julia convention)
websocket(handler::Function, path::String; middleware::Vector = Function[]) = websocket(
    path,
    handler;
    middleware = middleware,
)

"""
    ws_routes() -> Vector{String}

Return registered WebSocket route patterns. Useful for debugging.
"""
function ws_routes()
    lock(_WS_LOCK) do
        [r.pattern for r in WS_ROUTE_REGISTRY]
    end
end

"""
    clear_ws_routes!()

Clear all registered WebSocket routes. Used in tests.
"""
function clear_ws_routes!()
    lock(_WS_LOCK) do
        empty!(WS_ROUTE_REGISTRY)
    end
    return nothing
end

"""
    match_ws_route(path::AbstractString) -> Union{Tuple{Function, Dict{Symbol,String}, Vector{Function}}, Nothing}

Match a URL path against registered WebSocket routes.
Returns (handler, params, middleware) on match, nothing otherwise.
"""
function match_ws_route(path::AbstractString)
    path_parts = split(path, "/"; keepempty = false)
    routes = lock(_WS_LOCK) do
        copy(WS_ROUTE_REGISTRY)
    end

    for route in routes
        params = _try_match_ws(route, path_parts)
        if params !== nothing
            return (route.handler, params, route.middleware)
        end
    end
    return nothing
end

function _try_match_ws(route::WSRoute, path_parts)
    route_parts = route.segments

    if isempty(route_parts) && isempty(path_parts)
        return Dict{Symbol, String}()
    end

    length(path_parts) != length(route_parts) && return nothing

    params = Dict{Symbol, String}()
    param_idx = 1

    for (i, rp) in enumerate(route_parts)
        if startswith(rp, ":")
            if param_idx <= length(route.param_names)
                params[route.param_names[param_idx]] = String(path_parts[i])
                param_idx += 1
            end
        else
            path_parts[i] != rp && return nothing
        end
    end

    return params
end

"""
    handle_ws_upgrade(stream::HTTP.Stream) -> Bool

Try to handle a WebSocket upgrade on the given stream. Checks if the request
is a WebSocket upgrade, matches against registered WS routes, and if matched,
upgrades and invokes the handler.

Returns `true` if the upgrade was handled, `false` otherwise.

Also handles the default managed `/ws` endpoint via `handle_websocket(stream)`.
"""
function handle_ws_upgrade(stream::HTTP.Stream)
    request = stream.message
    path = HTTP.URI(request.target).path

    # Check if this is a WebSocket upgrade request
    is_upgrade = any(
        h -> lowercase(String(h.first)) == "upgrade" &&
            lowercase(String(h.second)) == "websocket",
        request.headers,
    )
    !is_upgrade && return false

    # Check registered WS routes first
    match = match_ws_route(path)
    if match !== nothing
        handler, params, route_middleware = match

        # Run middleware on the upgrade request (Oxygen pattern)
        if !isempty(route_middleware)
            # Compose middleware around a dummy handler that returns 200
            dummy = (_::HTTP.Request) -> HTTP.Response(200)
            composed = compose_middleware(dummy, route_middleware)
            response = composed(request)
            # If middleware rejects (non-2xx), write response and abort upgrade
            if response.status < 200 || response.status >= 300
                write_response(stream, response)
                return true
            end
        end

        HTTP.WebSockets.upgrade(stream) do ws
            if isempty(params)
                handler(ws)
            else
                handler(ws, params)
            end
        end
        return true
    end

    # Fall back to managed WebSocket on /ws (backward compatibility)
    if path == "/ws"
        handle_websocket(stream)
        return true
    end

    return false
end
