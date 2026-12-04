# Amber 2.0.0-beta.18

Amber 2.0.0-beta.18 lets one server process stay up on the smallest droplet
(1 vCPU, 512 MB) with TLS on. A connection limit keeps memory bounded, and
four wall-clock deadlines stop slow or idle clients from holding the
connections.

The release also brings:
- HTTP/2 next to HTTP/1.1, on by default, and an HTTP/2 client,
  `Amber::HTTP2::Client`.
- Typed CBOR (`Amber::Schema::CBOR::Serializable`), a COSE object API, and
  COSE sealing in data-independent timing.
- Mica and Beryl as shard dependencies.
- A route audit and a glob-routing fix.
- Leaner request handling: JSON bodies are read without a 64 KiB buffer, and
  a JSON request allocates 527 bytes less than in Round 27.

This release ships with Beryl 0.2.6 and Mica 0.4.0, which Amber pins in
`shard.lock`. The current Amber CLI is 2.0.21, which still generates apps
pinned to 2.0.0-beta.17. The CLI release that pins this beta follows, with
crystal-mysql 0.20.0 for MySQL apps. Once it ships, generated apps will
write the tuned connection settings below. Until then, move an app to this
beta by hand (see Upgrading).

## Connection limits and deadlines

Each key in this table defaults to 0, so an app that sets none of them keeps
its connection handling. Each key has an `AMBER_SERVER_*` variable and is
checked again at start.

| Key | What it bounds | `amber new` will write |
|---|---|---|
| `server.max_connections` | Connections one process holds open. At the limit the server stops accepting, and clients wait in the listen backlog. | 3000 |
| `server.request_head_timeout_seconds` | Each whole request head: from accept for the first request (TLS handshake included), from the first byte of a later one | 10 |
| `server.request_body_timeout_seconds` | Each whole request body, from the end of its head | 30 |
| `server.write_timeout_seconds` | Response progress: extended each time the client accepts another 64 KiB, so downloads and streams that keep moving continue | 30 |
| `server.keep_alive_timeout_seconds` | The wait for the next request's first byte | 60 |

How the limit and deadlines are enforced:
- One reaper fiber per server runs about every 250 ms. It shuts down each
  connection past its deadline with shutdown(2), without flushing, in a
  fiber of its own, and logs it once at debug.
- The deadlines hold over HTTP and HTTPS alike, however the IO underneath
  reads.
- The app's own work on a request has no deadline. A WebSocket or HTTP/2
  connection has none from these settings either.
- With a limit set, the server raises its soft open-file limit to fit, or
  lowers the limit to fit with one warning.
- At start, the server logs its limit, backlog and deadlines.

Behavior to know:
- **A body read that the body deadline ends raises
  `HTTP::Server::ClientError` in the app.** This holds over plain HTTP and
  TLS, so an action never takes a truncated body for the whole one.
  `Amber::Pipe::Error` and the schema body parsers (JSON, forms, CBOR, COSE,
  registered parsers) let that error through, and the server ends the
  connection quietly, with no 400 or 500 logged.
- **Start reading the body within the body deadline.** A body first read
  after the deadline is refused, and the request is dropped with no
  response, even when every byte has arrived. A `before_action` that waits
  longer than `request_body_timeout_seconds` before the action reads
  `params` has that effect.
- **A WebSocket upgrade request that has a body is answered 400 and
  closed**, whenever any deadline is set. That covers chunked bodies and a
  `Content-Length` above 0, sent once or repeated. RFC 6455's handshake is
  a GET without a body.

