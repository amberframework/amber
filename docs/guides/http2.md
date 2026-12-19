# HTTP/2 Server

Amber V2 speaks HTTP/2 (RFC 9113) by default alongside HTTP/1.1 on the same listener, over TLS 1.3 via ALPN (`h2`) and over plaintext via prior-knowledge `h2c`.

## Turning On `h2` Over TLS (ALPN)

```crystal
require "amber"
require "amber/tls"

class StatusController < Amber::Controller::Base
  def show : String
    response.content_type = "text/plain"
    "ok"
  end
end

Amber::Server.configure do |settings|
  settings.host = "0.0.0.0"
  settings.port = 8443
  settings.server.ssl.key_file = "config/tls/key.pem"
  settings.server.ssl.cert_file = "config/tls/chain.pem"
  settings.server.http2.enabled = true

  pipeline :api do
    plug Amber::Pipe::Error.new
  end

  routes :api do
    get "/status", StatusController, :show
  end
end

Amber::Server.start
```

Add `require "amber/tls"` when your app terminates TLS itself. Amber speaks TLS 1.3 only (using Beryl, with no OpenSSL dependency).

With `server.http2.enabled` set to `true` (the default), the TLS listener offers ALPN protocols `["h2", "http/1.1"]` in server preference order, so clients offering `h2` negotiate HTTP/2 even if they list `http/1.1` first (`spec/amber/http2/tls_http2_spec.cr:107`, `spec/amber/http2/tls_http2_spec.cr:115`).

Clients offering only `http/1.1` or no ALPN extension get HTTP/1.1 on the same port (`spec/amber/http2/tls_http2_spec.cr:244`, `spec/amber/http2/tls_http2_spec.cr:323`). Clients offering only an unsupported ALPN protocol (such as `h3`) receive the TLS `no_application_protocol` alert (`120`) (`spec/amber/http2/tls_http2_spec.cr:122`).

Setting `server.http2.enabled = false` makes the TLS listener offer only `http/1.1` and turns HTTP/2 off everywhere (`spec/amber/http2/tls_http2_spec.cr:294`, `spec/amber/http2/dual_protocol_server_spec.cr:580`).

## Running `h2c` Behind a Reverse Proxy

```crystal
require "amber"

Amber::Server.configure do |settings|
  settings.host = "127.0.0.1"
  settings.port = 3000
  settings.server.http2.enabled = true
  settings.server.http2.serves_h2c = true
  settings.server.http2.limits = "internal_server"
end

Amber::Server.start
```

The same settings work in `config/environments/production.yml` (or through `AMBER_SERVER_HTTP2_*` environment variables, `spec/amber/configuration/http2_config_spec.cr:293`):

```yaml
server:
  http2:
    enabled: true
    h2c: true
    limits: internal_server
```

On a plaintext TCP listener or `server.unix_socket`, `server.http2.h2c` is `true` by default (`spec/amber/configuration/http2_config_spec.cr:15`). Amber peeks at the first 24 bytes without consuming them: a connection opening with the HTTP/2 prior-knowledge preface (`PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n`) is served as HTTP/2, even if the preface arrives in pieces, while any other connection (including a `POST` request that shares the first byte `P`) is replayed to HTTP/1.1 (`spec/amber/http2/dual_protocol_server_spec.cr:523`, `spec/amber/http2/dual_protocol_server_spec.cr:540`, `spec/amber/http2/dual_protocol_server_spec.cr:555`).

Setting `server.http2.h2c` to `false` (`serves_h2c = false`) sends every plaintext connection to HTTP/1.1 (`spec/amber/http2/dual_protocol_server_spec.cr:569`).

If you want a plaintext listener that speaks only HTTP/2 behind a proxy, bind it with `DualProtocolServer#bind_http2_only_tcp`; any non-HTTP/2 traffic receives `GOAWAY PROTOCOL_ERROR` (`spec/amber/http2/dual_protocol_server_spec.cr:594`):

```crystal
require "amber"

class ProxyBackendHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    context.response.print("ok")
  end
end

http2_config = Amber::Configuration::HTTP2Config.new
http2_config.limits = "internal_server"

server = Amber::HTTP2::DualProtocolServer.new(ProxyBackendHandler.new, http2_config)
server.bind_http2_only_tcp("127.0.0.1", 3000)
server.listen
```

## Limit Presets and Abuse Limits

