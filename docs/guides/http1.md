# HTTP/1.1 Server

Amber V2 serves HTTP/1.1 out of the box on TCP and UNIX sockets, with bounded request lines, bounded header sections, connection limits, and connection deadlines.

## Starting an HTTP/1.1 Server

```crystal
require "amber"

class HealthController < Amber::Controller::Base
  def show : String
    response.content_type = "text/plain"
    "ok"
  end
end

Amber::Server.configure do |settings|
  settings.host = "127.0.0.1"
  settings.port = 3000

  pipeline :api do
    plug Amber::Pipe::Error.new
  end

  routes :api do
    get "/health", HealthController, :show
  end
end

Amber::Server.start
```

`Amber::Server.configure` configures your pipelines, routes, and settings on `Amber.settings`, and `Amber::Server.start` binds the listener and enters the accept loop.

By default, Amber binds `localhost` on port `3000` (`spec/amber/configuration/server_config_spec.cr:6`) with a `server.listen_backlog` of `4096`, no `server.max_connections` cap (`0`), and a `150`-second `server.keep_alive_timeout_seconds` (`spec/amber/configuration/server_config_spec.cr:17`). HTTP/2 is enabled by default (`server.http2.enabled: true`, `spec/amber/configuration/http2_config_spec.cr:15`), and every plain connection that does not start with an HTTP/2 preface is served as HTTP/1.1 (`spec/amber/http2/dual_protocol_server_spec.cr:523`); set `settings.server.http2.enabled = false` to serve HTTP/1.1 only (`spec/amber/server/build_http_server_spec.cr:88`).

You can also build a server directly with `Amber::Server::BuildHTTPServer` when you want to bind your own listener or embed a plain `HTTP::Handler` with the same connection limits and deadlines (`spec/amber/server/build_http_server_spec.cr:78`, `spec/amber/server/build_http_server_spec.cr:88`):

```crystal
require "amber"

class EchoHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    context.response.content_type = "text/plain"
    context.response.print("ok")
  end
end

server_config = Amber::Configuration::ServerConfig.new
server_config.max_connections = 500_u32
server_config.keep_alive_timeout_seconds = 150

server = Amber::Server::BuildHTTPServer.new(EchoHandler.new, server_config).perform
Amber::Server.bind_tcp_listener(server, "127.0.0.1", 3000, true, server_config.tcp_nodelay?, server_config.listen_backlog)
server.listen
```

## Request Line, Header, and Body Limits

```crystal
require "amber"

Amber::Server.configure do |settings|
  settings.params.max_form_body_bytes = 8_388_608
  settings.params.max_multipart_body_bytes = 134_217_728_i64
  settings.params.max_file_bytes = 67_108_864_i64
  settings.params.max_document_body_bytes = 8_388_608
end
```

You can also set these body limits in `config/environments/<env>.yml` under `params:` or with `AMBER_PARAMS_*` environment variables (for example `AMBER_PARAMS_MAX_FORM_BODY_BYTES`).