Related settings, each new in this release, with its default:
- `server.listen_backlog`: 4,096 (Crystal's own is 128). Every listener
  uses it: TCP, TLS and UNIX socket.
- `server.ssl.cipher_suites`: `TLS_AES_128_GCM_SHA256`,
  `TLS_CHACHA20_POLY1305_SHA256`, `TLS_AES_256_GCM_SHA384`, in that order.
- `server.ssl.key_exchange_groups`: `x25519`, `secp256r1`, in that order.
- `server.ssl.session_ticket_count`: 1.
- `server.gc_free_space_divisor`: 0, which keeps the collector's own value.
- `server.http2.enabled` and `server.http2.h2c`: both true (see HTTP/2).

The values the next `amber new` will write come from Round 28 AC1:
- an idle TLS connection on Beryl costs about 61 KiB;
- a 512 MB droplet held about 3,900 to 4,300 of them;
- a server holding 4,500 was killed for running out of memory.

## HTTP/2

The server speaks HTTP/2 (RFC 9113) next to HTTP/1.1 on the same listeners,
and it is on by default:
- Over TLS, the listener offers `h2` and `http/1.1` in ALPN.
- A plaintext or UNIX-socket connection that opens with the HTTP/2 preface is
  served as prior-knowledge h2c.

`Amber::Server` starts an `Amber::HTTP2::DualProtocolServer`, and every
HTTP/2 request reaches the pipeline as an ordinary `HTTP::Server::Context`.
Settings live in `server.http2`, with `AMBER_SERVER_HTTP2_*` overrides.
HTTP/2 connections run under that section's own timeouts (preface 10 s,
header 10 s, idle 300 s, PING 20 s, drain 30 s), not the connection
deadlines above.

To turn it off:
- `server.http2.enabled: false` turns HTTP/2 off. The TLS listener then
  offers `http/1.1` only.
- `server.http2.h2c: false` turns off h2c alone.

## HTTP/2 client

`Amber::HTTP2::Client` is shaped like `HTTP::Client` (`exec`, `get`, `post`
and the rest, block forms, `close`) and runs on the same Mica core:
- Over Beryl TLS 1.3 it offers `h2` and `http/1.1` in ALPN, and falls back
  to HTTP/1.1 on the same socket when the server picks it. `h2c: true`
  speaks prior-knowledge h2c.
- One multiplexed connection per client honors the server's
  MAX_CONCURRENT_STREAMS, with flow control both ways.
- Refused streams, and streams above a GOAWAY's last stream id, are retried
  on a new connection, only before any response headers reached the caller.
- Connect, read, idle and an optional total request timeout; PING liveness;
  a 64 MiB response limit by default (`max_response_body_bytesize`); decode
  limits; gzip, deflate and Brotli decoding.
- Over HTTP/1.1, at most 32 connections per client by default
  (`max_http1_connections`).
- Its errors are named, under `Client::Error < IO::Error`.

## CBOR and COSE

- **Typed CBOR.** `Amber::Schema::CBOR::Serializable` decodes and encodes a
  type field by field. It honors the `JSON::Field` and `JSON::Serializable`
  options the type already carries (`Strict` and `after_initialize`
  included) and refuses the rest at compile time.
- **COSE object API.** `Amber::Schema::COSE.seal_object` seals a document
  (`Hash(String, JSON::Any)`) as CBOR, and `.decrypt_object` opens one
  straight back to it.
- **COSE in data-independent timing.** Seal and open run on Beryl's
  key-direct ChaCha20-Poly1305. Plaintexts and ciphertexts kept on the stack
  are wiped after use. The wire format is unchanged: earlier messages open,
  and a parsed message serializes back to the same bytes.
- **`respond_with`** writes CBOR and COSE straight to the response, with a
  Content-Length.
- The CBOR reader builds each text string once and pools repeated map keys,
  and the encoder writes each value into one buffer. Every bound and
  rejection of the earlier reader stays.

## Mica and Beryl are shard dependencies

Amber depends on the tagged Mica 0.4.0 and Beryl 0.2.6 shards, pinned by
commit and checksum in `shard.lock`, instead of carrying copies under
`src/amber/vendor`. The namespaces `Amber::Mica` and `Amber::Beryl` are gone;
code that named them uses `Mica` and `Beryl`. An app with Amber, Grant and
asset_pipeline installs one Mica and one Beryl. An app that requires a Mica
component itself lists `mica` at Amber's exact version.

## Routing

- **Route audit.** `Amber::Router::RouteAudit::AuditRouteTable` reads the
  real route tree and reports each finding with the file and line that drew
  the route.
  - Errors: duplicate, shadowed and never-matching routes.
  - Warnings: routes it cannot prove reachable, ambiguous overlaps,
    redundant HEAD and OPTIONS routes, and parameter rules the router
    ignores.

  `amber routes --check` runs it, and exits 1 on an error or 2 when the
  audit cannot run. It ships with the next Amber CLI release; 2.0.21 does
  not have it.
- **Glob routes.** A route drawn below a glob is no longer hidden by an
  earlier route whose tail does not fit. With `get "/*h/b"` drawn before
  `get "/*h/b/a"`, a request for `/x/b/a` now finds the second route.