```crystal
require "amber"

Amber::Server.configure do |settings|
  http2 = settings.server.http2
  http2.limits = "public_server"
  http2.max_concurrent_streams = 100
  http2.initial_window_size = 65_535_u32
  http2.connection_window_size = 1_048_576_u32
  http2.max_header_list_bytes = 16_384_u32
  http2.header_table_size = 4_096
  http2.max_streams_per_connection = 10_000
  http2.preface_timeout_seconds = 10.0
  http2.idle_timeout_seconds = 300.0
  http2.header_timeout_seconds = 10.0
  http2.ping_timeout_seconds = 20.0
  http2.drain_timeout_seconds = 30.0
end
```

`server.http2.limits` chooses between two presets built into `Mica::HTTP2::ConnectionLimits`: `"public_server"` (default, for internet-facing listeners) and `"internal_server"` (for listeners behind a trusted proxy that multiplexes many visitors onto one connection) (`spec/amber/configuration/http2_config_spec.cr:15`, `spec/amber/configuration/http2_config_spec.cr:28`, `spec/amber/configuration/http2_config_spec.cr:77`).

| Limit | `public_server` | `internal_server` | Valid override range |
|---|---|---|---|
| `max_concurrent_streams` | `100` | `250` | `1..1_000_000` |
| `initial_window_size` | `65_535` (64 KiB - 1) | `1_048_576` (1 MiB) | `1..2_147_483_647` |
| `connection_window_size` | `1_048_576` (1 MiB) | `16_777_216` (16 MiB) | `65_535..2_147_483_647` |
| `max_header_list_bytes` | `16_384` (16 KiB) | `65_536` (64 KiB) | `1..2_147_483_647` |
| `header_table_size` | `4_096` | `4_096` | `0..65_536` |
| `max_streams_per_connection` | `10_000` | `1_000_000` | `>= 1` |
| `max_frame_size` (preset) | `16_384` | `16_384` | preset only |
| `max_header_block_bytes` / `max_continuation_frames` (preset) | `32_768` / `16` | `131_072` / `64` | preset only |
| `max_resets_per_window` / `reset_ratio_floor` (10 s window) | `200` / `100` | `1_000` / `250` | preset only |
| `max_control_frames_per_window` (10 s window) | `1_000` | `10_000` | preset only |
| `max_outbound_queue_bytes` (preset) | `1_048_576` (1 MiB) | `4_194_304` (4 MiB) | preset only |

Any configured override outside its range raises `Amber::Exceptions::ConfigurationError` when settings load or before the server binds (`spec/amber/configuration/http2_config_spec.cr:47`, `spec/amber/configuration/http2_config_spec.cr:54`, `spec/amber/configuration/http2_config_spec.cr:238`, `spec/amber/http2/dual_protocol_server_spec.cr:1458`).

Each HTTP/2 timeout (`preface_timeout_seconds` default `10.0`, `idle_timeout_seconds` default `300.0`, `header_timeout_seconds` default `10.0`, `ping_timeout_seconds` default `20.0`, `drain_timeout_seconds` default `30.0`) must be greater than `0` and at most `86400` seconds (one day) (`spec/amber/configuration/http2_config_spec.cr:254`, `spec/amber/configuration/http2_config_spec.cr:269`, `spec/amber/configuration/http2_config_spec.cr:284`).

Amber enforces abuse protections automatically on every connection:

- **Rapid Reset and reset floods:** A stream reset in the same socket read never starts a handler fiber, and exceeding the reset window ends the connection with `GOAWAY ENHANCE_YOUR_CALM` (`spec/amber/http2/dual_protocol_server_spec.cr:1133`, `spec/amber/http2/dual_protocol_server_spec.cr:2069`).
- **HPACK decoder work budget:** Exceeding the HPACK decoder work limit ends the connection with `GOAWAY ENHANCE_YOUR_CALM` without dispatching a handler (`spec/amber/http2/dual_protocol_server_spec.cr:441`).
- **Stream lifetime and idle/liveness timeouts:** Reaching `max_streams_per_connection` triggers a graceful `GOAWAY` (`spec/amber/http2/dual_protocol_server_spec.cr:1807`). Connections that fail to finish their preface or initial `SETTINGS`, stay idle past `idle_timeout_seconds`, or stop answering `PING` within `ping_timeout_seconds` are closed (`spec/amber/http2/dual_protocol_server_spec.cr:894`, `spec/amber/http2/dual_protocol_server_spec.cr:905`, `spec/amber/http2/dual_protocol_server_spec.cr:916`, `spec/amber/http2/dual_protocol_server_spec.cr:2201`).
- **Flow-control backpressure and graceful drain:** Handlers pause when a client's receive window is full (`spec/amber/http2/dual_protocol_server_spec.cr:619`), and shutdown sends two `GOAWAY` frames separated by a `PING` so in-flight requests finish within `drain_timeout_seconds` (`spec/amber/http2/dual_protocol_server_spec.cr:676`).

