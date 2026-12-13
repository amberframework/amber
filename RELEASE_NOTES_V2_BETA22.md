# Amber 2.0.0-beta.22

Amber 2.0.0-beta.22 binds signed and encrypted cookies to their names, adds
a session lifetime and sign-out that ends every copy of a session, and adds
boundary contracts. HTTP handling follows RFC 9110 more closely: HEAD
responses carry no body, header names that differ by `_` and `-` stay
separate fields, the HTTP/1.1 client reads past interim 1xx responses, a
failed request body stays failed and closes its connection, and a WebSocket
handshake must be a bodyless GET. Paths with empty or dot segments match no
route, and form bodies split pairs only on `&`. Existing sessions end at
the upgrade (see "Upgrade notes"). It moves to Mica 0.10.4, Grant 0.31.3
and asset_pipeline 0.44.1; Beryl 0.2.10 and crystal-mysql 0.21.1 stay as
they were in beta.21.

The current Amber CLI is 2.0.25, which generates apps pinned to
2.0.0-beta.21. Move an app to this beta by hand (see Upgrading).

Read the entries marked "Upgrade note" before you upgrade.

## Added

- Boundary contracts. A parameter's range or size is stated once, as an
  annotation (`Amber::Contract::Range`, `Amber::Contract::Size`,
  `Amber::Contract::Unbounded`) on a method in a type that includes
  `Amber::Contract::Enforced`; the method refuses an argument outside its
  bound with `Amber::Contract::BoundaryError`, an `ArgumentError`.
  `require "amber/contract/spec"` gives `Amber::Contract.describe_boundaries`,
  which writes a type's boundary specs from its contracts, and
  `Amber::Contract.describe_schema_boundaries`, which writes an endpoint
  request schema's boundary specs from its field bounds. Decision record
  0013.

## Session handling

- Signed and encrypted cookie values are bound to their cookie name: what is
  signed (or authenticated, for encrypted values) includes the name, so a
  value set under one name is refused under any other. Decision record 0010.
- Sessions expire after the configured lifetime, `session.max_age_seconds`,
  default 1,209,600 (two weeks), counted from the session's first write or
  from sign-in (`regenerate_session!`). It is checked when the session is
  read, for cookie and adapter stores alike, and an adapter session's time to
  live on the server never runs past it, also with `session.expires: 0`.
  `AMBER_SESSION_MAX_AGE_SECONDS` sets it too. Decision record 0009.
- A session whose issue time is more than 300 seconds ahead of the server's
  clock (`SessionConfig::CLOCK_SKEW_SECONDS`, the clock difference allowed
  between servers) is read as empty, in every store.
- Sign-out ends a signed-in cookie session for every copy of its cookie:
  `session.destroy` lists the session id as revoked until the session would
  have expired, when the session was signed in with
  `regenerate_session!` (call it at sign-in; it also prevents session
  fixation). A session that never signed in, such as one holding only a
  CSRF token, is not listed, in either cookie form. With a shared adapter
  the entry also covers the 300 seconds of clock difference allowed between
  servers, on both sides of the signing-out server's clock; an adapter that
  reports its store's clock through the new `SessionAdapter#current_time`
  (default `nil`; for example Redis `TIME`) can make the entry longer by up
  to 300 more seconds, never shorter, and a store clock more than 300
  seconds off is logged as a warning. With `session.adapter: memory` (the default) the list lives
  in each process, apart from the sessions, and holds up to
  `session.max_memory_sessions` (10,000) ids. When a sign-out finds it full
  of entries that have not ended, it refuses every cookie session issued up
  to that moment: those visitors sign in again, and no signed-out copy is
  ever read again, and the server logs a warning. An app that runs more than one process uses a shared
  adapter (such as Redis), which must keep each entry for its time to live,
  for sign-outs to reach every process; the server logs a warning at startup
  otherwise.
