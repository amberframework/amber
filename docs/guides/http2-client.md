# HTTP/2 Client (`Amber::HTTP2::Client`)

`Amber::HTTP2::Client` speaks HTTP/2 (over TLS 1.3 ALPN or plaintext `h2c`) and falls back to HTTP/1.1 when a peer does not negotiate `h2`, using the same `get`/`post`/`exec` API shape as Crystal's `HTTP::Client`.

## Making One Request

```crystal
require "amber"
require "amber/tls"

client = Amber::HTTP2::Client.new("example.com", tls: true)
begin
  response = client.get("/status")
  _ = response.status_code
  _ = response.body
  _ = client.protocol
ensure
  client.close
end
```

Over TLS (`tls: true`, which requires `require "amber/tls"`), the client offers ALPN `["h2", "http/1.1"]`. When the server picks `h2`, `client.protocol` is `Amber::HTTP2::Client::Protocol::HTTP2` (`spec/amber/http2/client/tls_client_spec.cr:59`); otherwise it speaks `HTTP1_1` on the same connection (`spec/amber/http2/client/tls_client_spec.cr:92`).

In plaintext, pass `h2c: true` for prior-knowledge HTTP/2 or leave it `false` (default) for HTTP/1.1 (`spec/amber/http2/client/h2c_client_spec.cr:93`, `spec/amber/http2/client/h2c_client_spec.cr:337`). You can also construct a client from a `URI` (`spec/amber/http2/client/h2c_client_spec.cr:373`).

Every verb method (`get`, `post`, `put`, `patch`, `delete`, `head`, `options`, and `exec`) returns an `Amber::HTTP2::Client::Response`, a subclass of `HTTP::Client::Response` that adds `#was_retried?` (`spec/amber/http2/client/request_lifecycle_spec.cr:856`, `spec/amber/http2/client/request_lifecycle_spec.cr:878`).

When you do not set `Accept-Encoding` and `decompress` is `true` (default), the client requests `gzip, deflate, br` and decodes the response automatically (`spec/amber/http2/client/h2c_client_spec.cr:293`, `spec/amber/http2/client/h2c_client_spec.cr:305`, `spec/amber/http2/client/h2c_client_spec.cr:315`).

## Reusing One Client Across Requests

```crystal
require "amber"

client = Amber::HTTP2::Client.new(URI.parse("http://127.0.0.1:3000"), h2c: true)
client.max_retries = 3
client.max_http1_connections = 32
client.http1_idle_timeout = 30.seconds

done = Channel(Int32).new
begin
  5.times do |index|
    spawn do
      response = client.get("/items/#{index}")
      done.send(response.status_code)
    end
  end
  5.times { done.receive }
ensure
  client.close
end
```

Create one client per origin and share it across fibers. Set properties before the first request; each request snapshots settings when it starts (`spec/amber/http2/client/request_lifecycle_spec.cr:796`).