## Request bodies

JSON and other document bodies are read through an 8 KiB buffer on the
fiber stack, instead of a fresh 64 KiB heap buffer per request. On an M4
Mac mini, the schema-validated JSON benchmark went from 33-57 to 18-21
microseconds of server CPU per request. Limits and their errors are
unchanged.

The request path is back to Round 27's allocation (#1514). A JSON request
allocates 527 bytes less than in Round 27:
- The query-string limit scan is skipped when the query is empty.
- Accept is scanned in place.
- A body that fits the 8 KiB stack buffer becomes the result directly.
- The content-type and e-mail checks work in place.

Behavior and every parameter limit are unchanged.

## Upgrading

Use Amber CLI 2.0.21 for new apps. It writes `2.0.0-beta.17`; to move a new
or existing app to this beta:
1. Set `version: 2.0.0-beta.18` for `amber` in `shard.yml`.
2. Run `minecart update amber`.
3. Run `minecart install --frozen` from then on.

An app that uses MySQL moves to crystal-mysql 0.20.0 in the same step.
crystal-mysql 0.19.0 pins Beryl 0.2.5, and this beta requires Beryl 0.2.6,
so Minecart cannot resolve the two together; 0.20.0 requires Beryl 0.2.6.
In `shard.yml`, pin `mysql` (`github: crimson-knight/crystal-mysql`) to
`commit: df3572c7f37b58a857d78fa5779a7bf46f2f2033 # 0.20.0`, then run
`minecart update amber mysql`. Apps on PostgreSQL or SQLite need no other
change.

An app on 2.0.0-beta.17 that sets none of the new keys changes in these ways:
- **HTTP/2 is on.** Over TLS the listener offers `h2` first in ALPN, so
  browsers move to HTTP/2. A plaintext or UNIX-socket connection that opens
  with the HTTP/2 preface is served as h2c. Those connections run under
  `server.http2`'s own timeouts. To stay on HTTP/1.1, set
  `server.http2.enabled: false`; to turn off h2c alone, set
  `server.http2.h2c: false`.
- **The default ALPN list is now `h2`, then `http/1.1`.** In beta.17,
  `Amber::TLS::BerylBackend.server_context(key_file, cert_file)` and
  `bind_listener` always offered `http/1.1`. The same calls now offer `h2`
  first. Code that builds its own TLS listener with them and binds it to a
  plain `HTTP::Server` must pass `Amber::TLS::LIST_OF_HTTP1_ALPN_PROTOCOLS`
  as the ALPN list, or browsers agree on HTTP/2 with a server that cannot
  speak it. Both methods also take the new TLS settings as keyword
  arguments (`ssl_settings:`, `listen_backlog:`).
- Every listener asks for a backlog of 4,096 instead of 128. Set
  `server.listen_backlog: 128` for the old value.
- `respond_with` sends CBOR and COSE responses with a Content-Length.
- The server logs one more line at start, with its connection settings.
- `server.ssl` is validated at start. Its defaults pass.

Code that named `Amber::Mica` or `Amber::Beryl` moves to `Mica` and `Beryl`,
and requires `mica/http2`, `mica/deflate`, `mica/brotli`, `beryl/crypto` or
`beryl` as needed.

To adopt the tuned connection values before the CLI writes them, add these
under `server:` in each `config/environments/*.yml`:
- `max_connections: 3000`
- `request_head_timeout_seconds: 10`
- `request_body_timeout_seconds: 30`
- `write_timeout_seconds: 30`
- `keep_alive_timeout_seconds: 60`

## Checks at the tagged commit

<!-- FILL-AT-TAG: the merge commit's PR head, its GitHub Actions run and
CircleCI v2-dev build, then the output of
`scripts/release_checksums.sh v2.0.0-beta.18` and the shard.lock checksum. -->

```
Commit: FILL-AT-TAG (scripts/release_checksums.sh v2.0.0-beta.18)
Tree: FILL-AT-TAG
Tarball: amber-2.0.0-beta.18.tar.gz (git archive --format=tar.gz --prefix=amber-2.0.0-beta.18/ <commit>)
Tarball sha256: FILL-AT-TAG
shard.lock checksum (Minecart 2025.11.25.9 and newer): FILL-AT-TAG
```