- **Request line limit (8,192 bytes before LF):** Crystal's `HTTP::MAX_REQUEST_LINE_SIZE` caps the request line at `8192` bytes before `\n` (CR counts toward the limit, so `8191` bytes before `\r\n` or `8192` bytes before bare `\n` pass). One byte more is refused with `414 URI Too Long` and the server closes the connection (`spec/amber/server/request_loop_spec.cr:1963`, `spec/amber/server/request_loop_spec.cr:2004`, `spec/amber/server/rfc_9112_spec.cr:611`).
- **Header section limit (16,384 bytes):** `HTTP::MAX_HEADERS_SIZE` caps the full request header section at `16384` bytes, counting each field line with its line ending and excluding the final blank line. A `16384`-byte header section passes, and `16385` bytes is refused with `431 Request Header Fields Too Large` and closes the connection (`spec/amber/server/request_loop_spec.cr:2134`, `spec/amber/server/request_loop_spec.cr:2143`, `spec/amber/server/rfc_9112_spec.cr:612`).
- **Body size limits (`params`):** Amber enforces body limits in `Amber::Configuration::ParamsConfig` when reading forms, multipart uploads, and structured documents (JSON, CBOR, COSE). The defaults are `max_form_body_bytes` = `8,388,608` (8 MiB), `max_multipart_body_bytes` = `134,217,728` (128 MiB), `max_file_bytes` = `67,108,864` (64 MiB), and `max_document_body_bytes` = `8,388,608` (8 MiB) (`spec/amber/configuration/params_config_spec.cr:7`). Exceeding any of them raises `Amber::Exceptions::ParameterLimitExceeded`, which answers `400 Bad Request` — Amber's HTTP/1.1 layer does not return `413 Payload Too Large` (`spec/amber/router/parsers/param_budget_spec.cr:324`, `spec/amber/router/parsers/param_budget_spec.cr:349`, `spec/amber/router/parsers/param_budget_spec.cr:362`, `spec/amber/pipes/parameter_limits_request_spec.cr:173`, `spec/amber/pipes/parameter_limits_request_spec.cr:359`).
- **Compressed request bodies:** By default `params.accepts_encoded_request_bodies` is `false` (`spec/amber/configuration/params_config_spec.cr:23`). Any request with a `Content-Encoding` other than `identity` is answered with `415 Unsupported Media Type` before routing (`spec/amber/pipes/pipeline_content_encoding_spec.cr:97`, `spec/amber/pipes/pipeline_content_encoding_spec.cr:108`).

## Timeouts, Keep-Alive, and Connection Limits

```crystal
require "amber"

Amber::Server.configure do |settings|
  server_config = settings.server
  server_config.listen_backlog = 4_096_u16
  server_config.max_connections = 3_000_u32
  server_config.keep_alive_timeout_seconds = 150
  server_config.keep_alive_timeout_under_pressure_seconds = 5
  server_config.request_head_timeout_seconds = 10
  server_config.request_body_timeout_seconds = 30
  server_config.write_timeout_seconds = 30
end
```

The same keys work in `config/environments/<env>.yml` under `server:` or through `AMBER_SERVER_*` environment variables (such as `AMBER_SERVER_MAX_CONNECTIONS` and `AMBER_SERVER_KEEP_ALIVE_TIMEOUT_SECONDS`):

```yaml
server:
  listen_backlog: 4096
  max_connections: 3000
  keep_alive_timeout_seconds: 150
  keep_alive_timeout_under_pressure_seconds: 5
  request_head_timeout_seconds: 10
  request_body_timeout_seconds: 30
  write_timeout_seconds: 30
```