- `server.secret_key_base` and every entry of `previous_secrets` must be at
  least 32 bytes (counted in bytes, not characters), and `session.expires`
  and `session.max_age_seconds` must be within 0 (1 for `max_age_seconds`)
  to 34,560,000 seconds. The server refuses to start otherwise, with a
  message naming the setting. `AMBER_ENCRYPTION_KEY` (or `.encryption_key`)
  must be at least 32 bytes; a shorter key is refused when an encrypted
  file is read or written.

## Changed signatures and limits

- `Amber::Pipe::Compression.new` takes `level : Int8` and
  `brotli_quality : UInt8?`, and `TextHelpers#word_wrap` takes
  `line_width : UInt16` (at most 65,535), the smallest types that hold their
  ranges. A bound crossed raises `Amber::Contract::BoundaryError`, whose
  message reads `Amber::Pipe::Compression.new: level must be in -1..9, got
  10`. Upgrade note: a literal argument keeps compiling; a variable typed
  `Int32` is converted first (`level: setting.to_i8`).
  A subclass of `Compression`, or a type that includes `TextHelpers` (every
  controller does), that defines its own `initialize` or `word_wrap` now
  states a contract (`Range`, `Size` or `Unbounded`) on each of that
  method's parameters, or it does not compile; the error names the method.
- Each WebSocket joins at most `websockets.max_channels_per_socket` channel topics (default 100, range 1 to 10,000), and each topic holds at most `websockets.max_subscribers_per_channel` sockets per server process (default 10,000, range 1 to 1,000,000). A join past either limit is refused with `{"event":"join_refused","topic":"...","reason":"too_many_channels"}` or `"reason":"channel_full"`, and the socket stays open with the channels it has. Upgrade note: an app whose sockets join more than 100 topics each, or whose topics hold more than 10,000 sockets in one process, raises the setting.
- A join now costs the same whatever the number of channels the socket already holds; checking whether a socket is subscribed to a topic no longer copies its list of topics.

## Fixed

- A response to HEAD carries no body, error pages included, and reports the
  Content-Length its GET reports (RFC 9110 section 9.3.2). The 404 page and
  the development exception page name a HEAD request as GET, so they equal
  GET's (#1844).