## What Changes for Your App

```crystal
require "amber"

class ItemsController < Amber::Controller::Base
  def show : String
    # :authority is exposed as Host, and split cookie fields are joined with "; ".
    host = request.headers["Host"]? || ""
    # Connection-specific response headers (like Connection or Keep-Alive) are dropped automatically on HTTP/2.
    response.headers["Cache-Control"] = "public, max-age=60"
    response.content_type = "text/plain"
    "served for #{host}"
  end
end

Amber::Server.configure do
  pipeline :api do
    plug Amber::Pipe::Error.new
  end

  routes :api do
    get "/items", ItemsController, :show
  end
end
```

Most controllers, pipes, and routes run identically over HTTP/1.1 and HTTP/2 (`spec/amber/http2/dual_protocol_server_spec.cr:1281`), with four protocol differences to keep in mind:

- **No server push:** Amber never sends `PUSH_PROMISE` frames and refuses any peer `PUSH_PROMISE` with `GOAWAY PROTOCOL_ERROR` (`spec/amber/http2/dual_protocol_server_spec.cr:2289`).
- **Trailers:** Incoming request trailers end the request body stream cleanly without merging trailers into `request.headers` (`spec/amber/http2/dual_protocol_server_spec.cr:2303`). `te: trailers` is the only valid `TE` request header (`spec/amber/http2/dual_protocol_server_spec.cr:1322`, `spec/amber/http2/dual_protocol_server_spec.cr:1380`), and Amber's server `HTTP::Server::Response` API does not emit HTTP/2 response trailers (`TE` is stripped from responses, `spec/amber/http2/dual_protocol_server_spec.cr:1839`).
- **Header rules:** Incoming `:authority` populates `request.headers["Host"]` when `Host` is absent, split `cookie` headers are joined with `"; "`, and repeated headers keep their order (`spec/amber/http2/dual_protocol_server_spec.cr:479`, `spec/amber/http2/dual_protocol_server_spec.cr:1224`). Malformed fields, uppercase names, missing `:path`, or connection-specific request headers (`connection`, `keep-alive`, `proxy-connection`, `transfer-encoding`, `upgrade`, or `te` other than `trailers`) are reset with `RST_STREAM PROTOCOL_ERROR` (`spec/amber/http2/dual_protocol_server_spec.cr:1256`, `spec/amber/http2/dual_protocol_server_spec.cr:1380`, `spec/amber/http2/dual_protocol_server_spec.cr:1914`). On responses, Amber lowercases field names and strips connection-specific headers plus any header listed in `Connection` (`spec/amber/http2/dual_protocol_server_spec.cr:1859`, `spec/amber/http2/dual_protocol_server_spec.cr:1879`).
- **Content-Length and bodyless responses:** Writing past a committed `Content-Length` sends only the declared bytes, resets the stream with `INTERNAL_ERROR`, and raises `Amber::Server::ResponseLengthExceeded` (`spec/amber/http2/response_body_limits_spec.cr:351`, `spec/amber/http2/response_body_limits_spec.cr:373`). Closing short resets the stream and raises `Amber::Server::ResponseLengthShort` (`spec/amber/http2/response_body_limits_spec.cr:552`). `HEAD`, `204`, and `304` responses send no `DATA` frames (`spec/amber/http2/response_body_limits_spec.cr:265`, `spec/amber/http2/response_body_limits_spec.cr:648`, `spec/amber/http2/response_body_limits_spec.cr:687`).

## Conformance (`h2spec`)

```crystal
require "amber"
require "amber/tls"

class ConformanceHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    context.response.print("hello world")
  end
end

server = Amber::HTTP2::DualProtocolServer.new(ConformanceHandler.new, Amber::Configuration::HTTP2Config.new)
server.bind_http2_only_tcp("127.0.0.1", 8080)
Amber::TLS::Backend.bind_listener(server, "127.0.0.1", 8443, "config/tls/key.pem", "config/tls/chain.pem", false)
server.listen
```

Amber's CI builds `spec/fixtures/http2/h2spec_server.cr:1` (the same two-listener setup above) and runs `h2spec` 2.6.0 against both cleartext `h2c` and TLS 1.3 (`ALPN: h2`) on every run (`.github/workflows/ci.yml`), asserting `146 tests, 146 passed, 0 skipped, 0 failed` on both transports.