- **`server.keep_alive_timeout_seconds` (default `150`, `0` disables):** Seconds an idle HTTP/1.1 keep-alive connection waits for the first byte of its next request before closing, and also how long a brand-new connection may sit idle when `request_head_timeout_seconds` is `0` (`spec/amber/server/build_http_server_spec.cr:78`, `spec/amber/server/build_http_server_spec.cr:156`, `spec/amber/server/build_http_server_spec.cr:173`). Keep this higher than your reverse proxy's upstream idle timeout so the proxy closes idle sockets first. A negative value raises `Amber::Exceptions::ConfigurationError` (`spec/amber/configuration/server_config_spec.cr:406`).
- **`server.keep_alive_timeout_under_pressure_seconds` (default `0`, off):** Shorter idle keep-alive timeout used once open connections reach 90% of `server.max_connections`, freeing idle slots for waiting clients (`spec/amber/server/connection_limit_spec.cr:449`, `spec/amber/server/connection_limit_spec.cr:506`, `spec/amber/server/connection_limit_spec.cr:1020`). Setting it above `0` without `server.max_connections` raises `Amber::Exceptions::ConfigurationError` (`spec/amber/configuration/server_config_spec.cr:395`).
- **`server.request_head_timeout_seconds` (default `0`, off; apps from `amber new` set `10`):** Wall-clock seconds allowed for a request head to arrive completely, from accept for the first request and from the first byte for later keep-alive requests (`spec/amber/server/connection_limit_spec.cr:546`, `spec/amber/server/connection_limit_spec.cr:567`).
- **`server.request_body_timeout_seconds` (default `0`, off; apps from `amber new` set `30`):** Wall-clock seconds allowed for a request body to arrive after its head. When the deadline fires during a read, Amber closes the connection and raises instead of handing the app a truncated body (`spec/amber/server/connection_limit_spec.cr:803`, `spec/amber/server/connection_limit_spec.cr:825`).
- **`server.write_timeout_seconds` (default `0`, off; apps from `amber new` set `30`):** Progress deadline for sending a response. It starts on the first write and extends by `write_timeout_seconds` every time the client accepts 64 KiB, so steady large downloads finish while stalled readers are closed (`spec/amber/server/connection_limit_spec.cr:720`, `spec/amber/server/connection_limit_spec.cr:738`, `spec/amber/server/connection_limit_spec.cr:1177`, `spec/amber/server/connection_limit_spec.cr:1194`).
- **`server.max_connections` (default `0`, unlimited; range `0..2147483647`) and `server.listen_backlog` (default `4096`; range `1..65535`):** At `max_connections`, Amber stops accepting and lets new connections wait in the kernel listen backlog until an open connection closes (`spec/amber/server/connection_limit_spec.cr:338`, `spec/amber/server/listen_backlog_spec.cr:29`, `spec/amber/configuration/server_config_spec.cr:238`, `spec/amber/configuration/server_config_spec.cr:333`).
- **Keep-alive persistence:** HTTP/1.1 connections stay open by default unless `Connection: close` is sent or the handler leaves request body bytes unread (`spec/amber/server/rfc_9112_spec.cr:583`, `spec/amber/server/request_loop_spec.cr:522`). HTTP/1.0 connections close after each response unless the request asks for `Connection: keep-alive` and the response has a known length (`spec/amber/server/rfc_9112_spec.cr:618`, `spec/amber/server/rfc_9112_spec.cr:668`, `spec/amber/server/rfc_9112_spec.cr:682`, `spec/amber/server/rfc_9112_spec.cr:705`). Connections upgraded to a WebSocket have no keep-alive deadline (`spec/amber/server/build_http_server_spec.cr:271`).

## What the Server Refuses

```crystal
require "amber"

class PingHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    context.response.print("pong")
  end
end

server = Amber::Server::BuildHTTPServer.new(PingHandler.new, Amber::Configuration::ServerConfig.new).perform
address = server.bind_tcp("127.0.0.1", 0)
spawn { server.listen }
Fiber.yield

begin
  TCPSocket.open("127.0.0.1", address.port) do |socket|
    socket << "POST / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: gzip\r\n\r\n"
    socket.flush
    # The server answers "HTTP/1.1 501 Not Implemented" and closes the socket.
    status_line = socket.gets
    _ = status_line
  end
ensure
  server.close
end
```

Every HTTP/1.1 framing, syntax, and head-size refusal happens before your routes run, includes `Connection: close`, and ends the TCP connection so no pipelined bytes are misread (`spec/amber/server/rfc_9112_spec.cr:607`). `ParamsConfig` body limits trigger during parameter or schema parsing (`spec/amber/pipes/parameter_limits_request_spec.cr:173`, `spec/amber/pipes/parameter_limits_request_spec.cr:359`).