- Header names compare by ASCII letter case only (RFC 9110 section 5.1):
  `X_Forwarded_For` and `X-Forwarded-For` stay separate fields, and
  `Content_Length` or `Transfer_Encoding` no longer frames a request body.
  This holds for every `HTTP::Headers` in an app that requires Amber.
  Upgrade note: code that read a header by its `_` spelling while the
  client sent `-` (or the reverse) uses the spelling sent (#1843).
- A request body whose read failed stays failed: every later read raises the
  first error again, and the server closes the connection after that
  request; an upgrade handler never runs after a failed body. The
  HTTP/1.1 client body follows the same rule (#1635).
- `Amber::HTTP2::Client` over HTTP/1.1 reads past interim 1xx responses
  (other than 101) to the final response (RFC 9110 section 15.2), and
  raises `InvalidResponseError` after more than
  `HTTP1Session::MAX_INTERIM_RESPONSES` (5) of them (#1845).
- A WebSocket handshake over HTTP/1.1 that is not a GET, or that declares a
  request body, is answered `400 Bad Request` and never upgraded (RFC 6455
  section 4.2.1) (#1633).
- `Amber::Pipe::Static` answers `400 Bad Request` with
  `Cache-Control: no-store` to a GET or HEAD whose percent-decoded path holds
  a NUL byte or is not valid UTF-8 (`/app.js%00`, `/%C0%80`), in place of any
  policy an earlier handler set. Before this change `%00` raised
  `ArgumentError` from the pipe and the app answered 500, and `%C0%80` was
  redirected. `/app.js%2500` is still looked up as the file `app.js%00`
  (#1878).
- A WebSocket close frame whose code a peer may not send (RFC 6455 section 7.4: anything outside 1000 to 1003, 1007 to 1014 and 3000 to 4999), or whose body is one byte, ends the connection with close code 1002, and the socket's disconnect cleanup runs at once. A code of 5000 or more used to raise out of the connection, so the socket stayed registered and joined until the next heartbeat.
- A WebSocket frame that breaks the protocol (a fragmented ping, pong or close, or a data frame inside another message) now runs the socket's disconnect cleanup when the server closes the connection with 1002, rather than at the next heartbeat.
- An `OPTIONS` request now answers from the router and never runs another
  method's action. The `OPTIONS` route that a `get`, `post`, `put`, `patch`
  or `delete` line draws beside its own answers `204 No Content` with an
  `Allow` header listing every method drawn for the path; a CORS pipe in the
  pipeline adds its headers as before. Before this change it ran the action
  the line named, with that action's filters. A route drawn with `options`
  still runs its own action. `Allow` leaves out a method whose routes on the
  path sit in a `constraint` block that rejects the request. Upgrade note: an
  app that answered `OPTIONS` through a `post` (or other verb) line, for
  example CORS headers added in a controller `before_action`, now plugs
  `Amber::Pipe::CORS` into the valve, or draws an `options` route for the
  path before that line.

## Changes in behavior and dependencies

- **Mica 0.10.4, Grant 0.31.3 and asset_pipeline 0.44.1.** Mica 0.10.4 lets
  `crystal docs` build again for every program that requires `mica/hpack`
  and adds two HTTP/2 core methods for WebSocket servers. Grant 0.31.3 and
  asset_pipeline 0.44.1 change only their Mica pin. Upgrade note: an app
  that lists `mica` moves it to 0.10.4, an app that lists `grant` moves it
  to 0.31.3, and an app on asset_pipeline moves it to 0.44.1.
- Specs hold the router, the multipart parser and a whole request through
  the pipeline to ceilings of bytes allocated per call (#1695), and
  `docs/rfc-map.md` maps each HTTP feature to the RFC sections it
  implements and the specs that check it (#1851).

- **A path with an empty or dot segment no longer matches a route without
  one.** `//admin`, `/admin//`, `/./admin`, `/admin/x/..` and their
  `%2E` spellings used to reach the `/admin` routes, and a glob captured
  `a//b` as `a/b`. They now answer 404. A path ending in a response
  extension gets the same rule once the extension is cut off, and
  `/admin/.json` no longer answers as `/admin`. One trailing slash
  (`/admin/`) still matches as before. Upgrade note:
  a link or client that sends doubled slashes gets 404; fix the link, or
  redirect those paths in a pipe placed before the router. Decision record:
  `docs/decisions/0012-paths-with-empty-or-dot-segments-match-no-route.md`.

- **Form bodies and query strings split pairs only on `&`** (WHATWG URL
  Standard, `application/x-www-form-urlencoded`, section 5.1). `;` used to
  separate pairs too, so `a=1;b=2` read as two parameters. It is now one pair,
  `a` = `1;b=2`; an empty pair (`a=1&&b=2`) is still skipped. Upgrade note:
  a client or link that separates parameters with `;` must use `&`; until
  it does, read the combined value and split it in the action. Browsers
  and `HTTP::Params.encode` already use `&`.

## Upgrade notes

- Existing sessions end at the upgrade, and users sign in again. Signed
  and encrypted cookie values written by 2.0.0-beta.21 and earlier carry no
  cookie name, and they are no longer read: such a session cookie reads as
  no session (it adds nothing to the revoked session list), and any other
  signed or encrypted cookie the app set before upgrading reads as missing
  until the app sets it again. An app with `session.store: adapter` on a
  persistent store (Redis) may clear its existing session keys at the
  upgrade: no cookie reaches them anymore, and under beta.21 an entry
  written with `session.expires: 0` had no time to live.
- A `previous_secrets` entry shorter than 32 bytes stops the server: remove
  it, or replace it with the full secret it stood for.
- Encrypted files written with a key shorter than 32 bytes cannot be read
  after the upgrade: before upgrading, decrypt them with the old key and
  write them again with a key of 32 bytes or more (`openssl rand -hex 32`).

## Upgrading

An app already on beta.21 changes `amber`, and `grant`, `mica` and
`asset_pipeline` if it lists them:

1. In `shard.yml`, replace `amber`'s `commit:` or `version:` line with
   `version: 2.0.0-beta.22`. Remove the `commit:` line: when both are
   present, Minecart uses the commit and the app stays on the old release.
2. If the app lists `grant`, move it (`github: crimson-knight/grant`) to
   `commit: 10e5c8157d77790ec0f3c87bbfb1fc305b233878 # v0.31.3`.
3. If the app lists `mica` or `beryl` itself, set them to Amber's exact
   versions, `0.10.4` and `0.2.10`.
4. If the app lists `asset_pipeline` (`github: amberframework/asset_pipeline`;
   apps from Amber CLI 2.0.25 do, at 0.42.1), move it to
   `commit: 7f4e2659ed8a1a75aed34e56b2f7b2c7b18f220b # v0.44.1`. asset_pipeline 0.42.1 requires Mica
   0.10.3, so it cannot resolve with this beta.
5. Run `minecart update amber grant asset_pipeline`, adding `mica` if the
   app lists it.
6. Check that `shard.lock` lists `amber` at `2.0.0-beta.22`.
7. Run `minecart install --frozen` from then on.

**Shard pins.** `shard.lock` records:
- `beryl` 0.2.10, `sha256-v2:f7edf663b1b7dc537e60662ff7aa039b1186d636ae974696dd90523a435b11ad`
- `mica` 0.10.4, `sha256-v2:a922131864a4d31cd6f53b95ece069729b8eef804b93838a55859c7911222409`
- `grant` 0.31.3 at `10e5c815`, `sha256-v2:b4909f9b3d34c3c164406468ed6ef4239de5e5a207e50b1533fb63ef9c9fe9c5`
- `asset_pipeline` 0.44.1, `sha256-v2:a6c295be76d18a5e7f47db9938b41c2f387b6d29edafeffc6f1a0e62720da2ee`

[Mica 0.10.4](https://github.com/amberframework/mica/releases/tag/v0.10.4):
commit `90b9e0bcdfc4eb0fb30150ad1ae925ea7f2228da`, source tarball sha256
`0b75b0dd828aa75ad1bdd8d6b2d485cda63c8bd0f73fe03f15ca7e0b5c125318`.
[Grant 0.31.3](https://github.com/crimson-knight/grant/releases/tag/v0.31.3)
changes only its Mica pin: commit `10e5c8157d77790ec0f3c87bbfb1fc305b233878`, source tarball sha256
`cacd668c199cdd93a7cad9b7f6f4ac2d08b78a15fe931765c0a2ad3a9d9e4cc4`.
[asset_pipeline 0.44.1](https://github.com/amberframework/asset_pipeline/releases/tag/v0.44.1)
changes only its Mica pin: commit `7f4e2659ed8a1a75aed34e56b2f7b2c7b18f220b`, source tarball sha256
`7a986ccf6d70cd94ce4478cc94d3485206b66c13a977d38385e66e2a46e05501`.

## Checks at the tagged commit

<!-- FILL-AT-TAG: the merge commit's PR head and its GitHub Actions run, then
the output of `scripts/release_checksums.sh v2.0.0-beta.22` and the
shard.lock checksum. -->

```
Commit: FILL-AT-TAG (scripts/release_checksums.sh v2.0.0-beta.22)
Tree: FILL-AT-TAG
Tarball: amber-2.0.0-beta.22.tar.gz (git archive --format=tar.gz --prefix=amber-2.0.0-beta.22/ <commit>)
Tarball sha256: FILL-AT-TAG
shard.lock checksum (Minecart 2025.11.25.9 and newer): FILL-AT-TAG
```