- **HTTP/2 multiplexing:** All concurrent requests share one TCP/TLS connection, obeying the server's `SETTINGS_MAX_CONCURRENT_STREAMS` (and assuming `100` streams before `SETTINGS` arrive) (`spec/amber/http2/client/h2c_client_spec.cr:155`, `spec/amber/http2/client/h2c_client_spec.cr:170`, `spec/amber/http2/client/hostile_server_spec.cr:161`, `spec/amber/http2/client/hostile_server_spec.cr:550`).
- **HTTP/1.1 pooling:** When talking HTTP/1.1, the client pools up to `max_http1_connections` (default `32`) and retires idle sockets older than `http1_idle_timeout` (default `30.seconds`) (`spec/amber/http2/client/request_lifecycle_spec.cr:426`, `spec/amber/http2/client/request_lifecycle_spec.cr:447`, `spec/amber/http2/client/request_lifecycle_spec.cr:482`).
- **Lossless retries:** Requests refused unprocessed (`RST_STREAM REFUSED_STREAM` or above a `GOAWAY`'s last stream id) are retried automatically up to `max_retries` times (default `3`; negative raises `ArgumentError`), regardless of HTTP method (`spec/amber/http2/client/hostile_server_spec.cr:62`, `spec/amber/http2/client/hostile_server_spec.cr:93`, `spec/amber/http2/client/hostile_server_spec.cr:253`, `spec/amber/http2/client/h2c_client_spec.cr:427`). Requests with `String`, `Bytes`, or `IO::Memory` bodies replay; streamed non-`IO::Memory` bodies do not.
- **Reopening after `close`:** Calling `client.close` ends open connections immediately; a subsequent request opens a fresh connection (`spec/amber/http2/client/h2c_client_spec.cr:325`, `spec/amber/http2/client/request_lifecycle_spec.cr:331`).

## Streaming Request and Response Bodies

```crystal
require "amber"

client = Amber::HTTP2::Client.new("127.0.0.1", 3000, h2c: true)
client.max_response_body_bytesize = 67_108_864_i64

begin
  upload_io = IO::Memory.new("streamed payload")
  post_response = client.post("/ingest", body: upload_io)
  _ = post_response.status_code

  destination = IO::Memory.new
  client.get("/large-export") do |response|
    IO.copy(response.body_io, destination)
  end
ensure
  client.close
end
```

Pass any `IO` as `body:` to stream a request body under HTTP/2 flow control (`spec/amber/http2/client/h2c_client_spec.cr:190`, `spec/amber/http2/client/h2c_client_spec.cr:203`).

Non-block calls (`client.get("/path")`) buffer the decoded body in memory up to `max_response_body_bytesize` (default `67_108_864`, 64 MiB; `0` allows zero body bytes; negative raises `ArgumentError`). One byte past the cap raises `Amber::HTTP2::Client::ResponseTooLargeError` (`spec/amber/http2/client/h2c_client_spec.cr:243`, `spec/amber/http2/client/h2c_client_spec.cr:261`, `spec/amber/http2/client/h2c_client_spec.cr:460`, `spec/amber/http2/client/request_lifecycle_spec.cr:224`).

Use the block form to stream arbitrarily large responses through `response.body_io` without holding them in memory (`spec/amber/http2/client/h2c_client_spec.cr:127`). Leaving the block early without reading the whole body still keeps the HTTP/2 connection usable (`spec/amber/http2/client/h2c_client_spec.cr:144`) and closes an HTTP/1.1 connection safely (`spec/amber/http2/client/request_lifecycle_spec.cr:385`).

If an HTTP/2 server sends response trailers, the client merges them into `response.headers` once the body ends (`spec/amber/http2/client/hostile_server_spec.cr:199`).

## Timeouts and Abandonment

```crystal
require "amber"

client = Amber::HTTP2::Client.new(
  "127.0.0.1",
  3000,
  h2c: true,
  connect_timeout: 10.seconds,
  read_timeout: 60.seconds,
  response_head_timeout: 15.seconds,
  body_read_timeout: 30.seconds,
  request_timeout: 120.seconds,
  idle_timeout: 90.seconds,
  ping_timeout: 20.seconds,
)

abandon = Channel(Nil).new
begin
  request = HTTP::Request.new("GET", "/slow")
  response = client.exec(request, abandon: abandon)
  _ = response.status_code
ensure
  client.close
end
```

- **`connect_timeout` (default `10.seconds`):** Time allowed for TCP connect and TLS handshake.
- **`read_timeout` (default `60.seconds`, range `1.nanosecond..2_147_483_647.milliseconds`):** Default limit for each wait — waiting for a free stream or connection, waiting for the response head, and waiting for each chunk of body (`spec/amber/http2/client/h2c_client_spec.cr:485`, `spec/amber/http2/client/h2c_client_spec.cr:493`, `spec/amber/http2/client/h2c_client_spec.cr:513`, `spec/amber/http2/client/request_lifecycle_spec.cr:318`, `spec/amber/http2/client/request_lifecycle_spec.cr:988`). Values at or below `0` or above `2_147_483_647.milliseconds` raise `ArgumentError` (`spec/amber/http2/client/h2c_client_spec.cr:528`).
- **`response_head_timeout` (default `nil`, uses `read_timeout`):** Wall-clock limit for the full response head, even if the server trickles bytes (`spec/amber/http2/client/request_lifecycle_spec.cr:893`, `spec/amber/http2/client/request_lifecycle_spec.cr:907`, `spec/amber/http2/client/request_lifecycle_spec.cr:952`).
- **`body_read_timeout` (default `nil`, uses `read_timeout`):** Per-read idle limit once the body begins (`spec/amber/http2/client/request_lifecycle_spec.cr:933`, `spec/amber/http2/client/request_lifecycle_spec.cr:968`).
- **`request_timeout` (default `nil`, off):** End-to-end wall-clock limit across the entire request (`spec/amber/http2/client/request_lifecycle_spec.cr:406`, `spec/amber/http2/client/request_lifecycle_spec.cr:773`).
- **`idle_timeout` (default `90.seconds`):** Closes an idle HTTP/2 connection after `idle_timeout` with no active streams.
- **`ping_timeout` (default `20.seconds`):** Silent peers with open streams are probed with `PING` and fail with `TimeoutError` if no `PING ACK` arrives within `ping_timeout` (`spec/amber/http2/client/hostile_server_spec.cr:141`, `spec/amber/http2/client/hostile_server_spec.cr:340`).
- **Abandonment (`abandon:`):** Passing a `Channel(Nil)` to `exec` lets another fiber cancel an in-flight request by closing the channel; the HTTP/2 stream is reset with `CANCEL` (or the HTTP/1.1 connection is closed) and `exec` raises `Amber::HTTP2::Client::AbandonedError` (`spec/amber/http2/client/abandon_spec.cr:176`, `spec/amber/http2/client/abandon_spec.cr:346`).

## Handling Errors

```crystal
require "amber"

client = Amber::HTTP2::Client.new("127.0.0.1", 3000, h2c: true)
begin
  response = client.get("/data")
  _ = response.body
rescue error : Amber::HTTP2::Client::TimeoutError
  _ = error.message
rescue error : Amber::HTTP2::Client::StreamRefusedError
  _ = error.error_code
rescue error : Amber::HTTP2::Client::StreamResetError
  _ = error.error_code
rescue error : Amber::HTTP2::Client::ResponseTooLargeError
  _ = error.message
rescue error : Amber::HTTP2::Client::Error
  _ = error.message
ensure
  client.close
end
```

Every client error inherits from `Amber::HTTP2::Client::Error < IO::Error`, so code rescuing `IO::Error` continues to work.

| Error class | When raised | Proof |
|---|---|---|
| `ConnectionFailedError` | DNS failure, refused TCP connection, or TLS handshake error | `spec/amber/http2/client/h2c_client_spec.cr:380` |
| `ConnectionLostError` | Connection closed mid-request or body read failed | `spec/amber/http2/client/request_lifecycle_spec.cr:331`, `spec/amber/http2/client/http1_body_spec.cr:49` |
| `TimeoutError` | Connect, read, head, body, request, pool-wait, or PING timeout expired | `spec/amber/http2/client/request_lifecycle_spec.cr:318`, `spec/amber/http2/client/hostile_server_spec.cr:141` |
| `StreamRefusedError` | Server refused the stream unprocessed (`REFUSED_STREAM` / `GOAWAY`) after `max_retries` | `spec/amber/http2/client/hostile_server_spec.cr:112` |
| `StreamResetError` | Server reset the stream with another HTTP/2 error code (`#error_code`, `#error_code_value`) | `spec/amber/http2/client/hostile_server_spec.cr:127` |
| `ProtocolError` | HTTP/2 connection error or server `GOAWAY` with an error code (`#error_code`) | `spec/amber/http2/client/hostile_server_spec.cr:774` |
| `InvalidResponseError` | Malformed HTTP/1.1 response or more than 5 interim `1xx` responses | `spec/amber/http2/client/http1_interim_response_spec.cr:179` |
| `ResponseTooLargeError` | Non-block response body exceeded `max_response_body_bytesize` | `spec/amber/http2/client/h2c_client_spec.cr:261`, `spec/amber/http2/client/request_lifecycle_spec.cr:224` |
| `DecodingError` | Malformed or over-limit gzip, deflate, or Brotli response body | `spec/amber/http2/client/request_lifecycle_spec.cr:820`, `spec/amber/http2/client/request_lifecycle_spec.cr:838` |
| `AbandonedError` | Caller closed the `abandon:` channel before the request finished | `spec/amber/http2/client/abandon_spec.cr:176`, `spec/amber/http2/client/abandon_spec.cr:346` |
| `ExtendedConnectUnavailableError` / `WebSocketRefusedError` | `open_websocket` over HTTP/2 when the peer lacks RFC 8441 support or returns non-2xx | `spec/amber/http2/websocket_over_http2_spec.cr:1146`, `spec/amber/http2/websocket_over_http2_spec.cr:1376` |
