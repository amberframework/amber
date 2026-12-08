# Amber 2.0.0-beta.19

**HTTP method matching is now case-sensitive.** A request whose method is
not written in uppercase ASCII letters matches no route and gets 404. A
browser `fetch()` call with `method: "patch"` sends `patch` as written, so it
used to reach a `patch` route and now gets 404. Send `PATCH`, and every other
method, in uppercase (see "Upgrade notes", item 1).

Amber 2.0.0-beta.19 is a security release. It carries eleven security
fixes, reported by Renich Bon Ciric (@renich), each with the upgrade note
an application may need. The release also brings:
- `api_version` blocks with the header or media-type strategy that reach
  every version on a shared path (#1557).
- `Amber::Jobs` fixes for custom adapters, job registration, envelopes, dead
  letters, YAML settings and backoff (#1565).
- `respond_with` content negotiation as RFC 9110 describes it, with all six
  formats (#1560).
- Fixes to the String and Number extensions, `highlight`, `FileEncryptor`
  and the amber-lsp rule pack (#1571), contributed by Renich Bon Ciric
  (@renich).
- WebSockets over HTTP/2, and HTTP/2 requests and tunnels that cost about
  what HTTP/1.1 costs.
- Mica 0.10.1 and Beryl 0.2.9. Grant 0.31.0 is the Grant release that pairs
  with this beta, and crystal-mysql 0.21.0 the MySQL driver release.

The current Amber CLI is 2.0.21, which still generates apps pinned to
2.0.0-beta.17. Move an app to this beta by hand (see Upgrading).

## Security

Eleven fixes. Reported by Renich Bon Ciric (@renich).

- **Routing and CSRF:** HTTP method names are case-sensitive, as RFC 9110 defines them. The CSRF pipe requires a token for every method except `GET`, `HEAD`, `OPTIONS`, `TRACE` and `CONNECT`, and decides by the method on the request line.
- **WebSockets:** a connection `on_connect` refuses is closed and never registered. The handshake's `Origin` is checked before the upgrade. Connection recovery happens after authorization and only for the session that owned the connection. A refused channel join leaves the socket unsubscribed. A connection is closed when the session it was opened with ends.
- **Markdown safe mode:** link and image destinations pass an allowlist of schemes, attribute values stay inside their quotes, and numeric character references follow CommonMark.
- **Sessions and cookies:** destroying a session always replaces the visitor's cookie, a server-side session gets a new id when destroyed, `regenerate_session!` always rotates the id, and cookies set in an action are always sent.
- **Schema:** each declared field is read only from its declared source (path, query, header, cookie or body).
- **Mailer:** addresses, header names and values, and attachment names are validated before anything is sent; quoted-printable bodies are encoded; SMTP replies are read within size and time bounds.
- **CORS:** the pipe follows the Fetch CORS protocol: every requested header must be allowed, credentials go only to listed origins, and a refusal keeps the response's security headers.
- **Signed messages:** `MessageVerifier` accepts a message only in the exact shape it generates.
- **Error pages:** an error page starts from an empty body, carries none of the failed action's caching headers or cookies, and is sent with `Cache-Control: no-store`.
- **Parameters:** `params.max_nesting_depth` holds for every key shape.
- **Settings:** an application name with YAML punctuation stays one value.

## Upgrade notes

Each entry says what changed and what an application does about it.

**1. HTTP method names are case-sensitive.** A request whose method is not written in uppercase ASCII letters matches no route and is answered 404. A browser `fetch()` call with `method: "patch"` sends `patch` as written (browsers uppercase only `get`, `post`, `put`, `delete`, `head` and `options`), so it used to reach a `patch` route and is now answered 404.
- Send `PATCH`, and every other method, in uppercase. Search client code, API clients and tests for lowercase method strings.
- The `_method` parameter and the `X-HTTP-Method-Override` header on a POST are still read without regard to case.

**2. The CSRF pipe checks every method except five.** `GET`, `HEAD`, `OPTIONS`, `TRACE` and `CONNECT` pass without a token; every other method needs one, custom methods such as `PURGE` included. The decision uses the method on the request line, so a POST with `_method=GET` needs its token.
- A client that sends a custom method through the CSRF pipe sends the token (`X-CSRF-TOKEN` header or `_csrf` parameter).
- `Amber::Pipe::CSRF::CHECK_METHODS` is deprecated.
- `get?`, `post?`, `put?`, `patch?`, `delete?` and `head?` on a controller are now true for the request's method (they were always false). Review code that calls them: a branch that never ran now runs.

**3. CORS.**
- A `Regex` in `origins:` must match the whole origin. `/app\.example/` no longer allows `https://app.example`; write `/https:\/\/app\.example/`.
- `credentials: true` with `"*"` or `"null"` among the origins (the default origins included) raises `ArgumentError` at boot. List the origins that may send credentials.
- Under `"*"`, `Access-Control-Allow-Origin` is `*`, not the request's origin.
- A preflight passes only when every header it names is allowed. `GET`, `HEAD` and `POST` preflights pass without being listed in `methods:`.
- An `OPTIONS` request with `Origin` and no `Access-Control-Request-Method` reaches the application. Responses through a pipe with listed origins carry `Vary: Origin`. A refusal's 403 keeps the response's other headers.
- `X-Origin` is no longer read as the request's origin. `Amber::Pipe::Origin#request_origin`, `Amber::Pipe::Preflight.process` and `Amber::Pipe::Headers::X_ORIGIN` are removed; `Origin#of(request)` returns the origin.
- `CORS#initialize` is protected and takes keyword arguments; `CORS.new` keeps its positional order, and a subclass that calls `super` passes keywords. `origins=` and `credentials=` raise `ArgumentError` for a combination the constructor refuses.

**4. WebSockets.**
- **Origin check.** A handshake whose `Origin` is not the application's own is answered 403. List other origins under `websockets.allowed_origins`. Behind a proxy that rewrites `Host`, list the public origin or pass `Host` through. A handshake with no `Origin` is accepted unless `websockets.origin_required` is true.
- **Refused connections** receive close code 1008 and get no `on_disconnect`. A refused channel join sends the client a `join_refused` event; `Channel#subscribe_to_channel` returns `Bool`.
- **Recovery identity.** Connection recovery is bound to the session by default: only the session that owned a connection recovers it, and a connection whose handshake carried no session is not recoverable. Override `recovery_identity` to bind recovery to something else. `ClientSockets.recover_connection(connection_id, recovery_identity)` needs the identity. `on_connect` sees a new `connection_id`; the earlier id is taken after a successful recovery.
- **Connections end with their session.** A connection opened with a session is closed with code 1008 when that session is destroyed (`session.destroy`) or given a new id (`regenerate_session!`). The client connects again. A page that holds a socket through sign-in or sign-out reconnects on a 1008 close. How soon it happens:
  - in the server process that handled the sign-out: at once, without the sign-out response waiting on any socket;
  - in other processes that share a server-side session store (`store: adapter`): at the connection's next message or heartbeat, so within `websockets.heartbeat_interval_seconds` (new, default 30, range 1 to 30; the constant `ClientSocket::BEAT_INTERVAL` is removed);
  - in other processes that share a pub/sub adapter: when the announcement arrives;
  - **in other processes with cookie sessions and no shared pub/sub adapter: not until the connection disconnects on its own.** A cookie session lives in the cookie, so one process cannot know that another ended it. An application that runs several processes and needs sign-out to close every connection at once uses a server-side session store or a shared pub/sub adapter.
- A connection opened with a session asks the session store whether the session still exists before each incoming message and at each heartbeat (one store read per message with a server-side store). A session with no data left counts as ended. A custom session store defines `id_from_request : String?` (the session id the request's cookie carried); without it the store's connections are never recoverable and are not closed at sign-out. One that keeps sessions on the server also defines `id_from_request_live? : Bool`.

**5. Sessions and cookies.**
- `session.destroy`, `session.clear` and every other change to a cookie session send a `Set-Cookie`. Before, a destroyed cookie session sent nothing and the visitor stayed signed in.
- `session[:key] = nil` deletes the key.
- Destroying a server-side session gives the visitor a new session id. `regenerate_session!` rotates the id even when the action has not read the session yet; call it at sign-in. A custom session store defines `regenerate_id : String` (`regenerate_session!` raises `NotImplementedError` without it).
- A cookie set or deleted in an action is sent whether or not the session changed, also on a pipeline with no `Amber::Pipe::Session`, once per response. `Cookies::Store#write` empties the waiting cookies.
- `SessionHash#changed` is deprecated in favor of `#changed?`.
- A cookie session lives in the cookie: a copy of an old cookie reads as it did until it expires. Applications that need sign-out to end every copy use a server-side store.

**6. Schema source rules.** Each declared field is read from its declared source and nowhere else. A closed schema (`additional_properties false`) answers 422 when the body repeats a Path, Query, Header or Cookie field by name (for example `PUT /pets/1` with `{"id": 1}`); an open schema leaves the body key out.
- Clients stop repeating such fields in the body.

**7. Mailer.**
- An address, subject, header or attachment name with a line break or NUL, an empty or malformed address, and a custom header name that is not a header name raise `Amber::Mailer::InvalidEmailError` from `Email#to_mime`; `SMTPAdapter#deliver` returns a failed result with nothing sent. `Mailer::Base#deliver` refuses such an email for every adapter, and `MemoryAdapter` does not store it, so a test suite on the memory adapter sees the refusal too. An email with no recipients is refused.
- One string holding several addresses (`"a@x.com, b@x.com"`) is refused: pass one address per entry.
- New `connect_timeout` (30 seconds), `read_timeout` and `write_timeout` (5 minutes each): a stalled server fails the delivery.
- Quoted-printable bodies are encoded on the wire; a mail client shows the same text.

**8. Markdown safe mode.** Link and image destinations keep relative URLs and the schemes `http`, `https`, `mailto`, `tel` and `ftp`, plus `data:` URLs holding a PNG, GIF, JPEG or WebP image. Other schemes (`irc:`, `sms:`, application schemes) are dropped. A numeric character reference with no `;` or with too many digits stays literal text. `Amber::Markdown::Rule::UNSAFE_PROTOCOL` and `UNSAFE_DATA_PROTOCOL` are removed; `SAFE_URL_SCHEMES` lists the schemes kept.

**9. Error pages are uncached.** Every error page is sent with `Cache-Control: no-store` and carries none of the failed action's caching headers, content headers or cookies, those set or deleted through `cookies` included.

**10. Smaller changes.**
- `Amber::Support::MessageVerifier#verify` and `#verify_raw` raise `Amber::Exceptions::InvalidSignature` for a message with no separator (it was `IndexError`); code that rescued `IndexError` rescues `InvalidSignature`. Messages the verifier generated are unaffected.
- A parameter key with dots and an unmatched bracket is held to `params.max_nesting_depth`; a key made only of brackets is read as a plain key.
- An application `name` with `: `, `#`, quotes or a line break loads as one value.

## Fixes

### `api_version` on a shared path reaches every version (#1557, #1582)

Each `api_version` block with `strategy: :header` or `:media_type` draws the
same path inside a constraint block. The router answered 404 as soon as the
first-drawn route's constraint refused a request, so every version after
the first was unreachable.
- A refused request now falls through to the routes drawn after it on the
  same path (same verb, same path as written), in drawn order. The first
  route whose constraint accepts it, or that has no constraint, answers.
  When none does, the answer is 404, as before.
- A route on another path is never tried. A route with no constraint, or
  the only route on its path, is matched exactly as before.
- The route audit no longer reports the second version on a shared path as
  a duplicate.
- **Still open:** a path that ends in a response extension (`/export.json`)
  does not fall through yet. The route audit reports the later versions
  there as `Duplicate` errors, and the routing guide states the limit.

`Constraints::Accept`:
- `Constraints::Accept.new("application/json")` compiles. Without a
  version, the constraint matches the media type, `type/*` for its type and
  `*/*` (what `curl` sends), and not a suffixed type such as
  `application/ld+json`.
- The constraint reads each comma-separated entry of the `Accept` header in
  place, ignoring case. An entry matches when it names the whole expected
  media type or, with a version, that type followed by a `+suffix`. An
  entry with `q=0` never matches.
- **Behavior change for versioned media types:** the versioned constraint
  now matches the whole media type. `v1` no longer matches
  `application/vnd.myapp.v10+json`, and
  `application/vnd.myapp.v1.compact+json` no longer reaches v1. A versioned
  constraint never matches `*/*` or `application/*`: the client names the
  version it wants.

### `Amber::Jobs` (#1565, #1583, #1589)

**Custom `QueueAdapter`s must implement `promote_due_jobs`.** Delayed jobs
(`enqueue(delay:)`) and retries now reach the adapter through `schedule`,
and `Scheduler#tick` calls `promote_due_jobs` to move due jobs into their
queues. The method is abstract, so the compiler reports an adapter that
lacks it. An adapter whose `dequeue` already returns due scheduled jobs
implements it as an empty method. `docs/guides/background-jobs.md` shows a
Redis implementation.

The other changes:
- `QueueAdapter` gives `mark_dead(id, error)` a default that calls
  `mark_failed`, so a custom adapter without it compiles with `Worker`.
- The worker hands the adapter the envelope it ran, with its attempts and
  error, through two new methods: `record_completed_job(envelope)` and
  `record_dead_job(envelope, error)`. By default they forward to
  `mark_completed(id)` and `mark_dead(id, error)`, so an existing override
  of those still receives the id string.
- `MemoryQueueAdapter` keeps each job's attempts, status and last error. A
  job that cannot be deserialized goes only to the dead set, and a dead job
  is recorded once.
- A job class declared inside a module is registered under its fully
  qualified name, the name its envelope records, so it deserializes.
- `Amber::Jobs.configuration` is built from the `jobs:` YAML section and
  its `AMBER_JOBS_*` overrides. Changes in code (`Amber::Jobs.configure`,
  `Amber::Server.configure`) still win.
- **The YAML settings are validated.** Fewer than one worker, an interval
  that is not positive, or an `adapter` other than `memory` raises
  `Amber::Exceptions::ConfigurationError`. A custom adapter is set in code
  with `Amber::Jobs.adapter = ...`.
- `auto_start: true` starts the workers from `Server#start`. A `start` that
  raises leaves the system stopped with no worker running, so a later
  `start` works.
- **The default exponential backoff is capped at 2^20 seconds** (about 12
  days) from attempt 20 on. Attempt 31 used to raise `OverflowError`. A
  job's own `retry_backoff` that raises is logged, and the default backoff
  is used.

### `respond_with` negotiates `Accept` as RFC 9110 says (#1560, #1584, #1587)

- A block that declares all six formats answers the sixth (`markdown`)
  again.
- `q` values count. A format with `q=0` is refused, and a higher quality
  beats an earlier position. `type/*` ranges and mixed-case media types
  match.
- On a quality tie, a format matched by `type/*` beats one matched only by
  `*/*`, so **`Accept: */*, text/*` serves HTML**, as before #1584.
- A media range with the parameters the format is sent with
  (`application/json;charset=utf-8` for `json`) is the most specific match
  for that format. A range with a parameter the format lacks
  (`text/html;level=1`) yields to the bare type, `type/*` and `*/*`.
- The header is read in place, so a multi-type `Accept` header allocates no
  array.

**Answers that change from 200 to 406** when nothing else in the header is
acceptable:
- a header that lists several types, none of them declared (it used to get
  the first declared format);
- a malformed `q` value (`q=high`, `q=0.5x`, `q=""`, an empty `q=`), which
  now counts as a refusal;
- a partial type name (`Accept: json`, `text` or `html`), which no longer
  matches by substring.

A request with no `Accept` header, an empty one, or `*/*` still gets the
first declared format.

### Extensions, `highlight`, `FileEncryptor` and the rule pack (#1571, #1591)

Contributed by Renich Bon Ciric (@renich).

**Two String methods change their answers.** Review code that calls them:
- `String#excludes?` returned true when the string contained the value. It
  now returns true when the value is absent.
- `String#ipv6?` tested for credit card numbers. It now tests for IPv6
  addresses.

The other changes:
- `Number#gt?` exists; a typo had defined it as `self?`, so `lteq?`, which
  called it, did not compile. `lteq?` and `gteq?` now use `<=` and `>=`, so a
  comparison with `Float64::NAN` is false (`gteq?` used to answer true).
- `highlight` matches the phrase against the raw text and escapes the
  output. Highlighting `amp` in `a & b` used to put a `<mark>` inside
  `&amp;`; it now leaves the entity whole. An empty phrase no longer splits
  entities either.
- `Amber::Support::FileEncryptor.read` and `.encryption_key` close their
  files at once instead of leaving them to the garbage collector.
  `.encryption_key` raises `EncryptionKeyMissing` only for an `IO::Error`
  (a missing, unreadable or empty key file); any other error passes
  through.
- Five rules in `.amber-lsp/packs/amber_v2.yml` (`models-inherit-grant`,
  `security-headers-pipe`, `views-are-ecr`, `json-perimeter` and
  `narrow-nil`) now also match a line that starts with the flagged code,
  such as `JSON.parse(body)`, and skip code named in a comment at the end of
  a line. `amber-lsp` may report lines it missed before.

### Benchmarks: the Round 28 Rails app's Gemfile (#1588)

The Round 28 Rails benchmark app's Gemfile drops the `tzinfo-data` gem,
which had no version and no checksum and was never resolved for the
benchmark's one platform. No locked gem or checksum changes. Applications
are not affected.

## Also merged

Merged into `v2-dev` since 2.0.0-beta.18. The CHANGELOG has the
details of the larger changes.

HTTP/2 and WebSockets:
- #1520 WebSockets over HTTP/2 (RFC 8441 extended CONNECT), on by default
  while HTTP/2 is on (`server.http2.extended_connect`).
- #1528 HTTP/2 WebSocket client: `WebSocketProtocolError` on every protocol
  violation.
- #1521 WebSocket text messages as reused bytes; a heap cap and incremental
  collection for the garbage collector (`server.gc_*`).
- #1523, #1526 A lone HTTP/2 request is served in the reader fiber and
  reuses the connection's objects.
- #1534 An HTTP/2 connection reads into 4 KiB at rest, not 64 KiB.
- #1535 One watchdog fiber per process; a writer fiber only while frames
  wait.
- #1536 A finished HTTP/2 response stages no header fields.
- #1537 A WebSocket alone on its HTTP/2 connection runs in the connection's
  fiber.
- #1547 Inline tunnel handlers are timed by one sweep, not a timer per
  message.
- #1548 HTTP/2 tunnel memory: pooled read and write buffers, lent DATA
  payloads.
- #1550 An HTTP/2 request costs about what an HTTP/1.1 request costs.
- #1575 Tunnel reads take the connection's lock once per DATA frame.
- #1576 A tunnel message goes to the socket with two locks and two copies.
- #1577 Tunnel inbound path: two lock takes per message, a lock-free
  `BufferPool`, no read buffer held at rest.
- #1579 A lone stream's response goes to the socket without the queued
  copy.

Server and client:
- #1540 Idle HTTP/1.1 keep-alive connections close after 150 seconds by
  default, on every server and listener (#1539).
- #1544 The response buffer is let go before a connection is handed to an
  upgrade handler.
- #1529 Request slots (`server.request_slots`, off by default) and
  cross-request safety fixes (Round 28, AC12).
- #1527 Upstream client hygiene, post-quantum key exchange
  (`X25519MLKEM768`) on the HTTPS listener, and idle-connection shedding
  under pressure.
- #1531 The HTTP/1.1 client keeps every idle connection under
  `max_http1_connections`.
- #1532, #1533 The HTTP/2 client can abandon a request; a handler can tell
  its client has gone (`HTTP::Request#peer_presence`).
- #1553 The session and the flash are built only for requests that use
  them.
- #1554 Security headers are written without building a list per request.
- #1555 The request scheme is resolved without allocating when no proxy
  reported one.
- #1549 Schema DSL `validates` and `validates_if` resolve block arguments
  and constants in top-level schemas (#1486). Contributed by @renich.

Dependencies, specs, benchmarks and docs:
- #1578 Mica 0.10.1 and Beryl 0.2.9.
- #1546 Specs for security headers on an unrouted JSON request through
  `:api`.
- #1573 The upgrade stress spec waits for every kept write.
- #1510 Round 28 AC6 cross-framework benchmark harness.
- #1517 Round 28 AC3: HTTP/2 over TLS 1.3 benchmarks, and
  `server.http2.header_table_size`.
- #1522 The codec benchmark compiles again.
- #1518 Configuration guide: crystal-mysql 0.19.0 on beta.17, 0.20.0 on
  beta.18.

## Upgrading

Use Amber CLI 2.0.21 for new apps. It writes `2.0.0-beta.17` and Grant
0.30.0. To move a new or existing app to this beta:
1. In `shard.yml`, replace `amber`'s `commit:` line with
   `version: 2.0.0-beta.19`. Remove the `commit:` line: when both are
   present, Minecart uses the commit and the app stays on the old release.
2. Move `grant` (`github: crimson-knight/grant`) to
   `commit: 09632db4198bf62cca7a8517f8800600d54bd803 # v0.31.0`.
3. If the app lists `mica` or `beryl` itself, set them to Amber's exact
   versions, `0.10.1` and `0.2.9`.
4. Run `minecart update amber grant`. A MySQL app first moves `mysql` too
   (see "MySQL apps" below) and runs `minecart update amber grant mysql`.
5. Check that `shard.lock` lists `amber` at `2.0.0-beta.19`.
6. Run `minecart install --frozen` from then on.

**Grant 0.31.0 pairs with this beta.** It depends on Mica 0.10.1 and
Beryl 0.2.9, the versions this beta pins, so the app installs one Mica and
one Beryl. Apps on 2.0.0-beta.18 stayed on Grant 0.30.0, because beta.18
pins Mica 0.4.0 and Beryl 0.2.6. Grant 0.31.0 renames `Grant::Mica::…` and
`Grant::Beryl::…` to `Mica::…` and `Beryl::…`, and fixes a row-loading bug;
read "Check your data" in the
[Grant 0.31.0 release notes](https://github.com/crimson-knight/grant/releases/tag/v0.31.0).

**Shard pins.** Amber's `shard.yml` moves `mica` from 0.4.0 to 0.10.1 and
`beryl` from 0.2.6 to 0.2.9. `shard.lock` records:
- `beryl` 0.2.9, `sha256-v2:8d1b19dcb2bdd20bd17321e684ac9d1bf450eb0f6294ccf53019e11a011ddd60`
- `mica` 0.10.1, `sha256-v2:f283dfc5c5f0886f99641ab9b25b5ea33732b1ef2654b50f6948a8dd23c6e6f8`

**MySQL apps.** crystal-mysql 0.20.0 requires Beryl 0.2.6, so it cannot
resolve next to this beta's Beryl 0.2.9. A MySQL app moves to
[crystal-mysql 0.21.0](https://github.com/crimson-knight/crystal-mysql/releases/tag/v0.21.0),
which requires Beryl 0.2.9, in the same step as this beta. In `shard.yml`,
pin `mysql` (`github: crimson-knight/crystal-mysql`) to
`commit: e6c287273a1cae8dc36d30d44e0584f9c5838069 # v0.21.0`, then run
`minecart update amber grant mysql`. `shard.lock` records:
- `mysql` 0.21.0, `sha256-v2:8f7708fcb5cf5658112b462fa169559daf058eea5ce58b4edd645c3999748558`
  (tree `9d9bc6766ade7522457551d4d693615278b93391`)

Apps on PostgreSQL or SQLite need no other change.

**Behavior an app on 2.0.0-beta.18 sees without setting anything**, besides
the upgrade notes above:
- Idle HTTP/1.1 keep-alive connections close after 150 seconds
  (`server.keep_alive_timeout_seconds` now defaults to 150; it was 0). Behind
  a reverse proxy or load balancer that pools upstream connections, the
  proxy's upstream idle timeout must be shorter than Amber's; the CHANGELOG
  entry lists common proxy defaults. Set `keep_alive_timeout_seconds: 0` to
  hold idle connections with no limit.
- `HTTPServerWithConnectionLimits` built without `timeouts` now applies the
  150-second keep-alive timeout.
- A server that binds more limited listeners than `max_connections` raises
  `ConfigurationError` at bind.
- HTTP/1.1 requests cost more CPU: the keep-alive deadline takes about 5% of
  throughput on a hello route (#1540), and the cross-request safety fixes
  measured 3.3-9.2% more CPU on the $4 droplet (#1529; follow-ups in #1530).
  Each figure was measured on its own pull request.
- The HTTPS listener's default key exchange groups are `X25519MLKEM768`,
  `x25519`, `secp256r1`. List `x25519` and `secp256r1` for classical groups
  only.
- WebSockets over HTTP/2 are on while HTTP/2 is on. Set
  `server.http2.extended_connect: false` to keep browsers on HTTP/1.1 for
  WebSockets.
- `Amber::HTTP2::Client` verbs return `Amber::HTTP2::Client::Response`, a
  subclass of `HTTP::Client::Response`. The constants
  `Amber::HTTP2::ServeConnection::READ_BUFFER_BYTESIZE`,
  `Amber::HTTP2::Client::MAX_IDLE_HTTP1_SESSIONS` and
  `Amber::HTTP2::Client::MAX_HTTP1_DRAIN_BYTESIZE` are removed.

## Credit

Reported by Renich Bon Ciric (@renich).

## Checks at the tagged commit

<!-- FILL-AT-TAG: the merge commit's PR head, its GitHub Actions run and
CircleCI v2-dev build, then the output of
`scripts/release_checksums.sh v2.0.0-beta.19` and the shard.lock checksum. -->

```
Commit: FILL-AT-TAG (scripts/release_checksums.sh v2.0.0-beta.19)
Tree: FILL-AT-TAG
Tarball: amber-2.0.0-beta.19.tar.gz (git archive --format=tar.gz --prefix=amber-2.0.0-beta.19/ <commit>)
Tarball sha256: FILL-AT-TAG
shard.lock checksum (Minecart 2025.11.25.9 and newer): FILL-AT-TAG
```
