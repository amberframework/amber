# HTTP/2 Server

## Serve HTTP/2 over TLS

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
  settings.host = "127.0.0.1"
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

Point the two PEM paths at your private key and certificate chain, then request `https://localhost:8443/status`. Keep [`require "amber/tls"`](../../spec/amber/ssl/tls_opt_in_spec.cr#L36 "spec/amber/ssl/tls_opt_in_spec.cr:36") when Amber handles TLS. By default the listener uses [TLS 1.3 on Beryl](../../spec/amber/ssl/tls_opt_in_spec.cr#L106 "spec/amber/ssl/tls_opt_in_spec.cr:106") and [refuses a TLS 1.2-only client](../../spec/amber/ssl/tls_opt_in_spec.cr#L133 "spec/amber/ssl/tls_opt_in_spec.cr:133").

HTTP/2 is [on by default](../../spec/amber/configuration/http2_config_spec.cr#L15 "spec/amber/configuration/http2_config_spec.cr:15"). During TLS negotiation, ALPN selects the application protocol for each connection.

- Amber [negotiates `h2`](../../spec/amber/http2/tls_http2_spec.cr#L107 "spec/amber/http2/tls_http2_spec.cr:107") even when the client [lists `http/1.1` first](../../spec/amber/http2/tls_http2_spec.cr#L115 "spec/amber/http2/tls_http2_spec.cr:115").
- The same port serves HTTP/1.1 when the client [offers only `http/1.1`](../../spec/amber/http2/tls_http2_spec.cr#L244 "spec/amber/http2/tls_http2_spec.cr:244") or [omits ALPN](../../spec/amber/http2/tls_http2_spec.cr#L323 "spec/amber/http2/tls_http2_spec.cr:323"). On Beryl, offering [only `h3`](../../spec/amber/http2/tls_http2_spec.cr#L122 "spec/amber/http2/tls_http2_spec.cr:122") yields TLS alert 120 (`no_application_protocol`).
- With `server.http2.enabled = false`, a mixed offer [selects HTTP/1.1](../../spec/amber/http2/tls_http2_spec.cr#L294 "spec/amber/http2/tls_http2_spec.cr:294") and [`h2` alone gets alert 120](../../spec/amber/http2/tls_http2_spec.cr#L273 "spec/amber/http2/tls_http2_spec.cr:273").

## Use `h2c` behind a reverse proxy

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

For a proxy on the same host, set its upstream to `127.0.0.1:3000` and choose cleartext HTTP/2 with prior knowledge (`h2c`). The proxy starts the connection with the HTTP/2 preface. Amber accepts [a preface split across writes](../../spec/amber/http2/dual_protocol_server_spec.cr#L568 "spec/amber/http2/dual_protocol_server_spec.cr:568") and serves [HTTP/1.1 on the same port](../../spec/amber/http2/dual_protocol_server_spec.cr#L536 "spec/amber/http2/dual_protocol_server_spec.cr:536"), including [a split `POST`](../../spec/amber/http2/dual_protocol_server_spec.cr#L553 "spec/amber/http2/dual_protocol_server_spec.cr:553").

You can also set [these three HTTP/2 options](../../spec/amber/docs/http2_guide_spec.cr#L91 "spec/amber/docs/http2_guide_spec.cr:91") in `config/environments/production.yml` or use the [`AMBER_SERVER_HTTP2_*` environment variables](../../spec/amber/configuration/http2_config_spec.cr#L293 "spec/amber/configuration/http2_config_spec.cr:293").

```yaml
server:
  http2:
    enabled: true
    h2c: true
    limits: internal_server
```

On this shared TCP port, [`h2c: false`](../../spec/amber/configuration/http2_config_spec.cr#L77 "spec/amber/configuration/http2_config_spec.cr:77") (`serves_h2c = false`) makes Amber [answer the preface as HTTP/1.1](../../spec/amber/http2/dual_protocol_server_spec.cr#L582 "spec/amber/http2/dual_protocol_server_spec.cr:582").

## Choose a preset and set abuse limits

```crystal
require "amber"

Amber::Server.configure do |settings|
  http2 = settings.server.http2
  http2.limits = "public_server"
  http2.max_concurrent_streams = 64
  http2.validate!
end
```

Start with the [default `public_server` preset](../../spec/amber/configuration/http2_config_spec.cr#L15 "spec/amber/configuration/http2_config_spec.cr:15") for a public listener. Consider [`internal_server`](../../spec/amber/configuration/http2_config_spec.cr#L77 "spec/amber/configuration/http2_config_spec.cr:77") when a trusted proxy shares one connection across many clients. The [preset comparison](../../spec/amber/docs/http2_guide_spec.cr#L118 "spec/amber/docs/http2_guide_spec.cr:118") shows the values before overrides.

| Limit | `public_server` | `internal_server` |
|---|---:|---:|
| `max_concurrent_streams` | 100 | 250 |
| `initial_window_size` | 65_535 | 1_048_576 |
| `connection_window_size` | 1_048_576 | 16_777_216 |
| `max_header_list_bytes` | 16_384 | 65_536 |
| `header_table_size` | 4_096 | 4_096 |
| `max_streams_per_connection` | 10_000 | 1_000_000 |
| `max_frame_size` | 16_384 | 16_384 |
| `max_header_block_bytes` | 32_768 | 131_072 |
| `max_continuation_frames` | 16 | 64 |
| `max_resets_per_window` | 200 | 1_000 |
| `reset_ratio_floor` | 100 | 250 |
| `max_control_frames_per_window` | 1_000 | 10_000 |
| `abuse_window` | 10.0 s | 10.0 s |
| `max_outbound_queue_bytes` | 1_048_576 | 4_194_304 |

Call `validate!` after setting overrides in code. It raises [`Amber::Exceptions::ConfigurationError` with the invalid settings](../../spec/amber/configuration/http2_config_spec.cr#L238 "spec/amber/configuration/http2_config_spec.cr:238"). The server also [checks these settings before it binds a listener](../../spec/amber/server/build_http_server_spec.cr#L411 "spec/amber/server/build_http_server_spec.cr:411"), so a bad value stops the start with `Amber::Exceptions::ConfigurationError` and a message such as `Configuration errors:` followed by `- server.http2.max_concurrent_streams must be between 1 and 1000000, got 0`.

- `max_concurrent_streams` limits [simultaneous requests](../../spec/amber/http2/dual_protocol_server_spec.cr#L1636 "spec/amber/http2/dual_protocol_server_spec.cr:1636"). At `max_streams_per_connection`, Amber [finishes the last request and sends `GOAWAY NO_ERROR`](../../spec/amber/http2/dual_protocol_server_spec.cr#L1820 "spec/amber/http2/dual_protocol_server_spec.cr:1820").
- A request reset in the same read [never reaches the handler](../../spec/amber/http2/dual_protocol_server_spec.cr#L1146 "spec/amber/http2/dual_protocol_server_spec.cr:1146"). With the public preset, [resetting 101 requests in one window](../../spec/amber/http2/dual_protocol_server_spec.cr#L2082 "spec/amber/http2/dual_protocol_server_spec.cr:2082") can trigger `GOAWAY ENHANCE_YOUR_CALM`.
- Exceeding the HPACK decoder work budget produces [`GOAWAY ENHANCE_YOUR_CALM` without an HTTP status](../../spec/amber/http2/dual_protocol_server_spec.cr#L454 "spec/amber/http2/dual_protocol_server_spec.cr:454").

## What changes for your app

```crystal
require "amber"

class ItemsController < Amber::Controller::Base
  def show : String
    host = request.headers["Host"]? || ""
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

HTTP/2 requests go through [Amber routes, pipes and controllers](../../spec/amber/http2/dual_protocol_server_spec.cr#L1294 "spec/amber/http2/dual_protocol_server_spec.cr:1294").

- **Server push.** Request related resources separately. When a handler sets a stylesheet preload link, Amber [returns the link without sending a `PUSH_PROMISE`](../../spec/amber/http2/server_push_spec.cr#L78-L83 "spec/amber/http2/server_push_spec.cr:78-83") even when the client allows push. A client that sends [`PUSH_PROMISE`](../../spec/amber/http2/dual_protocol_server_spec.cr#L2325 "spec/amber/http2/dual_protocol_server_spec.cr:2325") gets `GOAWAY PROTOCOL_ERROR`.
- **Request trailers.** [Trailing headers end the body](../../spec/amber/http2/dual_protocol_server_spec.cr#L2339 "spec/amber/http2/dual_protocol_server_spec.cr:2339") and stay separate from `request.headers`. Amber accepts [`te: trailers`](../../spec/amber/http2/dual_protocol_server_spec.cr#L1335 "spec/amber/http2/dual_protocol_server_spec.cr:1335"), resets the stream for [`te: gzip`](../../spec/amber/http2/dual_protocol_server_spec.cr#L1393 "spec/amber/http2/dual_protocol_server_spec.cr:1393") and [strips `te` from responses](../../spec/amber/http2/dual_protocol_server_spec.cr#L1852 "spec/amber/http2/dual_protocol_server_spec.cr:1852").
- **Request headers.** Read `:authority` as `Host`. Amber [joins split cookies with `; `](../../spec/amber/http2/dual_protocol_server_spec.cr#L492 "spec/amber/http2/dual_protocol_server_spec.cr:492") and [preserves the order of repeated values](../../spec/amber/http2/dual_protocol_server_spec.cr#L1237 "spec/amber/http2/dual_protocol_server_spec.cr:1237"). An [uppercase field name](../../spec/amber/http2/dual_protocol_server_spec.cr#L1393 "spec/amber/http2/dual_protocol_server_spec.cr:1393") or a [GET missing `:path`](../../spec/amber/http2/dual_protocol_server_spec.cr#L1927 "spec/amber/http2/dual_protocol_server_spec.cr:1927") gets `RST_STREAM PROTOCOL_ERROR`.
- **Response headers.** Amber [lowercases names and removes connection-specific fields](../../spec/amber/http2/dual_protocol_server_spec.cr#L1872 "spec/amber/http2/dual_protocol_server_spec.cr:1872"), including [fields named in `Connection`](../../spec/amber/http2/dual_protocol_server_spec.cr#L1893 "spec/amber/http2/dual_protocol_server_spec.cr:1893").

## Check conformance with `h2spec`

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

The [CI fixture](../../spec/fixtures/http2/h2spec_server.cr#L12) uses separate ports for `h2c` and TLS. When selected, the [`crystal-alpha` conformance step](../../.github/workflows/ci.yml#L601-L642) verifies TLS 1.3 with ALPN `h2` and requires `146 tests, 146 passed, 0 skipped, 0 failed` from `h2spec` 2.6.0 on each transport.