| Refused input | Status | Proof |
|---|---|---|
| Malformed request line, non-token method, control bytes in target, or unsupported HTTP version | `400 Bad Request` | `spec/amber/server/rfc_9112_spec.cr:32` |
| Missing `Host` on HTTP/1.1, or repeated or invalid `Host` | `400 Bad Request` | `spec/amber/server/rfc_9112_spec.cr:50`, `spec/amber/server/rfc_9112_spec.cr:66` |
| Non-token header field name (including space before `:`) or obsolete line folding (`obs-fold`) | `400 Bad Request` | `spec/amber/server/rfc_9112_spec.cr:2359`, `spec/amber/server/rfc_9112_spec.cr:2384` |
| Invalid, negative, conflicting, or comma-separated `Content-Length` | `400 Bad Request` | `spec/amber/server/rfc_9112_spec.cr:576` |
| Both `Content-Length` and `Transfer-Encoding: chunked` on the same request | `400 Bad Request` | `spec/amber/server/rfc_9112_spec.cr:608`, `spec/amber/server/rfc_9112_spec.cr:2419` |
| Any `Transfer-Encoding` header on an HTTP/1.0 request | `400 Bad Request` | `spec/amber/server/rfc_9112_spec.cr:2440` |
| WebSocket upgrade request that declares a body | `400 Bad Request` | `spec/amber/server/connection_limit_spec.cr:659` |
| Request body or parameter limit exceeded (`Amber::Configuration::ParamsConfig`; no `413` is sent) | `400 Bad Request` | `spec/amber/pipes/parameter_limits_request_spec.cr:173`, `spec/amber/pipes/parameter_limits_request_spec.cr:359` |
| Request line longer than 8,192 bytes before LF (CR counted) | `414 URI Too Long` | `spec/amber/server/request_loop_spec.cr:2004`, `spec/amber/server/rfc_9112_spec.cr:611` |
| Compressed request body (`Content-Encoding` other than `identity`) when `params.accepts_encoded_request_bodies` is `false` | `415 Unsupported Media Type` | `spec/amber/pipes/pipeline_content_encoding_spec.cr:97` |
| `Expect` header other than `100-continue` on HTTP/1.1 | `417 Expectation Failed` | `spec/amber/server/head_response_spec.cr:208` |
| Request header section larger than 16,384 bytes | `431 Request Header Fields Too Large` | `spec/amber/server/request_loop_spec.cr:2143`, `spec/amber/server/rfc_9112_spec.cr:612` |
| `Transfer-Encoding` value other than a single `chunked` coding | `501 Not Implemented` | `spec/amber/server/rfc_9112_spec.cr:613`, `spec/amber/server/rfc_9112_spec.cr:2414` |

### Transfer-Encoding Rules

Amber accepts `Transfer-Encoding: chunked` in any letter case (outer spaces and tabs ignored) on HTTP/1.1 and keeps the connection reusable once the handler reads the body through the final chunk and trailers (`spec/amber/server/rfc_9112_spec.cr:2399`).

Any other `Transfer-Encoding` value on HTTP/1.1 — including `gzip`, `identity`, `gzip, chunked`, `chunked;x=1`, or an empty value — is refused with `501 Not Implemented` and closes the connection (`spec/amber/server/rfc_9112_spec.cr:2414`). Duplicate `Transfer-Encoding: chunked` headers are likewise refused (`400` or `501`) and close the connection (`spec/amber/server/unread_request_body_spec.cr:313`).

Sending `Transfer-Encoding` alongside `Content-Length`, or sending `Transfer-Encoding` on an HTTP/1.0 request, is refused with `400 Bad Request` and closes the connection (`spec/amber/server/rfc_9112_spec.cr:2419`, `spec/amber/server/rfc_9112_spec.cr:2440`).

Inside a chunked body, chunk-size lines, chunk data, and trailers require `\r\n` line endings; a bare `\n` or an invalid chunk-size line raises `IO::Error` when the handler reads the body and closes the connection (`spec/amber/server/chunked_framing_bare_lf_spec.cr:117`, `spec/amber/server/chunked_framing_bare_lf_spec.cr:144`, `spec/amber/server/request_body_read_failure_spec.cr:315`). An oversized trailer (more than `16,384` bytes) raises `IO::Error` (`spec/amber/server/request_body_read_failure_spec.cr:451`), and a trailer value with a control character raises `ArgumentError` on Crystal `>= 1.22.3` (or `IO::Error` on earlier compilers) and closes the connection (`spec/amber/server/request_body_read_failure_spec.cr:484`).
