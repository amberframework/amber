# WebSockets

Amber provides a channel-based WebSocket system for real-time communication. Client sockets authenticate and subscribe to channels, where incoming and outgoing messages are routed. The system includes presence tracking, multiple message decoders, connection recovery, and error isolation between channels.

## Quick Start

Define a channel, a client socket, and wire them up in your routes:

```crystal
# src/channels/chat_channel.cr
class ChatChannel < Amber::WebSockets::Channel
  def handle_joined(client_socket, message) : Nil
    # Called when a client joins this channel
  end

  def handle_message(client_socket, msg) : Nil
    # Broadcast the message to all subscribers
    rebroadcast!(msg)
  end

  def handle_leave(client_socket)
    # Called when a client leaves this channel
  end
end

# src/sockets/user_socket.cr
struct UserSocket < Amber::WebSockets::ClientSocket
  channel "chat:*", ChatChannel

  def on_connect : Bool
    # Return true to allow the connection, false to reject
    true
  end
end
```

In your route configuration:

```crystal
Amber::Server.configure do
  routes :web do
    websocket "/ws", UserSocket
  end
end
```

A handshake runs no pipes, so a pipe plugged into `:web` does not protect
the socket. Route constraints do apply, and so does the `Origin` check,
which stops pages of other sites (see [Handshake Origin](#handshake-origin)).
Authenticate in `on_connect`, as [Client Sockets](#client-sockets) shows; the
one above accepts everyone.

## Channels

Channels handle the communication logic for a specific topic. Each channel class inherits from `Amber::WebSockets::Channel` and must implement `handle_message`.
Both `handle_message` and `handle_joined` return `Nil` and take exactly two
parameters, the socket and the message. The parameters may stay untyped, or be
typed with a leading `::`, as `::Amber::WebSockets::ClientSocket` and
`::Amber::WebSockets::Message`. Any other type, a third parameter, a splat, a
block or a second hook of the same name with other types fails to compile, also
in a parent or an included module: give a helper another name. A hook written as
a class method, `def self.handle_joined` or one from a module that the channel
extends, fails to compile too, since Amber never calls it
(`spec/amber/websockets/channel_hook_types_spec.cr:432`,
`spec/amber/websockets/channel_hook_types_spec.cr:458`). A later hook with
the same types replaces the earlier one, as everywhere in Crystal; call
`previous_def` in it to keep the earlier join check. Narrow a socket inside the
hook with `client_socket.is_a?(UserSocket)`.

### Lifecycle Callbacks

```crystal
class RoomChannel < Amber::WebSockets::Channel
  # Required: handle incoming messages
  def handle_message(client_socket, msg) : Nil
    rebroadcast!(msg)
  end

  # Optional: called when a client joins this channel
  def handle_joined(client_socket, message) : Nil
    # Authorization, welcome messages, etc.
  end

  # Optional: called when a client leaves this channel
  def handle_leave(client_socket)
    # Cleanup, notify others, etc.
  end

  # Optional: called after handle_joined completes
  def after_join(client_socket)
    # Post-join logic like sending welcome messages
  end

  # Optional: called after handle_leave completes
  def after_leave(client_socket)
    # Post-leave cleanup
  end

  # Optional: called when an error occurs in this channel
  def on_error(ex : Exception, client_socket)
    Log.error(exception: ex) { "Channel error: #{ex.message}" }
  end
end
```

### Messages

`handle_joined` and `handle_message` receive an `Amber::WebSockets::Message`:
its `event` and `topic` are strings, and its `payload` is the application's
own data, which Amber passes on without reading. Read the payload as your
channel's type with `payload_as`; a payload that does not fit raises
`JSON::SerializableError`, which reaches the channel's `on_error`. Fields
other than `event`, `topic` and `payload` (a `"ref"` a client library adds)
are kept in `message.json_unmapped` and sent on unchanged.

```crystal
struct ChatPayload
  include JSON::Serializable
  getter text : String
end

class ChatChannel < Amber::WebSockets::Channel
  def handle_message(client_socket, message) : Nil
    chat = message.payload_as(ChatPayload)
    rebroadcast!(message) unless chat.text.blank?
  end
end
```

### Broadcasting

Send messages to all subscribers of a channel topic:

```crystal
struct ChatNotice
  include JSON::Serializable
  getter text : String

  def initialize(@text : String)
  end
end

class ChatChannel < Amber::WebSockets::Channel
  def handle_message(client_socket, message) : Nil
    # Send the message, as it is, to every subscriber of its topic
    rebroadcast!(message)

    # Send a typed payload as a "message" event to the topic the sender joined
    rebroadcast!(ChatNotice.new("delivered"))

    # broadcast! is an alias for rebroadcast!
    broadcast!(message)
  end
end
```

`rebroadcast!(message)` takes a `Message` and sends it as it is to its topic,
which for the received message is the topic the sender joined. Any other
value is a payload: `rebroadcast!(payload)` sends it as the `payload` of a
`"message"` event to the topic the sender joined, and
`rebroadcast!(message.payload, "chat:archive")` sends the received payload to
`chat:archive`.

### Broadcasting from Outside a Channel

Use the class-level `broadcast_to` method to send messages from controllers, background jobs, or other non-channel contexts:

```crystal
# From a controller action
class NotificationsController < ApplicationController
  def create
    ChatChannel.broadcast_to(
      "chat:lobby",
      "msg:new",
      {"message" => "Server announcement: maintenance in 5 minutes"}
    )
    respond_with { json({status: "sent"}) }
  end
end

# From a background job
class BroadcastJob < Amber::Jobs::Job
  include JSON::Serializable
  property topic : String
  property message : String

  def initialize(@topic : String, @message : String)
  end

  def perform
    ChatChannel.broadcast_to(@topic, "msg:new", {"message" => @message})
  end
end
```

## Client Sockets

A `ClientSocket` struct maps a user to a WebSocket connection. Authentication and authorization happen here, and the socket subscribes to one or more channels.

A handshake runs no pipes, so `on_connect` is where a connection is authenticated. It reads the session and cookies itself; a value that a pipe sets on the context, such as a current user, is not there. Look the user up in `on_connect` if accounts can be blocked or deleted. Sign out with `session.destroy`, which also closes the visitor's open sockets (see [When a Session Ends](#when-a-session-ends)). Authorize each room in the channel's `handle_joined`.

```crystal
struct UserSocket < Amber::WebSockets::ClientSocket
  channel "chat:*", ChatChannel
  channel "notifications:*", NotificationChannel

  def on_connect : Bool
    # Access session, cookies, params for authentication
    if session["user_id"]?
      true  # Allow connection
    else
      false # Reject connection (socket will be closed)
    end
  end

  def on_disconnect
    # Called once when the socket disconnects: the peer closed it, or the
    # heartbeat found it dead. Its channels are already left by then.
  end

  def on_reconnect
    # Called when a previously disconnected socket reconnects
    # within the reconnection window
  end

  def on_error(ex : Exception)
    # Called on socket-level errors (outside of channels)
    Log.error(exception: ex) { "Socket error: #{ex.message}" }
  end
end
```

### Channel Registration

The `channel` macro registers a channel class for a topic pattern. The `*` wildcard matches any suffix:

```crystal
struct UserSocket < Amber::WebSockets::ClientSocket
  channel "chat:*", ChatChannel           # Matches "chat:lobby", "chat:room1", etc.
  channel "notifications:*", NotifChannel # Matches "notifications:user1", etc.
end
```

### Available Context

Inside `on_connect`, you have access to:

- `session` -- The session store
- `cookies` -- The cookie store
- `params` -- Request parameters
- `context` -- The full HTTP::Server::Context

When `on_connect` returns `false` (or raises), the connection is closed with close code 1008 and nothing else happens to it: it is never registered, none of its messages are read, it recovers no earlier connection and `on_disconnect` is not called for it.

A channel authorizes a join in `handle_joined` by raising `Amber::WebSockets::JoinRefused` (any other error raised there refuses the join too; the value the method returns decides nothing). The socket is then not subscribed to the topic, the client is sent `{"event":"join_refused","topic":"..."}` with no reason in it, and the error goes to the channel's `on_error` and the socket's `handle_error` (with the context `"channel_join"`).

### Join limits

Each socket joins at most `websockets.max_channels_per_socket` channel topics (100 by default), and each topic holds at most `websockets.max_subscribers_per_channel` sockets in a server process (10,000 by default). A join past either limit is refused before the channel hears of it: the channel's `handle_joined` does not run, the socket keeps the channels it has and stays open, and the client is sent a reply that names the limit:

```json
{"event":"join_refused","topic":"chat:42","reason":"too_many_channels"}
{"event":"join_refused","topic":"chat:lobby","reason":"channel_full"}
```

A client that gets `too_many_channels` leaves a channel before it joins another; `channel_full` frees up when another socket leaves the topic or disconnects.

### Close codes

A client's close frame carries no code, or one of the codes RFC 6455 section 7.4 lets a peer send: 1000 to 1003, 1007 to 1014, and 3000 to 4999. Any other code, or a close body of one byte, is a protocol error: the server ends the connection with close code 1002, and the socket's disconnect cleanup (`on_disconnect`, leaving every channel) runs at once, as it does for any close.

## Message Protocol

Amber WebSockets use a JSON message protocol by default. Messages have this structure:

```json
{
  "event": "join|message|leave",
  "topic": "channel:identifier",
  "payload": { ... }
}
```

### Events

| Event | Description |
|-------|-------------|
| `join` | Client subscribes to a channel topic |
| `message` | Client sends a message to a channel |
| `leave` | Client unsubscribes from a channel topic |

## Decoders

Decoders handle the serialization and deserialization of WebSocket messages. The default decoder is JSON.

### Built-in Decoders

- **JsonDecoder** (default) -- Encodes/decodes messages as JSON
- **TextDecoder** -- Decodes JSON text as JsonDecoder does; wraps any other text as the payload of a `"message"` event
- **BinaryDecoder** -- Handles binary WebSocket frames

### Overriding the Decoder

```crystal
struct BinarySocket < Amber::WebSockets::ClientSocket
  channel "data:*", DataChannel

  def self.decoder : Amber::WebSockets::Decoders::Decoder
    Amber::WebSockets::Decoders::BinaryDecoder.new
  end
end
```

### Custom Decoder

A decoder turns one raw socket message into an `Amber::WebSockets::Message`
and raises `Amber::WebSockets::Decoders::DecoderError` when the message
cannot be decoded or has no string `event` or `topic`; the socket's
`handle_error` then hears of it with the context `"message_decoding"`.

```crystal
class MsgPackDecoder < Amber::WebSockets::Decoders::Decoder
  def decode(raw : String) : Amber::WebSockets::Message
    # Decode MessagePack into a Message
  end

  def encode(message : Amber::WebSockets::Message) : String
    # Encode a Message to MessagePack string
  end

  def content_type : String
    "application/x-msgpack"
  end
end
```

## Reading Text Messages as Bytes

Each socket's connection is an `Amber::WebSockets::Connection`, Crystal's
`HTTP::WebSocket` with a text path that allocates nothing per message. By
default a `ClientSocket` gets each text message as a `String` and decodes it
as above. A socket that can read the message in place overrides
`on_text_bytes` instead; the bytes are a view of the connection's message
buffer, which is reused for the next message, so copy anything that must
outlive the call:

```crystal
struct GameSocket < Amber::WebSockets::ClientSocket
  def on_text_bytes(payload : Bytes) : Nil
    Relay.pass_on(payload, socket) # payload is reused once this returns
  end
end
```

To send one encoded message to many sockets, write it once and send the
same bytes to each with `Connection#send_text(bytes)`. The game kit's relay,
which reads and writes this way, allocated 10.6 bytes per relayed message,
against 4,914 before, on a $4 droplet at 600 players (Round 28, AC11); in
process (the relay's own code, without TLS or the network) it allocated
0.7 bytes against 5,238.

## Presence Tracking

Amber automatically tracks which sockets are present in each channel, across all of its topics. When a socket joins or leaves a topic, a `presence_diff` event is sent to the subscribers of that topic.

### Accessing Presence Data

```crystal
class ChatChannel < Amber::WebSockets::Channel
  def handle_joined(client_socket, message) : Nil
    # Get the list of present sockets
    list = presence_list
    # => Hash(String, Hash(String, String))
    # e.g., {"socket-uuid" => {"socket_id" => "...", "joined_at" => "..."}}

    # Get the count of present sockets
    count = presence_count
    # => Int32
  end
end

# Class-level access, by the channel's path: every socket in any "chat:*" topic
ChatChannel.presence_list("chat")
```

### Presence Diff Events

When a socket joins or leaves a topic, a `presence_diff` event is sent to the subscribers of that topic (`chat:lobby`):

```json
{
  "event": "presence_diff",
  "topic": "chat:lobby",
  "payload": {
    "joins": {
      "socket-uuid": {
        "socket_id": "...",
        "joined_at": "2024-01-15T10:30:00Z"
      }
    },
    "leaves": {}
  }
}
```

## Connection Recovery

When a client disconnects and reconnects within the reconnection window (default: 60 seconds), Amber can recover the connection:

1. The client reconnects with its `connection_id` as a query parameter
2. `on_connect` decides whether the new connection is accepted, as for any connection
3. The server checks that the earlier connection had the same owner (see `recovery_identity` below)
4. Buffered messages are sent to the client
5. The `on_reconnect` callback is invoked

A connection that `on_connect` refuses recovers nothing, and the earlier connection stays recoverable for its owner. A connection that is accepted but is not the owner continues as the new connection it is, under a `connection_id` of its own. `on_connect` always runs under the new connection's own id; the id the client named is taken only once recovery succeeds.

The owner of a connection is, by default, the session its handshake carried: `recovery_identity` returns the session id from the request's cookie. So with no code at all:

- another visitor, with another session or none, cannot recover the connection;
- recovery ends when the session is destroyed (`session.destroy` at sign-out) or given a new id (`regenerate_session!` at sign-in); see "When a Session Ends" below;
- a connection whose handshake brought no session is not recoverable, and nothing is kept for it after it disconnects.

A cookie session gets its id the first time it is written, so it is in the visitor's cookie from the first response that stores anything in the session.

### When a Session Ends

A connection opened with a session belongs to that session. When the session is destroyed (`session.destroy`) or given a new id (`regenerate_session!`), Amber closes its connections with close code 1008, whatever `recovery_identity` returns. The client connects again with its current cookie, as a new connection.

In the server process that handled the sign-out, this happens at once:

- every open connection of the session is closed, in fibers of their own, so the sign-out response never waits on a socket;
- its disconnected connections are forgotten, and for one reconnection window nothing is recorded or recovered for the old id;
- a handshake that was still running `on_connect` when the session ended is closed when it completes.

In the other server processes (`process_count` above 1, or several servers), it depends on where sessions are kept:

| Sessions | Pub/sub adapter | A connection in another process closes |
|----------|-----------------|----------------------------------------|
| Server-side store (`store: adapter`) shared by the processes | any | at its next incoming message or its next heartbeat, so within `heartbeat_interval_seconds` (30 by default) |
| Any | one shared by the processes (Redis, say) | when the announcement arrives, which is at once in practice |
| Cookie (`signed_cookie`, `encrypted_cookie`) | none shared | when it disconnects on its own; until then it stays open |

Every connection asks the session store whether its session still exists at the handshake, before each incoming message and at each heartbeat. A server-side store answers for all processes; a session with no data left in the store counts as ended. A cookie session lives in the visitor's cookie, so a process cannot know that another process ended it. An application that runs several processes and needs sign-out to close every connection at once uses a server-side session store or a shared pub/sub adapter. The announcement carries a SHA-256 digest of the session id, never the id.

When the session store cannot be read, the connection is closed and the client connects again.

Override `recovery_identity` to bind recovery to something else, the signed-in user across all of that user's sessions, for example:

```crystal
struct UserSocket < Amber::WebSockets::ClientSocket
  def on_connect : Bool
    !session["user_id"]?.nil?
  end

  def recovery_identity : String?
    session["user_id"]?
  end
end
```

`nil` names no owner and never matches, so a signed-out connection of this socket recovers nothing. Return something only the owner's connections have: a constant would make every connection the owner of every other.

## Handshake Origin

A page on any site can open a WebSocket to your application, and the visitor's browser sends your cookies with it. Amber therefore checks the `Origin` header of every handshake before it upgrades the connection, and answers 403 unless the origin is the application's own: the host and port in the request's `Host`, over HTTPS when the application was reached over HTTPS. A sibling subdomain, another port and `null` are other origins.

Pages served from another origin are listed in the settings:

```yaml
websockets:
  allowed_origins:
    - "https://admin.example"
  origin_required: false
```

| Setting | Default | Description |
|---------|---------|-------------|
| `allowed_origins` | `[]` | Whole origins, as a browser sends them, that may connect besides the application's own. `"*"` allows every origin; use it only for sockets that trust no cookie |
| `origin_required` | `false` | Refuse a handshake that has no `Origin` |
| `heartbeat_interval_seconds` | `30` | Seconds between heartbeats (1 to 30). At each one the server pings the client and checks that the connection's session still exists |
| `max_channels_per_socket` | `100` | The most channel topics one socket may be joined to at once (1 to 10,000). See "Join limits" |
| `max_subscribers_per_channel` | `10000` | The most sockets one channel topic may hold at once in a server process (1 to 1,000,000). See "Join limits" |

A handshake with no `Origin` is accepted by default. Every browser sends `Origin` on a WebSocket handshake, so a handshake without one comes from a program (a native application, another server, a command-line tool) that carries no visitor's cookies for another site to borrow. Set `origin_required: true` when browsers are your only clients.

Behind a reverse proxy that replaces `Host` with the upstream's address, the application cannot see its public host: list the public origin in `allowed_origins`, or have the proxy pass `Host` through.

```javascript
// Client-side reconnection (JavaScript)
const ws = new WebSocket(`ws://localhost:3000/ws?connection_id=${savedConnectionId}`);
```

```crystal
struct UserSocket < Amber::WebSockets::ClientSocket
  def on_reconnect
    # Restore channel state, send missed data, notify others
  end
end
```

### Configuration Constants

| Constant | Default | Description |
|----------|---------|-------------|
| `MAX_SOCKET_IDLE_TIME` | `100.seconds` | Maximum idle time before disconnect |
| `RECONNECT_WINDOW` | `60.seconds` | Window for connection recovery |
| `DEFAULT_MESSAGE_BUFFER_SIZE` | `100` | Max buffered messages during disconnect |

## Error Handling

Errors in one channel are isolated and do not affect other channels or crash the socket connection. The `SubscriptionManager` catches exceptions during join, message, and leave operations and forwards them to the channel's `on_error` callback and the socket's `handle_error` method.

```crystal
class ChatChannel < Amber::WebSockets::Channel
  def handle_message(client_socket, msg) : Nil
    # If this raises, only this channel is affected
    raise "Something went wrong"
  end

  def on_error(ex : Exception, client_socket)
    # Report to error tracking service
    ErrorTracker.report(ex, socket_id: client_socket.id)
  end
end

struct UserSocket < Amber::WebSockets::ClientSocket
  def handle_error(ex : Exception, context : String = "unknown")
    Log.error(exception: ex) { "Socket #{@id} error in #{context}: #{ex.message}" }
  end
end
```

## Client-Side Integration

A minimal JavaScript client for connecting to Amber WebSockets:

```javascript
const socket = new WebSocket("ws://localhost:3000/ws");

socket.onopen = () => {
  // Join a channel
  socket.send(JSON.stringify({
    event: "join",
    topic: "chat:lobby",
    payload: {}
  }));
};

socket.onmessage = (event) => {
  const message = JSON.parse(event.data);
  console.log("Received:", message);

  if (message.event === "presence_diff") {
    // Handle presence updates
  }
};

// Send a message to a channel
function sendMessage(text) {
  socket.send(JSON.stringify({
    event: "message",
    topic: "chat:lobby",
    payload: { message: text }
  }));
}

// Leave a channel
function leaveChannel() {
  socket.send(JSON.stringify({
    event: "leave",
    topic: "chat:lobby",
    payload: {}
  }));
}
```

## WebSockets Over HTTP/2 (RFC 8441)

```crystal
require "amber"

struct ChatSocket < Amber::WebSockets::ClientSocket
  channel "chat:*", ChatChannel
end

class ChatChannel < Amber::WebSockets::Channel
  def handle_joined(client_socket, message) : Nil
  end

  def handle_message(client_socket, msg) : Nil
  end

  def handle_leave(client_socket)
  end
end

Amber::Server.configure do |settings|
  settings.server.http2.enabled = true
  settings.server.http2.allows_extended_connect = true

  routes :web do
    websocket "/chat", ChatSocket
  end
end

Amber::Server.start
```

Amber supports bootstrapping WebSockets over HTTP/2 using RFC 8441 extended `CONNECT`. Each WebSocket runs as one stream on the visitor's existing HTTP/2 connection instead of opening a separate HTTP/1.1 connection, and routes through the same `websocket` routes, channels, and `Origin` checks.

### Enabling or Disabling Extended CONNECT

Extended `CONNECT` is on by default (`server.http2.extended_connect: true`, `spec/amber/configuration/http2_config_spec.cr:19`). You can toggle it in `config/environments/<env>.yml` or with `AMBER_SERVER_HTTP2_EXTENDED_CONNECT` (`spec/amber/configuration/http2_config_spec.cr:297`):

```yaml
server:
  http2:
    enabled: true
    extended_connect: true
```

When `extended_connect` is `true`, Amber advertises `SETTINGS_ENABLE_CONNECT_PROTOCOL = 1` in its initial `SETTINGS` frame (`spec/amber/http2/websocket_over_http2_spec.cr:1112`).

When `extended_connect` is `false`, Amber does not advertise the setting, and any incoming extended `CONNECT` stream is reset with `RST_STREAM PROTOCOL_ERROR` (`spec/amber/http2/websocket_over_http2_spec.cr:1112`, `spec/amber/http2/websocket_over_http2_spec.cr:1146`). Browsers then fall back to an HTTP/1.1 `Upgrade` handshake.

### What the Client Must Send

```crystal
require "amber"

client = Amber::HTTP2::Client.new("127.0.0.1", 3000, h2c: true)
begin
  session = client.open_websocket("/chat")
  session.send("hello")
  reply = session.receive
  _ = reply
  session.close
ensure
  client.close
end
```

`Amber::HTTP2::Client#open_websocket` implements the client side of RFC 8441 over both `h2` (TLS ALPN, `spec/amber/http2/client/tls_websocket_spec.cr:58`) and `h2c` (`spec/amber/http2/websocket_over_http2_spec.cr:1129`).

Any RFC 8441 client connecting to Amber must follow these rules:

- **Wait for `SETTINGS_ENABLE_CONNECT_PROTOCOL = 1`:** Do not send an extended `CONNECT` before the server advertises the setting (`spec/amber/http2/websocket_over_http2_spec.cr:1112`). `Amber::HTTP2::Client#open_websocket` raises `Amber::HTTP2::Client::ExtendedConnectUnavailableError` if the server did not advertise it (`spec/amber/http2/websocket_over_http2_spec.cr:1146`).
- **Required pseudo-headers and headers:** Send `:method CONNECT`, `:protocol websocket` (matched case-insensitively), `:scheme`, `:authority`, `:path`, and `sec-websocket-version: 13`, without `sec-websocket-key` (`spec/amber/http2/websocket_over_http2_spec.cr:980`, `spec/amber/http2/websocket_over_http2_spec.cr:1129`).
- **Protocol errors:** Sending `:protocol` on a method other than `CONNECT`, sending duplicate `:protocol` fields, or omitting `:path` resets only that stream with `PROTOCOL_ERROR` (`spec/amber/http2/websocket_over_http2_spec.cr:1001`, `spec/amber/http2/websocket_over_http2_spec.cr:1165`).
- **Handshake status codes:** An accepted handshake answers `200` (not `101`, and with no `Sec-WebSocket-Accept` header) (`spec/amber/http2/websocket_over_http2_spec.cr:1129`). An unsupported `sec-websocket-version` answers `426` with `Sec-WebSocket-Version: 13` (`spec/amber/http2/websocket_over_http2_spec.cr:1023`), a disallowed cross-site `Origin` answers `403` (`spec/amber/http2/websocket_over_http2_spec.cr:1040`), and a path with no socket route answers `404` (`spec/amber/http2/websocket_over_http2_spec.cr:1376`).
- **Framing, flow control, and shutdown:** Once accepted, WebSocket frames travel inside HTTP/2 `DATA` frames under stream and connection flow control (`spec/amber/http2/websocket_over_http2_spec.cr:1386`). A server send that stalls past `server.http2.ping_timeout_seconds` resets the stream (`spec/amber/http2/websocket_over_http2_spec.cr:1604`), and during graceful shutdown Amber sends a `1001` close frame before closing each open stream (`spec/amber/http2/websocket_over_http2_spec.cr:1769`).

## Testing WebSockets

See the [Testing Guide](testing.md) for `WebSocketHelpers` and `TestWebSocket` usage.

## Source Files

- `src/amber/websockets/channel.cr` -- Abstract Channel base class with broadcasting and presence
- `src/amber/websockets/client_socket.cr` -- Abstract ClientSocket struct with authentication
- `src/amber/websockets/client_sockets.cr` -- Global socket registry
- `src/amber/websockets/subscription_manager.cr` -- Dispatches events to channels with error isolation
- `src/amber/websockets/server.cr` -- WebSocket server handler and connection recovery
- `src/amber/websockets/presence.cr` -- Module-level presence tracking store
- `src/amber/websockets/decoders/decoder.cr` -- Abstract Decoder base class
- `src/amber/websockets/decoders/json_decoder.cr` -- Default JSON decoder
- `src/amber/websockets/decoders/text_decoder.cr` -- Plain text decoder
- `src/amber/websockets/decoders/binary_decoder.cr` -- Binary frame decoder
