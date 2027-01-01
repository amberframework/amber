# Changelog

## 2.0.0-rc.2, not yet released

### Security

- A field's value comes only from its declared source, under its own name and
  under its `source_name`. With
  `field :role, String, source: Header, source_name: "X-Role"`,
  `params["X-Role"]` leaves out a body key `X-Role`, and `params["role"]`
  answers the header. From 2.0.0-beta.5 to 2.0.0-rc.1,
  `params["X-Role"]` answered that body key (#2523).

### Upgrade notes

- A body key named like the `source_name` of a `Header`, `Query`, `Cookie` or
  `Path` field stays out of the validated data. An app that read such a key from
  `validated_params` or `params` declares a body field with that `source_name`
  and reads the field by its own name.

### Fixed

- Release checks now catch a swap of omitted issues even when the count stays
  the same. The version check compares the candidate guides with `shard.yml`
  and runs on pushes to release branches (#2521).

## 2.0.0-rc.1 (2026-12-31)

The first release candidate. The [release notes](RELEASE_NOTES_V2_RC1.md) say what to
try first, which versions belong together and which issues are known.

### Upgrade notes

[Check the compatibility table](docs/release-candidate-1/upgrade.md#compatibility-since-beta261) for changed arguments, return types, counters and files under `lib/amber`.

- **An app with only one of `server.ssl.key_file` and `server.ssl.cert_file`
  no longer starts** (#2512). Before, it served plain HTTP without a warning.
  The error names the missing file: set both to serve HTTPS, or remove both to
  serve plain HTTP. An empty value, such as an environment variable set to
  nothing, is refused too. With the older flat settings file, or without a
  settings file in development, Amber ignores the two environment variables
  and still serves plain HTTP (#2515).
- In an action with a request schema, `params[:id]` on `PUT /posts/:id` now
  answers the address and no longer an `id` in the body, whether the schema
  leaves `id` out or has a plain `field :id`. An app that relied on the body's
  value declares `id` under its own name in a `from_body` block, which reads
  only the body, as before. A `nested` field on such a route
  (`nested :post` on `/posts/:post`) answers 422 until it passes
  `source: Amber::Schema::ParamSource::Body`. The field's own name decides:
  `field :record, String, source_name: "id"` still reads the body, and
  `params[:id]`, which raised `KeyError` beside such a field, answers the
  address.
- **Beryl 0.2.14 is required** (#2480). Beta.26.1 already uses it. An app that names Beryl in its own
  `shard.yml` asks for 0.2.14 too, and Grant has to be a release that requires
  the same version. Each TLS connection without a post-quantum key exchange
  logs one warning to `beryl.tls`. Set that log source’s level to change it.
  Beryl no longer supports Intel Macs. An app that calls Beryl itself reads the
  upgrade notes of
  [0.2.13](https://github.com/amberframework/beryl/releases/tag/v0.2.13) and
  [0.2.14](https://github.com/amberframework/beryl/releases/tag/v0.2.14).
- A `validates_if` or `validate` block with a second argument no longer compiles.
  Nothing ever set that argument: remove it. `validate :check do ... end`, with a
  method name and a block, no longer compiles either. The block never ran: keep
  the method name, or keep the block (#2254).
- **Every channel's `handle_message` states `: Nil` now** (#2206). Write
  `def handle_message(client_socket, msg) : Nil`. Without `: Nil` the compiler
  names the method and asks for the return type. `handle_joined` returns `Nil`
  too; an override that leaves the return type out still compiles.
- **A type on a parameter of `handle_joined` or `handle_message` starts with
  `::` now** (#2206). Leave both parameters untyped, or write
  `::Amber::WebSockets::ClientSocket` and `::Amber::WebSockets::Message`. An app
  that wrote `Amber::WebSockets::Message` adds the `::`; without it the name can
  mean an `Amber` of the app's own, and the hook would never run. An alias, a
  shorter name and a wider one such as `Object` are refused too, and so is a
  union.
- Each `handle_joined` and `handle_message` takes exactly these two parameters
  (#2206). One with other types, a third parameter, a splat, `**options` or a
  block no longer compiles, and neither does a class or module with two
  declarations of a hook that differ in their types. Give a helper with other
  parameters another name. Amber could pass such a hook over without a word.
  With `message : String`, Amber never called it,
  and with one socket class, such as `client_socket : UserSocket`, Amber called
  it for that class only. Every other join was accepted without its check, and
  every other message went to a parent's or a module's hook. Narrow a socket
  inside the hook with `client_socket.is_a?(UserSocket)`. The same holds for a
  hook in a parent class or an included module. An `abstract def` of one of them
  that the channel leaves undefined no longer compiles.
- A later declaration of a hook with the same types replaces the earlier one,
  as everywhere in Crystal, so a join check in the earlier one no longer runs.
  Call `previous_def` in the later one to keep it (#2206).
- An app that reopens `Amber::WebSockets::Channel` to declare a hook, or
  includes a module with one there, no longer compiles (#2206). Declare the hook
  in a channel of your own and inherit from that. One case still compiles: a
  hook in the reopened class with both `::` types, which replaces Amber's own.
- A `handle_joined` or `handle_message` written as a class method no longer
  compiles (#2448). Amber never called `def self.handle_joined`, so every join was
  accepted without its check. Remove the `self.`. The same holds in a parent
  class and in a module that the channel includes, and for a hook from a module
  that the channel extends: write `include` instead of `extend`. A module that is
  included as well as extended, `extend self` too, keeps working. Give a class
  method with one of these names and another purpose another name.
- `Channel#subscribe_to_channel` takes a `ClientSocket` and a `Message`. A
  test that passed `"{}"` passes
  `Amber::WebSockets::Message.new("join", "room:1")` (#2206).
- The WebSocket decoders no longer encode a `Hash` (#2206). Replace
  `decoder.encode({"event" => "message", "topic" => "room:1"})` with
  `decoder.encode(Amber::WebSockets::Message.new("message", "room:1"))`. A
  custom decoder no longer needs `encode(payload : Hash)`; one that keeps it
  still compiles.
- A request of `Amber::HTTP2::Client` whose connection is still opening at its
  `request_timeout` raises `TimeoutError` then. Before, it waited for the
  connection first, and raised the connection's own error, such as `IO::Error`,
  when that failed. The client closes a connection that no request waits for
  any more, so a later request opens a new one. Set `request_timeout` longer
  than your server needs to accept a connection (#2353).
- Cookie sessions use the new session key `_started_at` (#2447). An app that
  keeps its own value under that key in a cookie session renames it before the
  upgrade. An app that reads `_issued_at` as the time of the sign-in reads
  `_started_at` first, when it is present.
- A WebSocket client that sends a frame with a reserved opcode now receives a
  close frame with 1002, and `on_close` gets 1002 instead of 1006 (#2317).
- The limits of `settings.params` have unsigned types: `UInt16` for
  `max_nesting_depth`, `UInt64` for `max_multipart_body_bytes` and
  `max_multipart_restore_bytes`, and `UInt32` for every other limit,
  `max_file_bytes` included. A plain number such as
  `settings.params.max_params = 500` compiles as before. An app that sets a
  limit from an `Int32` or `Int64` variable no longer compiles; convert it:
  `settings.params.max_params = value.to_u32` (`.to_u16` for
  `max_nesting_depth`, `.to_u64` for the two multipart limits). A number with a
  signed suffix, such as `67_108_864_i64`, no longer compiles either; drop the
  suffix. The ranges, defaults, YAML keys and environment names are unchanged
  (#2314).
- `Amber::Exceptions::ParameterLimitExceeded#limit_value` is a `UInt64`, and
  its constructor takes one. Code that builds these types itself passes
  unsigned limits too: `ParamBudget`, `BoundedIO`,
  `WebSockets::BoundedProtocol`, `Decoders::BinaryDecoder` (`max_frame_bytes`),
  `Router::File` (`max_bytes`), and `max_document_body_bytes` of the CBOR and
  COSE readers (#2314).
- `ParamsConfig::RANGES` replaces `INT32_RANGES` and `INT64_RANGES` (#2314).
- `Amber::Pipe::CORS#origins` returns a copy of the allowed origins, and so does
  `origins=`. An app that added to or removed from that array, such as
  `cors.origins << "https://admin.example"`, now changes only its copy: a
  request from the added origin is answered 403, and a removed origin stays
  allowed. It compiles as before, so search for these calls. Assign the whole
  list with `origins=`:
  `cors.origins = cors.origins << "https://admin.example"`
  (#2426).
- `Amber::Pipe::CORS#methods` and `#headers` return copies, and so do
  `methods=` and `headers=`. The pipe also copies the arrays given to the
  constructor for `methods`, `headers` and `expose_headers`. An app that changed
  one of these arrays in place, such as `cors.methods << "PROPFIND"`, now changes
  only its own array. It compiles as before, so search for these calls. Assign
  the whole list with `methods=` or `headers=`:
  `cors.methods = cors.methods << "PROPFIND"`. Give `expose_headers` its whole
  list in the constructor (#2440).
- The server now checks every `server.http2` setting before it binds a
  listener, also when `server.http2.enabled` is `false`. An app with a value
  outside its range stops at start with
  `Amber::Exceptions::ConfigurationError`, such as `Configuration errors:`
  followed by
  `- server.http2.max_concurrent_streams must be between 1 and 1000000, got 0`.
  Fix the named value, or remove it to get the preset's. Several of these
  values started the server before: a `limits` other than `public_server` or
  `internal_server` ran with the public limits; a `max_concurrent_streams`,
  `initial_window_size` or `max_header_list_bytes` of 0, more than 1,000,000
  streams and a `header_table_size` above 65,536 were accepted; and a
  timeout of 0 or, in the environment file, above 86,400 seconds was accepted
  too. A `connection_window_size` below 65,535, a
  `max_streams_per_connection` below 1 and a negative `header_table_size`
  already stopped the start, with an `ArgumentError` that did not name the
  `server.http2` key (#2350).
- `cookies.plain_value(name)` now looks up the URI-encoded name `set` writes
  first and falls back to `name` as given, matching `cookies.delete`. When a
  request carries both `100%` and `100%25`, `plain_value("100%")` now reads
  `100%25`; read `cookies.get("100%")` or `cookies["100%"]` for the literal
  wire name. For `cookies.deleted?(name)`, the URI-encoded name `set` writes
  answers first: it answers `false` while that cookie is on the request or
  waiting to be set, and `true` while it is waiting to expire. When the store
  knows nothing under the encoded name, `name` as given answers the same way,
  so `delete("100%")` followed by `set("100%", "y")` on a request carrying
  `100%=x`, or `permanent.delete("100%")` with a live `100%25` cookie, now
  answers `false`. `cookies.signed`, `cookies.encrypted` and
  `cookies.permanent` now expose `delete(name, path: "/", domain: nil)` and
  `deleted?(name)`, using the cookie's own wire name and returning what
  `get(name)` returned before expiration; use them instead of `cookies.delete`
  when deleting cookies owned by those stores (#2483).
- A `websockets.allowed_origins` entry that names its scheme's default port,
  `:443` for `https` or `:80` for `http`, stops the app at boot. Remove the
  port. A browser never sends it, so the entry never matched (#2327).
- `Amber::Schema::Validator::Format` with `:uuid` accepts 32 hex digits and the
  `urn:uuid:` form, as a typed `UUID` field does. To require hyphens, use a
  `pattern:` (#2251).
- A `resources` name with a leading, trailing or repeated slash now gives the
  path without it. Update a test that compares `//users` or `/users//:id`
  (#2252).
- Every timeout of `Amber::HTTP2::Client` must be one nanosecond through
  2,147,483,647 milliseconds, as `read_timeout` already was: `connect_timeout`,
  `idle_timeout`, `ping_timeout`, `response_head_timeout`, `body_read_timeout`,
  `request_timeout` and `http1_idle_timeout`. Zero, a negative span and a longer
  one raise `ArgumentError`. Set `request_timeout` to `nil` for no overall
  deadline. For `response_head_timeout` and `body_read_timeout`, `nil` uses
  `read_timeout`. For the other settings, give the time you want to wait.
  To minimize reuse, change `http1_idle_timeout` from zero to `1.nanosecond` (#2451).
- A request of `Amber::HTTP2::Client` over HTTP/2 with a `request_timeout`
  raises `TimeoutError` when a block reads body bytes after that time, also
  when they had all arrived before. It did so over HTTP/1.1 already. An app
  whose block works on a long body between reads sets a longer
  `request_timeout`, or uses `body_read_timeout` to bound each read (#2452).

### Changed

- Beryl remains the default for HTTPS and SMTP. The supported `-Duse_openssl`
  build option returns for apps that need TLS 1.2 for mail. Both listeners
  require TLS 1.3. In both builds the parent checks the HTTPS
  settings, certificate and key before it starts workers. A value the build
  refuses or a file it cannot load stops startup and names the setting.
  Plain HTTP and both HTTPS listeners now report the same `ArgumentError`
  for a bind port outside 0 through 65535.
  See the [build and group settings](docs/guides/configuration.md#serving-https-from-the-app-require-ambertls).

- Before tagging, release maintainers check that the exact Amber commit
  installs, builds and runs with the newest Grant and Asset Pipeline releases.
  The [release checklist](docs/RELEASE_CHECKLIST.md) covers coordinated releases.
- A `params` limit outside its range raises
  `Amber::Exceptions::ConfigurationError` while the YAML or the
  `AMBER_PARAMS_*` variables are read, as the `server` limits do. The error
  lists every refused limit of that source. An environment variable no longer
  replaces an out-of-range number in the YAML: correct the YAML (#2314).
- Reading one route parameter with `params[:id]`, `params[:id]?` or
  `params.fetch_all(:id)` no longer builds a hash of the route's parameters
  first. Every read returns what it returned before (#2486).
- HTTP/1: checking a request's single `Content-Length` no longer builds a list
  of the header's lines. Repeated, joined and invalid lengths get the same
  answer as before (#2487).
- CBOR: a response of up to 1,024 bytes is written once, instead of once for
  each piece of the document. Its bytes are the same (#1496).
- A `200 OK` response over HTTP/1.1 sends its header fields with one write when
  they fit in 1,024 bytes, instead of one write for each piece of each field. Its
  bytes and its time limits are the same (#1496).
- **CI checks every `path:line` a pull request cites** (#2028). The new
  `amber-review/citations-match-head` job builds the citation checker from
  `v2-dev`, then reads the description and the changed files under `docs/`
  against the pull request's head. The review rules move to version 11.
- The contributor check shows an oversized review rules version in full, and
  answers a quoted, fractional or null version with a message that asks for a
  whole number (#2253).

### Security

- The value in the matched route wins over the query string and the body. In an
  action with a request schema, `params[:id]` answered an `id` sent in the body,
  so `PUT /posts/1` with `id=2` in the form changed post 2 in a generated
  scaffold. `validate_request` in an action without a schema let the query and
  the body win, and `params.to_h` let a JSON or multipart body win. A schema
  field that names no source and shares its name with a route parameter now
  reads the address. Decision record 0088.
- From beta.26, move Beryl from 0.2.10 to 0.2.14. Beta.26.1 already includes
  the fixes for certificate verification and the Compatibility AES modes. The notes for
  [0.2.12](https://github.com/amberframework/beryl/releases/tag/v0.2.12) and
  [0.2.14](https://github.com/amberframework/beryl/releases/tag/v0.2.14) name
  each one (#2480).
- With the `signed_cookie` and `encrypted_cookie` stores and
  `session.adapter: memory`, a session that was signed out or replaced stays
  refused when the full list of revoked sessions overflows. The list now
  refuses every session issued up to the second in which it overflows. Before,
  it used the second in which the overflowing request read its session, so a
  session that was issued and ended in between could be read again from a copy
  of its cookie. A later overflow never moves that second back. The request
  that overflows the list keeps its own renewed session. A session that starts
  while that second is not over yet, or still ahead of a clock that was
  corrected backward, is read at once: its issue time is the next second, and
  the clock's second is kept beside it in the new session key `_started_at`.
  It ends `max_age_seconds` after that start. A shared adapter was not
  affected. Decision record 0085 (#2447).
- With the `signed_cookie` and `encrypted_cookie` stores and
  `session.adapter: memory`, a session that was signed out or replaced stays
  refused when the server's clock ran ahead and is corrected. While the clock
  is ahead, a full list of revoked sessions drops entries whose sessions have
  not really ended. Before, a copy of such a session's cookie was read as
  signed in again after the correction. The list now remembers the latest end
  and the latest issue time among the entries it dropped. When the clock is
  found to be before that end, every cookie session issued up to that issue
  time is refused and a warning is logged. A session that starts after the
  correction is read. A shared adapter was not affected. Decision record 0085
  (#2453).

### Fixed

- The generated OpenAPI document no longer says 200 for an action that declares
  no response. It lists that action's response under `default`, the entry OpenAPI
  has for a status that is not named. Declare the status and the body with
  `response_schema :create, PetResponseSchema, status: 201`.
- `server.gc_incremental` works together with a large
  `server.gc_initial_heap_mib` on Linux. The collector refuses incremental mode
  once its heap holds 32,768 memory pages (128 MiB with 4 KiB pages), and Amber
  grew the heap first, so a starting heap of 128 MiB or more left the mode off
  without a word. With `server.gc_incremental` enabled, Amber now requests
  incremental mode before growing the heap. The default is off.
  When the collector still refuses, the server logs a warning with the heap size
  and leaves the collector's pause target as it was (#2473).
- `validates_if` without a block stops compilation with a message that says it
  needs one. The schema macros, `ControllerIntegration` and `CBOR::Serializable`
  name standard library and Amber types from the root, so an app namespace with
  its own `JSON`, `String` or `Amber` can use them (#2254).
- A request of `Amber::HTTP2::Client` stops waiting for its connection to open
  when its `request_timeout` passes, with `TimeoutError`, or when its `abandon:`
  signal fires, with `AbandonedError`. It waited for the TCP connect or the TLS
  handshake to end before. Other requests that wait for the same connection
  keep waiting for it. When the last one leaves, the client ends the connect or
  the handshake and closes the socket, usually at once and within
  `connect_timeout` at the latest. The request itself waits for neither, also
  when it runs on another thread than the connect (#2353).
- The server closes a WebSocket connection with 1002 at a reserved opcode (3 to
  7, 11 to 15), over HTTP/1.1 and HTTP/2, as RFC 6455 section 5.2 requires. It
  dropped the connection without a close frame (#2317).
- One YAML anchor can set `params` limits of different types, and a `params`
  limit can use an anchor of another section. An alias failed with `Error
  deserializing alias` when the two settings had different types (#2314).
- Adding to the array that `Amber::Pipe::CORS#origins` or `origins=` returns no
  longer changes the pipe. The addition skipped the check of `origins=`, so
  `cors.origins << "null"` on a pipe with credentials sent
  `Access-Control-Allow-Credentials: true` to the origin `null`, which any page
  can send (#2426).
- A change to an array of `Amber::Pipe::CORS` methods or headers no longer
  changes the pipe. With the defaults, `cors.methods << "PROPFIND"` added to the
  constant `ALLOW_METHODS`, so every pipe built with the defaults allowed the
  method; `cors.headers <<` did the same to `ALLOW_HEADERS` (#2440).
- `Amber::Server#start` and `BuildHTTPServer#perform` refuse an invalid
  `server.http2` setting before a listener exists, with the message
  `HTTP2Config#validate!` gives, after any refused connection, TLS or request
  slot settings. Until now only a direct call or full validation reported it
  (#2350).
- A custom header name, attachment media type, SMTP HELO domain or display name
  that is not valid UTF-8 is refused with `InvalidEmailError`. These raised
  `ArgumentError`, which `deliver` did not turn into a failed result. A quoted
  display name with such bytes was sent with `U+FFFD` in their place; it is
  refused too (#2255).
- `allowed_origins` refuses an entry with a default port (#2327).
- `cookies.delete`, `cookies.deleted?` and `cookies.plain_value` now share one
  rule for which cookie a name means: the URI-encoded name `set` writes
  answers first. For `deleted?`, it answers `false` while that cookie is on
  the request or waiting to be set, and `true` while it is waiting to expire;
  when the store knows nothing under the encoded name, `name` as given answers
  the same way. `cookies.signed`, `cookies.encrypted` and `cookies.permanent`
  gain their own `delete` and `deleted?` on the cookie's own wire name,
  `permanent.get` reads the cookie's own wire name directly, and `cookies.get`
  and `cookies[]` keep reading the literal wire name (#2483).
- `cookies.delete` expires a cookie set under a name that is URI-encoded on the
  wire, such as one with a space or `%`, and `cookies.deleted?` answers for it.
  `delete` returned `nil` and the cookie stayed. When a request carries both
  `100%` and `100%25`, `delete("100%")` expires `100%25`, the one
  `set("100%", ...)` writes (#2250).
- An `Amber::Jobs::Worker` that is stopped and started again runs one loop at
  a time. A `start` while the worker still finishes a job begins polling when
  that job is done; before, two loops could run. A `stop` before the first
  `start` no longer causes a second poll at once, and a `stop` ends the wait
  between polls of its own run only. `Amber::Jobs.start` builds new workers, so
  only an app that restarts a worker it built was affected (#2249).
- A typed `UUID` field, `format: "uuid"` and `Validator::Format` accept the same
  text, and the `urn:uuid:` prefix in any letter case (#2251).
- `resources "users"`, `"/users"`, `:users` and `"users/"` draw the same routes,
  in the block too (#2252).
- The language server guide describes Amber CLI as it is now: `amber setup:agent`
  sets up an app, and `.amber-lsp.yml` has `exclude` for the editor and
  `exclude_patterns` for `amber-lsp check`.
- The uploads guide says that a body over `max_multipart_restore_bytes` is
  parsed and left drained, where the other limits in its table refuse the
  request (#2315).
- Minecart gives applications every guide in `docs/guides`, including those for
  uploads, security, cookies and sessions, HTTP/1.1 and HTTP/2 (#2302).
- The installation, getting started and migration guides take Grant and
  asset_pipeline versions from the notes of the release you move to, so a new
  release leaves no old pin in them (#2383).
- An HTTP/2 connection of `Amber::HTTP2::Client` closes `idle_timeout` after its
  last request ends. It stayed open until the next PING check was due, up to
  `ping_timeout` (20 seconds) later, when `idle_timeout` was the shorter one
  (#2451).
- A request over HTTP/2 that is abandoned after its response head and before
  its body is read raises `AbandonedError`. When the server had already sent the
  whole response it returned `200` with an empty body, or with only the part
  read before (#2452).
- A read of a WebSocket tunnel (`Amber::HTTP2::Client::StreamTunnel`) whose
  stream was released with bytes unread raises `StreamClosedError` instead of
  reporting the end of the stream. `WebSocketSession#receive?` returns nil as
  before (#2452).
- An email whose subject, custom header value, body or attachment file name is
  not valid UTF-8 is refused with an `InvalidEmailError` that names the field,
  such as "The text body is not valid UTF-8". `MemoryAdapter` stored such an
  email, and the SMTP adapter sent a malformed subject, custom header value or
  attachment file name (#2482).
- A subject, a custom header value or a display name without quotes may hold a
  joined emoji such as the family emoji, a Persian word with a joiner, a soft
  hyphen or a private use character. Such an email was refused with "The subject
  holds a control character". Control characters are refused as before, and so
  are the nine characters that set the reading direction.
- **Upgrade note:** an attachment's file name or a display name in quotes that
  holds a character that sets the reading direction (U+202A to U+202E, U+2066 to
  U+2069) is refused, as in a subject: "Attachment file name holds U+202E, which
  sets the reading direction". Such a character can show `.exe` as `.pdf`. An
  app that passes on file names of its users removes it first.

## 2.0.0-beta.26.1 (2026-12-29)

Beta.26 with Beryl 0.2.14, so an app can use Grant 0.32.6. Nothing else in Amber
changed; see [the release notes](RELEASE_NOTES_V2_BETA26_1.md).

### Upgrade notes

- **Beryl 0.2.14 is required** (#2480). An app that names Beryl in its own
  `shard.yml` asks for 0.2.14 too, and Grant has to be a release that requires
  the same version. A MySQL app moves to crystal-mysql 0.22.2 for the same
  reason. Each TLS connection without a post-quantum key exchange now
  logs one warning to `beryl.tls`; set that log source's level to change it.
  Beryl no longer supports Intel Macs. An app that calls Beryl itself reads the
  upgrade notes of
  [0.2.13](https://github.com/amberframework/beryl/releases/tag/v0.2.13) and
  [0.2.14](https://github.com/amberframework/beryl/releases/tag/v0.2.14).

## 2.0.0-beta.26 (2026-12-25)

A security release on top of beta.25, with the same compiler, dependency pins and
configuration. Apps on beta.25 change one line in `shard.yml`. An app that calls
`halt!` or `redirect_to` inside a format's block of `respond_with` reads the
upgrade notes first; see [the release notes](RELEASE_NOTES_V2_BETA26.md).

### Security

- `regenerate_session!` on a session that is signed in already ends the
  earlier session in the `signed_cookie` and `encrypted_cookie` stores, as it
  has done in the `adapter` store since beta.19. On beta.22 to beta.25 the
  earlier cookie stayed signed in until `max_age_seconds`, also after
  `session.destroy`, which listed only the newest id; beta.12 to beta.21 ended
  no copied cookie at all. Through beta.11 these stores kept the session on the
  server. An app is affected when it calls `regenerate_session!` more than
  once in a session, for example at a password change. Decision record 0085.
  The server learns of replaced sessions from this version on. A cookie that
  was replaced before the upgrade stays signed in until `max_age_seconds`; to
  end those too, change the app's secret, which signs everyone out.
- An action that calls `regenerate_session!` on signed-in sessions adds one id
  to the revoked list each time, so limit how often one person can call it.
- In the `signed_cookie` and `encrypted_cookie` stores, the response to a
  request with the cookie of a session that was signed out or replaced sends
  `Set-Cookie` only when the action writes to the session. For a signed-out
  session it always sent an empty one before.

### Upgrade notes

- An app that calls `halt!` or `redirect_to` inside a format's block of
  `respond_with` sends another body now. `html { halt!(403, "Forbidden") }`
  sent the text `403` as `text/html`; it sends `Forbidden` as `text/plain`. A
  redirect sends `Redirecting to` and the address, where it sent `302`. Text
  that the block returns after the halt is no longer sent. Update a test that
  compares this body. To send a page with the status of a halt, call `halt!`
  before `respond_with` or beside its formats.

### Fixed

- A `halt!` or `redirect_to` inside the accepted format's block of
  `respond_with` is the whole answer: its status, its body and `text/plain`.
  The body was the status as text, such as `403` (#2389).
- `redirect_to` or `halt!` with `respond_with` no longer logs
  `Setting response status_code would overwrite previous value`, and the halt's
  status always stands: `halt!(200)` inside `respond_with(201)` answers 200,
  where it answered 201 before. When the request accepts none of the formats,
  the halt's own body stands too, where the body was "Response Not
  Acceptable." before. `context.halted?` tells whether `halt!` has answered. A
  status set without a halt, then `respond_with`, still logs the line (#2389).
- `Amber::Pipe::CORS#credentials=` and `#origins=` keep the earlier policy when
  they raise. Until now the setter raised `ArgumentError` for credentials beside
  `"*"` or `"null"` but kept the refused value, so an app that rescued the error
  sent `Access-Control-Allow-Credentials: true` to the origin `null`, which any
  page can send (#2369).
- An SMTP reply that ends without a line end, because the server closed the
  connection inside it, fails the delivery with `SMTP server closed connection
  unexpectedly`. A cut reply to the final dot, such as `250 2.0.0 Que`, counted
  as delivered. The server may have accepted that mail, so sending it again can
  deliver it twice. RFC 5321 section 3.8 has a client treat a closed connection
  as a temporary failure (#2415).
- A stored job whose `scheduled_at` or `created_at` is not an RFC 3339
  date-time raises `JSON::SerializableError`, which names the field, from
  `Amber::Jobs::JobEnvelope.from_json`. It raised `Time::Format::Error` or
  `ArgumentError`, which a queue adapter that rescues `JSON::ParseException`
  does not catch. Text after the zone, a missing `T`, hour 24 and an offset
  without its colon (`+0530`) were accepted and are now refused. Second 60 and
  year 0000 are valid in RFC 3339 and refused too, because `Time` cannot
  represent them. A time whose offset has seconds, such as `-03:30:15`, is now
  written in UTC, and that offset is refused when read, because RFC 3339 has
  none with seconds (#2409).
- Text that is not valid UTF-8 fails a schema field's `pattern:`, a custom
  `format:`, `filename_pattern:` and the validators built from a `Regex`, like
  any other text that does not match. A request with such a header got a 500,
  because the regex engine raised `ArgumentError` (#2408).
- The field, the message and the refused value of a schema's own errors are
  valid UTF-8, as RFC 8259 section 8.1 asks of JSON. Each invalid byte shows as
  U+FFFD. The `details` that an app gives its own errors stay as given (#2408).

## 2.0.0-beta.25 (2026-12-24)

A security release on top of beta.24, with the same compiler and dependency
pins. Most apps on beta.24 change one line in `shard.yml`. An app with a schema
that inherits from another of its schemas, a registered body parser, or a
`link_back` to another host reads the upgrade notes first; see
[the release notes](RELEASE_NOTES_V2_BETA25.md).

### Security

- Outside development, a 5xx error page holds a fixed text and a request id.
  The exception's message and backtrace go to the log with the same id. Until
  now the page showed the message of any unrescued exception, such as a
  database driver's, as JSON, HTML or plain text (GHSA-r3rw-rqm2-g7fh).
  Decision record 0082.
- A 400 for a request body no longer shows the message of another library. It
  says "Malformed request body", "The multipart body is malformed" or "The
  request body could not be read" with a request id, and the log has the
  exception. A database error of a registered body parser reached the client
  this way.
- While a request body is read, only a fault known to come from the client's
  bytes is a 400: Amber's own parse and limit errors, a body that cannot be
  read, and a syntax error of JSON, XML, multipart or a compressed body. Every
  other exception is a logged 500 with the fixed text. That covers an upload
  that cannot be stored, which was a 400 that named the path of the file, a
  COSE key provider that fails, a broken schema definition, and any exception
  of a registered body parser that says nothing about the body. Decision
  record 0047.
- A JSON body with a raw NUL is a 400 wherever the NUL stands. Crystal's reader
  takes that byte for the end of the text, so `{}` followed by a NUL was
  accepted, and a NUL alone, or white space alone, gave a schema route a 500.
- A schema route refuses a JSON body that is not UTF-8 with a 400, as `params`
  does (RFC 8259 section 8.1). Until now it accepted an invalid byte inside a
  string, and in a field with a `pattern` that byte was a 500.
- A schema that inherits from another schema starts with everything its parent
  declares. Until now it started empty: it accepted a body without the parent's
  required fields, ran none of its validators, and accepted unknown keys under
  a closed parent. The typed getters were inherited, so it compiled.
  Decision record 0084. Advisory: "Amber schemas that inherit from another
  schema do not run the parent's checks", on the
  [advisories page](https://github.com/amberframework/amber/security/advisories).
- Text from a request is escaped before it reaches the error log. A line break
  in the message of a parser or in `_method` could forge a log line, and an
  escape sequence could steer the terminal of whoever read it.
- `link_back` links to the page in the `Referer` header only when it is on the
  request's own host, the rule `redirect_back` follows since beta.24. Until
  now any `Referer` went into the link, one with a `javascript:` address
  included. A refused page gives `#`. The redirect fix of beta.24
  (GHSA-2rf3-3xfm-hcvj) did not cover this helper. Advisory: "Amber's
  `link_back` links to a `Referer` on another site", on the
  [advisories page](https://github.com/amberframework/amber/security/advisories).

### Added

- `link_back(allow_other_host: true)` links back to a page on another host.
- `Amber::Schema::MalformedBodyError`, which a registered body parser raises
  for a malformed body. The client gets 400 "Malformed request body" and a
  request id. The message goes to the log.
- `Amber::Support::LoggedException` is documented. Its `original` is the
  exception that was raised; see the upgrade notes.
- `Amber::Controller::Error#request_id` gives an application's own error page
  the id that is in the log.

### Changed

- The log line for a 5xx ends with `Request ID:` and the id. It is written
  before the error page is made, so the exception is logged when an
  application's own error page raises too.
- A `BadRequest` or schema `RequestParseError` with a status of 500 or above
  is answered and logged as a server error.
- The schema API's own 500 answers (`response_schema_mismatch` and
  `cose_not_configured`) carry `meta.request_id`, and the log says what was
  wrong.
- A body that cannot be read (broken chunks, a lost connection, corrupt
  compressed bytes) answers 400 "The request body could not be read" with a
  request id on every path. JSON, forms and uploads without a schema answered
  500. A COSE body said "Encrypted request authentication failed" and left no
  log line.
- A server fault before the first pipe, such as an upload that cannot be
  stored while routing looks for `_method`, or an exception of a route
  constraint, gets the page with the fixed text and a request id. The HTTP
  server answered it with "500 Internal Server Error".
- `Amber::Schema::Parser::JSONParser.parse_string` and `create_parse_error` use
  `Amber::Schema::MalformedBodyError` for malformed JSON, text that is not
  UTF-8 included. The class was `SchemaDefinitionError`. Each member of the
  document may hold 512 nested containers, as in a request body.
- `InvalidByteSequenceError` from a registered body parser, which
  `JSON.parse(body)` raises for a body that is not UTF-8, is a 400 when the
  body is not UTF-8, and a 500 when it is.
- An exception of the block given to `Amber::Router::Parsers::Multipart.each_part`
  passes through unchanged, whatever its class. Only a failed read of the body
  is still judged there.
- `Amber::Schema::CBOR.decode_typed` raises an `IO::Error` of the type's
  `after_initialize` as it is. It was a `DecodeError`, which is a 400.
- `redirect_back` without a `fallback_location` answers 400 for a `Referer`
  that RFC 9110 does not allow, such as one that is no URL, with the new
  `Amber::Exceptions::Controller::MalformedReferer`, a subclass of `Redirect`.
  A missing `Referer` and one on another host still answer 500, because the
  client may send them. A `Referer` with user information gets a reason of its
  own, and the answer never repeats the value, which can hold a password.
  Decision record 0083.
- `Amber::HTTP2::Client` raises `InvalidResponseError` for an HTTP/1.1
  response whose header section it cannot read: a malformed field, a section
  past the stdlib parser's limit, or a `Transfer-Encoding` other than
  `chunked`. It raised `ConnectionLostError` ("before it answered") before.
  The limit is 16,384 bytes of fields as the parser counts them: a section
  that arrives in one read is read up to 16,384 bytes, and one whose every
  line spans reads up to 32,765 bytes. `Transfer-Encoding: Chunked` and
  `CHUNKED` are decoded like `chunked` (RFC 9112 section 7); they were refused
  before. So were a `Transfer-Encoding` and a `Content-Length` followed by
  spaces or tabs, which are no part of the value (RFC 9110 section 5.5); both
  are read now, and the response's headers hold them, and `Connection`, without
  that whitespace. A `Content-Length` that is no decimal number within `UInt64`
  raises `InvalidResponseError` with the message `The HTTP/1.1 response's
  Content-Length is invalid` on every supported Crystal; the message was
  `The HTTP/1.1 response head is malformed:` followed by the stdlib's own
  words, which differ between Crystal versions. A response head the server cuts off raises `ConnectionLostError`
  wherever the cut falls, also inside the status line (which raised
  `InvalidResponseError`), and the message says what had arrived: part of a
  status line, an interim response alone, or part of a header section. When
  the client shut the connection down, by its own `close` or for an abandoned
  request, the message names the client (#2354).
- An app that installs Amber gets 1,827 files (19 MB) instead of 85,283
  (610 MB). Round 28's raw benchmark results left the repository for one
  archive on the `v2.0.0-beta.24` release, with its SHA-256 committed.
  `benchmarks/digitalocean/round28/harness/fetch_raw_results.rb` puts them
  back. Decision record 0079 (#2329).
- CI fails when the repository tracks 5,000 files or more, or when the files a
  pull request adds total 20 MB or more.
- The guides pin Grant 0.32.4, which repairs a fault that could lose saved rows
  in a SQLite file.
- New specs cover CSRF tokens, uploads, the HTTP/2-only listener and long
  UNIX socket paths, and the [RFC map](docs/rfc-map.md) cites them (#2334,
  #2335, #2337, #2342, #2345, #2346, #2348, #2351, #2368, #2376, #2377, #2379,
  #2381, #2382, #2386). They change nothing in `src/`.

### Upgrade notes

- A schema that inherits from another schema now refuses what its parent
  refuses. Look at each class that inherits from one of your own schemas:
  - Lines that repeat the parent's fields can go. They still work.
  - Repeated `validate`, `validates`, `validates_if`, `requires_together` and
    `requires_one_of` lines have to go: they run twice and report their error
    twice.
  - The rule holds for `response_schema` too. An answer that lacks a field the
    parent requires, or has a key that a closed parent does not know, was a
    200 and is now a 500 `response_schema_mismatch`.
  - A field that the subclass may leave out is declared again without
    `required: true`.
  - A subclass that takes unknown keys under a closed parent says
    `additional_properties true`.
  - It serves the parent's content types too. A new `content_type` adds to them.
  - Code that read a schema's class variables, such as `@@fields`, calls the
    class method of the same name. The class variables are gone.

  See the [schema guide](docs/guides/schema-api.md#inherit-from-another-schema).
- A client or a test that reads the message of a 500 now gets "The server
  could not answer this request." and a request id. Raise
  `Amber::Exceptions::BadRequest` or `Forbidden` for a text the client should
  see. Their messages are still sent.
- The rule covers every environment except `development`, `test` included. A
  spec that checked the message of a 500 checks the status, or the log with
  `Log.capture`.
- Set `AMBER_ENV` on every server that others can reach. Amber runs in
  development without it, and development pages show the exception.
- An application's own `internal_server_error` works as before. If it prints
  `@ex.message`, show `request_id` in its place.
- An application that replaced the private `response_format` of
  `Amber::Controller::Error` for all its pages defines `internal_server_error`
  as well. The 500 page no longer goes through `response_format`.
- A schema answer to a request error of 500 or above, such as a COSE request
  without a key provider (503), shows the fixed text in `errors[0].message`.
  `code` and `field` stay, and `meta` is new.
- A client that sends JSON in another encoding, such as Latin-1, to a schema
  route gets a 400. JSON between systems is UTF-8.
- A registered body parser says that a body is malformed. Until now any
  exception of its library did, and now that is a 500. Rescue the library's
  syntax error and raise `Amber::Schema::MalformedBodyError.new(error.message,
  cause: error)`. For `Mica::XML::Fields.read`, rescue `Mica::Error`. To send
  the client a text of your own, raise `Amber::Schema::RequestParseError` with
  it. `JSON::ParseException`, `XML::Error` and the errors of
  `Compress::Gzip`, `Compress::Zlib` and `Compress::Deflate` need no rescue.
  See the [schema guide](docs/guides/schema-api.md#opt-in-request-body-parsers).
- A parser that raises `ArgumentError` or `IO::EOFError` for a malformed body
  does the same. An `IO::EOFError` from reading the body itself stays a 400.
- `JSONParser.parse_string` needs no rescue in a registered body parser. Code
  that rescues `Amber::Schema::SchemaDefinitionError` around it rescues
  `Amber::Schema::MalformedBodyError` instead. The message starts with
  "Invalid JSON:", without "Schema definition error:" before it.
- A log backend that looks at the class of an exception can meet
  `Amber::Support::LoggedException`. It stands in for an exception when its
  message, or that of one of its causes, holds a control character, and shows
  the messages with escapes. The exception that was raised is its `original`:
  `exception = exception.original if exception.is_a?(Amber::Support::LoggedException)`.
  Its `cause` stands for the original's cause in the same way. The messages of
  `original` are as they were raised, so escape them before you write them.
- The text of a 400 for a malformed multipart body ends in a request id. The
  detail, such as "no name field", is in the log.
- `link_back` links to `#` for a visitor who came from another host, a
  subdomain included. Pass `allow_other_host: true` where a link back to other
  sites is wanted. Behind a proxy, pass the public `Host` on to Amber.
- `redirect_back` without a `fallback_location` answers 400 where it answered
  500 for a `Referer` that RFC 9110 does not allow. A `rescue` of
  `Amber::Exceptions::Controller::Redirect` still catches it. Give each
  `redirect_back` a `fallback_location`, so that no visitor sees either.

## 2.0.0-beta.24 (2026-12-22)

A security release on top of beta.23, with the same dependency pins. An app on
beta.23 changes one line in `shard.yml` and adds `allow_other_host: true` to
each redirect to another site; see
[the release notes](RELEASE_NOTES_V2_BETA24.md).

### Security

- `redirect_to` and `redirect_back` keep the browser on the request's own
  host unless the call passes `allow_other_host: true`, so a location from the
  request can't send a visitor to another site (GHSA-2rf3-3xfm-hcvj, reported
  by @sivaprasathl57-ctrl).
- `regenerate_session!` drops the session's CSRF token, so a token handed out
  before sign-in is refused after it (GHSA-9hq8-6927-x3x7, reported by
  @zohuyhieuzo03).
- The `Logger` pipe writes control characters in request values as visible
  escapes, so a request can't add false lines to the log
  (GHSA-r6gj-4whp-vmwx).

### Added

- `redirect_back(fallback_location: "/pets")` names the page to use when the
  `Referer` header is missing, empty or refused.

### Changed

- `redirect_to` and `redirect_back` keep the browser on the request's own
  host by default: a path, a relative reference such as `?page=2`, or an
  `http` or `https` URL with the request's host and port. A redirect to
  another host needs `allow_other_host: true`. Decision record 0078.
- Both refuse an empty location, a scheme other than `http` and `https`, a
  control character and a malformed URL, with the option too. A refusal
  raises `Amber::Exceptions::Controller::Redirect`.
- The release checklist asks for security fixes that are still private and
  stops a release while one of them is waiting for it
  (`scripts/check_private_fixes.rb`).
- The installation, first-app and migration guides no longer speak of beta.23
  as a coming release, and they pin Grant 0.32.2.

### Upgrade notes

- Redirects to another host need `allow_other_host: true`, for example to a
  login provider or a payment page:
  `redirect_to "https://login.example/authorize", allow_other_host: true`.
  Leave the option out where the location comes from the request, such as
  `params["next"]`. A redirect from `https` to `http` on the same host needs
  it as well.
- A subdomain counts as another host. A redirect from `example.com` to
  `app.example.com` needs `allow_other_host: true`.
- A refusal that the application does not rescue answers `500`. In a sign-in
  action it also leaves the visitor signed out, and with the adapter session
  store the old session's data is lost. Rescue
  `Amber::Exceptions::Controller::Redirect` where the location comes from the
  request, and redirect to a page of your own.
- `redirect_back` refuses a `Referer` from another host. Give it a
  `fallback_location`.
- A location with a line break or another control character raises
  `Amber::Exceptions::Controller::Redirect`. A line break raised
  `ArgumentError` before, so change a `rescue ArgumentError` around
  `redirect_to`.
- Behind a proxy, pass the public `Host` on to Amber. An absolute URL to
  your own site is compared with it. List a proxy that ends TLS on another
  machine in `server.trusted_proxies`, or Amber cannot refuse a redirect from
  `https` to `http`.
- A page that signs in with a script and stays open needs a fresh CSRF token
  before its next post, because `regenerate_session!` drops the old one.
- A tool that reads the `Logger` pipe's debug lines finds a tab or a line break
  in a value as `\t` or `\n`.

## 2.0.0-beta.23 (2026-12-20)

Upgrading from beta.22? Start with [the migration tables and linked specs](RELEASE_NOTES_V2_BETA23.md#upgrade-notes).
Check your compiler, Mica pins and deployed environment files before changing application code.

### Added

- Read a nested JSON request as a serializable type with `params.json_as(Order)`.
  Fetch repeated uploads with `params.files.get_all("photo")` (#1897, #1901).
- The guides cover HTTP/1.1 (#2293), cookies and sessions (#2321), WebSockets
  over HTTP/2 (#2297), the HTTP/2 server (#2294) and client (#2295), file
  uploads (#2296) and security headers, CORS and CSRF (#2380).

### Changed

- Crystal 1.22.0 is the minimum. Amber pins Mica 0.10.6 and retains Beryl
  0.2.10 (#2300, #2301).
- JSON helpers take a type. Channel and pub/sub callbacks receive
  `Amber::WebSockets::Message`. Server capacities and byte counts use unsigned
  types (#2170, #2176, #2133, #2134, #2138).
- Job workers drain ready work immediately. The memory adapter bounds pending
  work and retained results. SMTP has separate timeouts for connecting,
  reading, writing and accepting DATA (#2241, #2122, #2165, #2303).
- Amber distinguishes 404, 405 and 501, negotiates formats by weight, and
  varies data and error responses by Accept (#1904, #2041, #2299, #2312).

### Fixed

- Nested resource routes retain their parent path, parameter validation
  returns 400 and UUID and timestamp coercion follow their declared formats
  (#2244, #1893, #2234, #2313).
- HTTP responses respect committed lengths. Stream resets return HTTP/2
  credit and shutdown ends pending protocol reads (#1973, #2033, #2080,
  #2086, #1934, #2245).
- Plain and permanent cookies round-trip encoded values. A dead job leaves
  no runnable copy. Mail headers and attachments are isolated for each
  message (#2304, #2210, #2227, #2110).

### Security

- Cookie limits count name and encoded value together. HSTS, framing policy
  and trusted proxy prefixes are validated. CONNECT requires a CSRF token
  (#2236, #1894, #1891, #1917, #1904).
- On unsafe requests, the CSRF pipe checks the browser origin before the
  token. A failed origin check returns 403 even with a valid token.
  List trusted exceptions in `csrf.trusted_origins`, which defaults to
  an empty list (#2291).
- HTTP/1 rejects ambiguous request framing and HTTP/2 checks outbound fields
  before transmission (#2131, #2290, #2301).

### Upgrade notes

- After tagging, replace old selectors in `shard.yml` with Amber 2.0.0-beta.23,
  Grant 0.32.1 and asset_pipeline 0.44.2. All three pin Mica 0.10.6 (#2301, #2331).
  Grant requires crystal-db 0.15.0. [MySQL apps using Grant](RELEASE_NOTES_V2_BETA23.md#mysql-apps)
  must also move to crystal-mysql 0.22.0 and include `mysql` in the update.
  Run `minecart update amber grant asset_pipeline`, omitting unused shards.
  Check the [versions and checksums](RELEASE_NOTES_V2_BETA23.md#apps-with-grant-or-asset_pipeline),
  commit `shard.lock` and use `minecart install --frozen` thereafter.
- Deploy an environment file outside development and test. When setting
  `AMBER_ROOT`, use a directory the process can read and enter (#2228, #2231).
- See the [known open items](RELEASE_NOTES_V2_BETA23.md#known-open-items)
  for gaps in the [RFC map](docs/rfc-map.md) (#2318). Omit default ports
  in `websockets.allowed_origins` to match browser origins (#2327).

## 2.0.0-beta.22 (2026-12-13)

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
they were in beta.21. Notes: `RELEASE_NOTES_V2_BETA22.md`.

### Added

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

### Session handling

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

### Changed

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

### Fixed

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

### Changes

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

### Upgrade notes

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

## 2.0.0-beta.21 (2026-12-08)

Amber 2.0.0-beta.21 fixes two security issues, described under "Security",
and carries ten pull requests from @renich: schema, router, Markdown,
OpenAPI, mailer, configuration, testing and documentation fixes, some with
upgrade notes. It moves to Mica 0.10.3 and Grant 0.31.2; Beryl 0.2.10 and
crystal-mysql 0.21.1 stay as they were in beta.20. Amber CLI 2.0.22
still pins 2.0.0-beta.19. Notes: `RELEASE_NOTES_V2_BETA21.md`.

### Security

This release fixes two security issues in the Amber V2 betas. We recommend every
V2 app update.

#### Cookies could be signed with an empty key

**Affected:** apps on 2.0.0-beta.1 to 2.0.0-beta.20 whose `secret_key_base` is missing or
blank, or whose `previous_secrets` holds a blank entry. An app made with `amber new` is
affected in production unless `AMBER_SERVER_SECRET_KEY_BASE` or `server.secret_key_base`
was set. With a nested (V2) settings file, a variable that is set but blank also counts,
even when the file has a secret.

Amber signed and encrypted cookies with the empty key. Anyone who could reach the app,
with no account, could forge a session cookie and act as any user, including an
administrator, when the app keeps its login in the session cookie (the default). They
could also read an encrypted cookie they had obtained.

In beta.21 an empty key is never used. In production the server does not start without a
`secret_key_base`; in other environments each process uses a random one and logs a warning.

**What to do:**

1. If the secret is missing or blank, run `openssl rand -hex 32` once and set the result as
   `AMBER_SERVER_SECRET_KEY_BASE`, the same value for every process and host of the app.
   - Before this update, an app with a flat (V1) settings file (one with no `server:`
     section), or with no settings file, ignores that variable: set `secret_key_base` in
     the file, or `settings.secret_key_base` in code.
   - A secret assigned in code wins over the file and the variable. If your code assigns
     `settings.secret_key_base`, make sure the value is not blank, or remove the line.
     Before this update, cookies ignored `settings.server.secret_key_base` assigned in
     code: assign `settings.secret_key_base` instead.
   - If the file has a good secret and only the variable is blank, remove the variable.
   - A value copied from Amber's guides is public: treat it as missing, and replace it
     where it is set.
   - An app whose cookies already use a good secret keeps it.
2. Remove any blank entry, and any value copied from Amber's guides, from
   `previous_secrets`.
3. Update to beta.21. If you cannot update yet, do steps 1 and 2 now and restart every
   process.
4. Everyone signs in again once when the key changes. Then review recent account and
   administrator activity.

Read the `secret_key_base` upgrade notes under "Changes" first if the app signs links or
stores encrypted values.

#### A chunked request body could be read as two requests (request smuggling)

**Affected:** apps on every 2.0.0 beta before this one, with default settings, built with
Crystal before 1.22.3, when an action or a pipe such as CSRF reads a chunked body.

Crystal before 1.22.3 accepts a line in a chunked body's framing that ends in a line feed
alone. Behind a proxy that shares one connection between visitors and forwards such a body
unchanged, part of one visitor's body could run as a separate request. beta.21 brings
Crystal 1.22.3's strict reader to apps built with any earlier Crystal that Amber supports,
1.22.0 to 1.22.2 included: the read fails and the connection closes.

**What to do:** update to beta.21 and rebuild the app. Your Crystal version can stay as it is.
If you cannot update Amber yet, building with Crystal 1.22.3 refuses these lines too.

**Behavior change on Crystal before 1.22.3:** chunk sizes, chunk extensions and line endings
are checked strictly. `HTTP::Client` uses the same reader, so it raises `IO::Error` for a
chunked response that breaks these rules.

### Changes

- **Mica 0.10.3 and Grant 0.31.2.** With Mica 0.10.2, a program that uses
  `Mica::Deflate::CRC32` built its CRC-32 tables with the CRC-32
  instructions at startup, so it stopped with SIGILL on an ARMv8.0 arm64
  processor without the optional CRC extension. Mica 0.10.3 builds the same
  tables without those instructions; output and speed are unchanged. Grant
  0.31.2 moves to the same Mica and changes nothing else. Upgrade note: an
  app that lists `mica` moves it to 0.10.3, and an app on asset_pipeline
  0.42.0 moves to asset_pipeline 0.42.1, which uses Mica 0.10.3.

- **`secret_key_base`: settings and upgrade notes for the cookie key fix.**
  - A custom server built with `Amber::Server::BuildHTTPServer` gets the same
    start check and warning.
  - "Remember me" cookies, carts and flash messages kept in cookies are lost
    when the key changes, and a form opened before the update fails its CSRF
    check once. In a rolling deploy, the old processes accept forged cookies
    until the last one stops.
  - `AMBER_SERVER_SECRET_KEY_BASE` also fills a missing secret for a flat
    settings file or no file, and a blank variable no longer clears the
    secret in the file.
  - A blank entry in `previous_secrets` is ignored.
  - Upgrade notes:
    - `MessageVerifier.new` and `MessageEncryptor.new` raise `ArgumentError`
      for a blank secret. Read the secret from `settings.secret_key_base`;
      `settings.server.secret_key_base` can be blank.
    - A blank `AMBER_ENCRYPTION_KEY` counts as not set, so the key comes from
      `.encryption_key`; with no key there either, Amber raises
      `EncryptionKeyMissing`, which names both. Before you update, open a
      settings file written with an empty key with
      `Amber::Support::FileEncryptor.read` on the old Amber version, then
      encrypt it again with a real key. `amber encrypt` cannot open it: it
      refuses keys under 32 bytes.
    - Links, tokens and stored values the app signed or encrypted with the
      empty key no longer verify or decrypt. Re-encrypt stored values with
      the new secret before you update.
    - `server.validate!` refuses a production secret made only of spaces.

- **`Amber::Testing` helpers and the testing guide work as documented
  (#1570).** `ContextBuilder#header` keeps earlier values for the same
  header name with `@headers.add` instead of overwriting them, so
  `json_body` followed by `header("Content-Type", ...)` sends two values.
  `TestWebSocket` and `create_test_socket` route registered socket paths
  through `Amber::Server.handler` so route constraints and the handshake
  checks run as in production, leave `Amber::Server.router.socket_routes`
  unchanged, accept an explicit `socket_class`, forward the full path and
  query string, and synchronize `list_of_received_messages` so it returns
  a copy. `build_controller` accepts both `(Controller, :action, method,
  path)` and `(Controller, method, path)`. `require "amber/testing"` now
  loads Amber and `http/web_socket` itself, and `docs/guides/testing.md`
  includes helper modules at the top level with a runnable WebSocket
  channel example.
  Thanks to @renich (#1592).

- **OpenAPI documents emit unique `operationId`s, body `source_name`
  wire keys, and merged `dependentRequired` lists (#1564).**
  `Amber::Schema::OpenAPI.generate` now prefixes each `operationId` with
  its lowercase HTTP verb such as `get_PetController_index` and
  `head_PetController_index`, and appends a numeric suffix such as `_2`
  when multiple paths share the same verb, controller, and action.
  Request-body component `properties`, `required`, `dependentRequired`,
  and `allOf` references now use each body field's non-empty
  `source_name` wire key to match runtime parsing. Multiple
  `requires_together` groups sharing a field now merge and deduplicate
  into `dependentRequired` instead of overwriting earlier groups, and
  single-field groups omit empty dependency lists.
  - Upgrade note: generated OpenAPI `operationId` values now include the
    lowercase HTTP verb prefix, such as `get_UsersController_index`
    instead of `UsersController_index`. Update generated clients or
    snapshots that pin exact `operationId` strings.
  Thanks to @renich (#1615).

- **Documentation and migration guide compile and runtime fixes (#1572).**
  Updated `docs/migration-guide.md` to keep the block parameter on
  `Amber::Server.configure` for settings mutations, implement all abstract
  `Amber::Adapters::SessionAdapter` methods and `store: "adapter"` in the
  `RedisSessionAdapter` example, and fix ECR form syntax; updated
  `docs/guides/configuration.md` and `RetirableRequestBody` docs to unwrap
  `RequestBodyWithDeadline` before `RetirableRequestBody`; replaced broken ECR
  `form_for` syntax in `docs/guides/action-helpers.md`; and synced the pinned
  `mica` version in `docs/guides/performance.md` and `docs/guides/schema-api.md`
  with `shard.yml`.
  Thanks to @renich (#1620).

- **Router introspection, namespaced WebSockets, and parameter
  substitution work consistently (#1556).** Auto-registered companion
  `HEAD` and `OPTIONS` routes no longer overwrite primary route metadata
  in `Router#all_routes` or `Router#match_by_controller_action`.
  `websocket` declarations inside `namespace`, scoped `routes`, and
  URL-based `api_version` blocks now prepend the enclosing scope in both
  `Amber::DSL::Router` and `Amber::DSL::SchemaRouter`.
  `Route#substitute_keys_in_path` now scans parameter placeholders in a
  single pass on full identifier boundaries so `:id` does not corrupt
  `:id_type` or re-scan substituted values. `docs/guides/routing.md` now
  documents `all_routes`, `route_table`, and `RoutePrinter.print_routes`
  instead of the nonexistent `route_list`.
  - Route parameter names may hold any character the router accepts:
    `redirect_to` fills `/posts/:post-id`, `/:2fa`, `/:año` and both
    placeholders of `/:year-:month`.
  - Upgrade note: socket URLs move. `websocket "/chat", ChatSocket` inside
    `namespace "/admin"` was served at `/chat` and is now served at
    `/admin/chat`; inside `api_version "v1"` it moves from `/chat` to
    `/v1/chat`. Update the URL your clients connect to, or move the
    `websocket` line out of the block to keep the old one. A path that
    repeats the prefix (`websocket "/admin/chat"` inside
    `namespace "/admin"`) should drop it.

  Thanks to @renich (#1621).

- **`Amber::Markdown` collects multiple footnotes, fixes TOC anchors and
  empty headings, honors `gfm: false`, aligns table header columns, and
  fixes `advance_next_nonspace` (#1569).** Footnote definitions are now
  collected after walking paragraph nodes so unlinking the first
  definition no longer aborts traversal. Heading anchors and TOC entries
  now extract full plain text across formatted and inline-code children,
  handle empty headings without raising `NilAssertionError`, and
  `to_html_with_toc` enables heading anchors automatically without
  mutating the caller's `Options`. `Options#gfm` now defaults to `true`
  to match existing rendering behavior and disables tables,
  strikethrough, task lists, and bare URL autolinks when set to `false`.
  Table header rows truncate extra columns to match the separator row,
  `Parser::Block#advance_next_nonspace` assigns `@column =
  @next_nonspace_column`, and `docs/guides/markdown.md` documents the
  `render_markdown` controller helper.
  - Upgrade note: `Amber::Markdown.to_html_with_toc` now emits heading
    anchor elements inside headings in `:html` so `:toc` links resolve
    by default. `Amber::Markdown::Options#gfm` now defaults to `true`
    and actively gates GFM extensions when set to `false`.
  - Link definitions on the lines right after a footnote definition resolve,
    after one-word and longer footnotes.
  - Upgrade note: a table header row with more cells than its separator row
    rendered every cell and now renders as many as the separator row has.
    Text after a tab-indented `>` had extra leading spaces and no longer
    does.

  Thanks to @renich (#1622).

- **Schema form and multipart parsers preserve nested arrays, repeated
  multipart fields, and compile `JSONParser.parse_multipart` (#1563).**
  `QueryParser` and `JSONParser` now nest bracketed array keys such as
  `user[tags][]`, `items[0][name]`, and `items[0][tags][]` cleanly while
  enforcing `max_nesting_depth` including the trailing `[]` array level.
  `Amber::Router::Params` caches multi-value multipart entries via
  `multipart_form_params` and `fetch_all` so repeated fields such as
  `tags[]=ruby` and `tags[]=crystal` are preserved through
  `ParserRegistry.parse_request` and `MultipartParser.parse_router_params`.
  `JSONParser.parse_multipart` now reads `HTTP::FormData::Part` bodies
  through `ParamBudget#read_file` instead of calling non-existent
  `IO#size`, and adds an `HTTP::Request` overload delegating to
  `MultipartParser.parse_multipart_request`.
  - A repeated multipart field keeps an earlier empty value: `tags[]=` then
    `tags[]=ruby` gives `["", "ruby"]`.
  - Upgrade note: in schema form data, `items[0][name]=alice` gave the object
    `{"items": {"0": {"name": "alice"}}}` and now gives the array
    `{"items": [{"name": "alice"}]}`; `user[tags][]=ruby` gave the flat key
    `user[tags]` and now nests `tags` under `user`. `Params#fetch_all` on a
    multipart request returned `[]` for a body field and now returns its
    values.
  - Upgrade note: a form keyed by record id, such as `items[1234][name]=x`,
    gave an object and now answers 400, because the number is read as an array
    index. An index above `max_array_index` (100) is refused, and so is one
    more than `max_array_index_gap` (32) past the end of the array, so a first
    index above 32 fails.

  Thanks to @renich (#1623).

- **Schema time coercion, Int64 validators, null presence groups, GET media-type checks, response negotiation, and file `min_size` enforce their contracts (#1562).**
  `TypeCoercion.coerce` for `Time` now parses RFC 3339 and ISO 8601 timestamps
  with subsecond precision instead of truncating to midnight, and `TypeCoercion`,
  `Validator::Format`, and `Definition` reject invalid times and trailing text on
  `date`, `time`, and `iso8601`/`datetime` values via single-pass checks in
  `Amber::Support::TextFormats`; `Validator::Range`, `Min`, `Max`, and `Enum`
  use `as_i64` without `OverflowError` outside `Int32`; `requires_together` and
  `requires_one_of` treat JSON `null` as absent; bodyless requests with empty
  `IO::Memory` or `Content-Length: 0` and no `Content-Type` header no longer
  fail with HTTP `415`; `respond_with` returns `406` when `Accept` rejects all
  declared response schema types including `q=0` and defaults to the declared
  media type such as `application/cbor` when `Accept` is omitted or blank; and
  file fields declaring only `min_size:` now run `FileUploadValidator`.
  - A `Time` field still accepts dates without leading zeros (`1/5/2026`).
  - Upgrade notes:
    - `format: "date"` accepted `2026-1-5`, which is now a validation error;
      send `2026-01-05`.
    - A `Time` field given a date and time with a `T` and no zone
      (`2026-01-15T10:30:00`, or `2026-01-15T10:30` from a browser's
      `datetime-local` field) kept only the date, at midnight. It now keeps
      the time, read as UTC.
    - A `Time` field read `2026-01-15 10:30:00 +0200` as 10:30 UTC and now
      reads it as 08:30 UTC.
    - `respond_with` answered 200 with JSON when `Accept` named no type the
      response schema offers, and now answers 406.

  Thanks to @renich (#1625).

- **Schema DSL, typed collection getters, conditional branches, and response
  helpers compile and enforce their contracts (#1561).** Typed `Hash(String, T)`
  and `Array(T)` field getters now decode `Int32`, `UUID`, `Time`, `JSON::Any`,
  and nested collection elements consistently; `DSL#array` defaults to
  `Array(::JSON::Any)` with matching `TypeCoercion` support; `field` accepts
  array, tuple, hash, and named-tuple `default:` literals; `when_field` and
  `when_present` allow fields without named arguments, accept `null` on
  inactive branches, and reject `null` on active required branches; `validate`
  block form and `from_query`/`from_path`/`from_body`/`from_header` blocks
  expand cleanly without shadowing `field`; `uses_*_params?` inspects direct
  field `source:` declarations as well as source blocks; and
  `ControllerIntegration#validation_failed?`, top-level `ValidatedRequest`
  subclasses, `ResponseBuilder#http_status`, `JSONResponse#format_result`, and
  `ErrorFormatter.summarize`/`.to_html` all compile and behave as documented.
  - `ResponseBuilder#http_status` gives a request parse error's own status:
    415 for an unsupported media type, where it gave 400.
  - Upgrade note: `ResponseBuilder#http_status` gave 400 for a missing
    required field and other validation errors and now gives 422. A missing
    field declared with `default: nil` was a validation error and now passes.
    `uses_body_params?` was true only for a schema with a `from_body` block
    and is now true for any schema with a body field.

  Thanks to @renich (#1624).

- **YAML `mailer:` settings and `AMBER_MAILER_*` overrides reach `Amber::Mailer::Configuration`, and custom `DeliveryAdapter`s can be wired (#1566).**
  `Amber::Mailer::Configuration.instance` now initializes lazily from
  `Amber.settings.mailer` via `Configuration.from_settings`, and
  `Amber::Environment::Settings#app_config=` atomically rebuilds it whenever
  `AppConfig#has_mailer_settings?` is true without disturbing code-configured
  instances when no `mailer:` section is present. Applications can wire custom
  `DeliveryAdapter` backends via `config.custom_adapter = adapter` or by
  registering named factories with `Amber::Mailer::Configuration.register_adapter`.
  - `AMBER_MAILER_SMTP_USE_TLS` and `AMBER_MAILER_SMTP_USE_IMPLICIT_TLS` take
    `true`, `1`, `yes`, `false`, `0` or `no` in any letter case. A blank value
    keeps the earlier setting, and any other text stops the boot; both were
    read as `false` before.
  - `mailer.adapter: custom` in YAML works with `config.custom_adapter = ...`
    in an initializer.
  - Upgrade note: the `mailer:` section and the `AMBER_MAILER_*` variables
    were ignored when mail was sent and now take effect, so check them before
    you update. A `mailer:` section with the `smtp` adapter and an empty host
    or an invalid port now stops the boot, and an adapter name that is not
    registered raises when the mailer configuration is first used.
  - Upgrade note: code in `Configuration.configure` wins only for the fields
    it sets. An app that sets the host and password in code and leaves
    `use_tls` alone had the code default, `true`, and now takes
    `use_tls: false` from its YAML when the file says so.
  - Settings files in the flat V1 format still ignore the `mailer:` section
    and the `AMBER_MAILER_*` variables.

  Thanks to @renich (#1626).

- **Configuration loader, settings sync, `EnvOverride`, `CredentialsDirectory`, and `BuildHTTPServer` fixes (#1568).**
  `Amber::Environment::Loader#detect_format` now treats empty, comment-only, and
  non-mapping YAML as V1 instead of crashing on `Nil`; `Amber::Environment::Settings`
  keeps flat server properties synchronized with `settings.server` and preserves
  `logging.colorize: false` in V1-to-V2 conversion; `SectionField.write_every_field`
  serializes nilable collection element types such as `Hash(String, String?)` so
  `EnvOverride` reaches absent custom sections; `CredentialsDirectory` classifies
  UNIX domain sockets as `CredentialNotARegularFile` or
  `CredentialsDirectoryNotFound`; and `ServerConfig#check_connection_settings!`
  validates `request_slots` so `BuildHTTPServer` rejects invalid slot settings.
  - Upgrade notes:
    - Values assigned in code to `settings.server` (`host`, `port`,
      `port_reuse`, `process_count`, `ssl.key_file`, `ssl.cert_file`,
      `secret_key_base`) were ignored by the server and now take effect. An
      app that set the secret this way signs cookies with the new value, so
      its users sign in again once.
    - A config assigned with `settings.app_config = config` now also supplies
      the host, port, process count and TLS files the server uses. When it
      has no `secret_key_base`, the secret configured before stays in use.
    - Invalid `server.request_slots` values in YAML or
      `AMBER_SERVER_REQUEST_SLOTS_*` were accepted and now stop the server at
      start, as does `enabled: true` on Crystal before 1.22.
    - A UNIX socket in place of a credential file raised
      `CredentialUnreadable` and now raises `CredentialNotARegularFile`; in
      place of the directory it raised `CredentialsDirectoryUnreadable` and
      now raises `CredentialsDirectoryNotFound`. `CredentialsError` covers
      all four.
    - `logging.colorize: false` in a flat file was ignored by
      `settings.logging_v2` and now applies.

  Thanks to @renich (#1628).

- **A contributor process for Amber V2.** `.github/CONTRIBUTING.md` now
  covers reading an issue's thread before starting, claiming work (a `/claim`
  comment), sizing, and how review works. New with it: a pull request
  template, `SECURITY.md` (report through GitHub private vulnerability
  reporting), `MAINTAINERS.md` (a change to a path `SECURITY.md` lists merges
  only with a listed maintainer's recorded approval), `AGENTS.md`, a root
  `CONTRIBUTING.md`, `docs/decisions/`, and the review rules as data in
  `docs/contributing/review_rules.yml`. Six optional skills under
  `.claude/skills/` cover each step, from opening an issue to re-review.
- **Issues open from three forms: bug, feature or change, and task.** The
  forms keep an issue short, require what is wrong and what done looks like
  (checks a contributor can run), and fold the depth into a companion for
  agents. Blank issues are off, and security reports go to private
  vulnerability reporting. The `file-issue` skill walks through it.
- **Applications receive one new line in `CLAUDE.md`.** Amber's root
  `CLAUDE.md` ships into applications, and it gains one line of links to
  `AGENTS.md` and the contribution skills, for people and agents who open an
  issue on Amber or change Amber itself. `shard.yml`'s `ai_docs.exclude`
  keeps the contributor skills and `AGENTS.md` out of what Minecart installs.

- **Claims are automated, and pull requests show what is missing.** A `/claim`
  comment assigns the issue and adds the `claimed` label, `/release` gives it
  back, and a daily workflow asks quiet holders after 7 days and releases the
  claim 7 days after an unanswered question. Five statuses on every pull
  request to `v2-dev`
  (`contributor-process/description`, `issue-linked`, `issue-claimed`,
  `author-gate`, `maintainer-review`) tell a contributor what is still
  missing. They are information: reviews and a maintainer's approval decide a
  merge. A maintainer's own agent may post the maintainer's `Approved:` comment
  after a fresh independent review finds no MAJOR, and the comment says so.
  New issues and first-time contributors' pull requests get one comment naming
  the next step. Nothing in this entry ships into applications.

Thank you to Renich Bon Ciric (@renich) for the ten pull requests in this
release: #1592, #1615, #1620, #1621, #1622, #1623, #1624, #1625, #1626 and
#1628.

## 2.0.0-beta.20 (2026-12-08)

Amber 2.0.0-beta.20 moves to Beryl 0.2.10 and Mica 0.10.2. Grant 0.31.1 is
the Grant release that pairs with this beta, and crystal-mysql 0.21.1 the
MySQL driver release. It also carries the routing, controller, flash,
`Accept` and jobs fixes below, some with upgrade notes, and the
security fixes under "Security". Amber CLI 2.0.22 still
pins 2.0.0-beta.19. Notes: `RELEASE_NOTES_V2_BETA20.md`.

### Security

This release fixes security issues in the Amber V2 betas. We recommend every
V2 app update. If you cannot update at once, the notes below give a stopgap
where there is one.

#### A request could be read as two (request smuggling)

**Affected:** apps built with Crystal 1.20.x (1.20.0, 1.20.1, 1.20.2, 1.20.3) or
1.21.0 - on 2.0.0-beta.19 by default, and on 2.0.0-beta.18 when the app sets a
connection timeout.
On 2.0.0-beta.11 and earlier, the same Crystal versions also read an unread gzip or
deflate body as the next request, with default settings; update to beta.20.
Apps built with crystal-alpha 1.22.3 do not have this unread-body problem.

When an action did not read a request's body, the standard library's HTTP/1.1 loop on
Crystal 1.20.0 to 1.20.3 and 1.21.0 kept the connection open and read that body as the
next request. Behind a proxy that shares one connection between visitors, one visitor's
request could be attributed to another. In beta.20 the connection is closed instead
(#1619).

On Crystal 1.20.x and 1.21.0 that loop checks the body only after the handler. beta.19
turned connection deadlines on by default, which is what exposed this; beta.18 reaches the same
code only when an app sets a connection timeout (they default to off there).

**What to do:** update to beta.20, and build with Crystal 1.22.3 or later, which carries
further HTTP fixes. If you cannot update yet, set `keep_alive_timeout_seconds: 0` (and the
other connection timeouts, if your app sets any) in your server config. That stopgap gives
up idle-connection reaping, and it does not cover an app that turns on
`params.accepts_encoded_request_bodies` or that replaces `request.body` itself.

**A refused WebSocket upgrade:** on the same Crystal versions, and in the same two betas
(beta.19 by default, beta.18 when the app sets a connection timeout), a WebSocket upgrade
request that carried a gzip or deflate body was refused with a 400, but the connection
stayed open and the standard library's loop read that body as the next request. In beta.20
the 400 says `Connection: close` and the connection is closed. The stopgap above covers
this case too, with the same limits.

**Headers Crystal misread:** Crystal before 1.22 builds a request body only when
`Transfer-Encoding` is exactly `chunked`, and keeps a header name with a space before its
colon (`Content-Length :`) as a different header. The body's bytes could then stay on the
connection and be read as the next request. This affects every 2.0.0 beta before this one,
with default settings, on Crystal before 1.22, including 1.21.1. beta.20 answers such a
request with a 501 or a 400 and closes the connection; building with Crystal 1.22.3 or
later covers this too. A chunked body whose trailer holds a control character had the same
effect; beta.20 treats it as a failed read, as Crystal 1.22.3 does. The stopgap above does
not cover these cases.

**Behavior changes on Crystal before 1.22:** a request with a header name that is not a
token gets a 400, folded header lines and lines without a colon included, and
`HTTP::Client` raises `IO::Error` when a chunked response has an invalid trailer. Crystal
1.22.3 also refuses both.

**One narrower case:** an app that turns on `params.accepts_encoded_request_bodies` and,
on the same Crystal versions, leaves a gzip or deflate body unread is not covered by the
stopgap above, because the standard library replaces such a body with a decompressing
reader the loop does not recognize. beta.20 closes that connection too, whatever answers
the request, including an answer that resets the response's headers such as
`respond_with_status` (#1629). Apps that cannot take the release should set
`response.headers["Connection"] = "close"` when they answer such requests, as Amber's
default 415 response does, and set it after any call to `respond_with_status`, which
clears the headers set before it.

#### Signing out did not clear a server-side session

**Affected:** apps using a server-side session store (`adapter`, e.g. Redis or a
database) that sign a visitor out by setting the session key to `nil`
(`session[:user_id] = nil`). The default signed-cookie session store is not affected.

Setting a key to `nil` stored an empty value instead of removing it, so a check such as
`if session["user_id"]?` still treated the visitor as signed in. `session.destroy`
always signed out correctly.

**What to do:** update to beta.20. On a persistent store, clear sessions that already
hold an empty value once on upgrade (delete the empty `user_id` field, or end all
sessions).

#### A small request could make the server do outsized work

**Affected:** `Range` requests and `Connection` parsing — every 2.0.0 beta before this one.
Cookie parsing — beta.10 to beta.19. `Accept` versioning — beta.19.

Certain request headers were parsed in a way where a short, crafted header cost the
server disproportionate CPU, and a crafted `Range` header could make it send far more
data than the file holds. All four now parse in time proportional to their length, and
one `Range` request is bounded.

**Behavior changes:** a `Connection` header must now spell `upgrade` as a valid option
(malformed forms no longer trigger a WebSocket upgrade); a `Range` header asking for
more than 100 ranges, or for several ranges that together cover more bytes than the file
holds, now returns the whole file once.

#### A channel could send a message to the wrong room

**Affected:** apps whose WebSocket channels rebroadcast a client's message.

A client's payload could name a topic it had not joined, so a message could reach a room
the sender was not in. A passed topic, or the sender's own room, now decides delivery;
the payload cannot.

**Also:** a WebSocket handshake runs no pipes, so a login pipe does not protect a socket
route — authenticate in the socket's `on_connect`. The guides now say this, with an
example.

### Changes

- **Mica 0.10.2 and Beryl 0.2.10.** Beryl 0.2.10: see its
  [release notes](https://github.com/amberframework/beryl/releases/tag/v0.2.10)
  and security advisory
  [GHSA-wj64-4q29-w3qj](https://github.com/amberframework/beryl/security/advisories/GHSA-wj64-4q29-w3qj).
  Mica 0.10.2: a small HTTP/2 response takes 4 fewer locks, and a received
  DATA frame on the stream used last skips the stream table. Grant 0.31.1
  pins the same two releases, and crystal-mysql 0.21.1 the same Beryl.

- **Header parsing is bounded so a small request cannot make the server do
  outsized work.** `Accept` versioning, and `Connection`, cookie and `Range`
  parsing, now take time proportional to the header's length, and a single
  `Range` request is bounded.
  - **Behavior change:** a `Connection` header must spell `upgrade` as a whole
    option to trigger a WebSocket upgrade; a malformed form no longer does.
  - **Behavior change:** a `Range` header asking for more than 100 ranges, or
    for several ranges that together cover more bytes than the file holds, now
    returns the whole file once (RFC 9110, section 14.2).

- **Signing out clears a server-side session.** On a server-side session
  store (`adapter`, e.g. Redis or a database), setting a session key to `nil`
  (`session[:user_id] = nil`) now removes the key instead of storing an empty
  value, so a check such as `if session["user_id"]?` no longer treats a
  signed-out visitor as signed in. The signed-cookie store was not affected,
  and `session.destroy` always signed out correctly.
  - The in-memory session adapter no longer revives an already-expired session
    when its TTL is reset.
  - **Upgrade note:** on a persistent store, clear sessions that already hold
    an empty value once on upgrade: delete the empty `user_id` field, or end
    all sessions.

- **Routing allocates 80 bytes less per request (#1608).** The check that a
  request's method is uppercase ASCII letters, added in 2.0.0-beta.19, reads
  the bytes in place instead of building an iterator. Every method gets the
  same answer as before.

- **Reading `HTTP::Request#method` leaves the request body as it was
  (#1597).** Amber's `method` looks for a `_method` form field, and used to
  replace or drain the body to do it: a form body could not be rewound, and
  a multipart body over 8 MiB, or a chunked one, reached the action empty.
  A body that can be rewound is now the same object at the same position. A
  body that streams is searched only when it can be put back whole: it has
  a `Content-Length` within `params.max_form_body_bytes` (URL-encoded) or
  `params.max_multipart_restore_bytes` (multipart), both 8 MiB by default.
  Any other body is left unread for the action, which reads it through
  `params` or `request.body`. As before, a multipart body over
  `max_multipart_restore_bytes` is read once: after `params` (which the CSRF
  pipe reads) `request.body` is empty.
  - **Changed: `_method` in a large or chunked form.** A `_method` field in
    a multipart body over `max_multipart_restore_bytes`, or in a form body
    sent without a `Content-Length`, no longer chooses the route; the
    request is routed as a POST. Put the method in the query string
    (`action="/photos/1?_method=PATCH"`), send `X-HTTP-Method-Override`, or,
    for a large form with a `Content-Length`, raise
    `params.max_multipart_restore_bytes`. An app that sets it to `0` does
    the same for every multipart form.
  - The size limits hold for a POST form whoever reads it. A body declared
    longer than `max_form_body_bytes` or `max_multipart_body_bytes` is
    answered 400 before it is read, and a body of unknown length is answered
    400 by the read that passes the limit, `request.body` included. This
    now also covers a POST with `_method` in its query string.
  - `method` no longer raises for a form body that breaks a parameter limit
    or is malformed. Routing answers 400 as before.
  - `Amber::HTTP2::Client` sends the method the caller gave, over HTTP/2
    and HTTP/1.1, whatever `_method` field the form holds.

- **Controller filters run in subclasses and stop after a halt; an action
  keeps the body it wrote (#1558).** A subclass runs its parent's
  `before_action` and `after_action` filters as well as its own, and a
  second block in one class adds to the first (each block used to replace
  the filters before it). An empty filter block runs nothing (it raised
  `KeyError`). When a before filter calls `halt!` or `redirect_to`, no
  later filter runs. `halt!(403, "Access denied")` in an action sends
  "Access denied", not "403". `redirect_to` with `params:` joins them to a
  location's existing query string with `&`, and places them before a
  `#fragment`.
  - Upgrade note: an action that writes the response (for example with
    `respond_with`, `halt!` or `redirect_to`) and then returns a different
    value now sends what it wrote, not the returned value.
  - Upgrade note: a parent controller's filters now run in its subclasses.
    Review the filters on `ApplicationController` and other parents: they
    now run for every subclass action they match.
  - Upgrade note: `redirect_back` without a `Referer` header raises
    `Exceptions::Controller::Redirect` (it raised `KeyError`).

- **A route drawn in a namespace keeps its prefix after the block ends
  (#1585, #1552).** Each route now holds its own copy of the scope it was
  drawn in; before, every route shared one scope, which was empty once
  routes were drawn. This covers `namespace`, `routes :web, "/prefix"` and
  URL-based `api_version`. `NamedRoutes.path`, `router.all_routes`,
  `redirect_to(Controller, :action)` and a controller's `route_scope`
  include the prefix, and the route audit no longer reports namespaced
  routes as `never_matches`. OpenAPI paths include the namespace prefix
  too (the prefix item of #1564). An error raised while drawing a namespace
  no longer leaves its prefix on the routes drawn after it. Contributed by
  Renich Bon Ciric (@renich).

- **Flash accessors treat String and Symbol keys the same way (#1559).**
  `flash.notice`, `flash.alert` and `flash["key"]` mark the message as read
  and return `nil` when it is unset. `keep` carries every message, or the
  one named; `now(:key, value)` compiles; a value written after the old one
  was read is carried to the next request.
  - Upgrade note: `flash.notice`, `flash.alert` and `flash[String]` return
    `String?` (they returned `String` and raised `KeyError` when unset).
    Code such as `flash.notice.upcase` handles `nil` first. ECR output such
    as `<%= flash.notice %>` is unaffected.
  - `merge!` without a block returns the flash store, not the underlying
    Hash.

- **Every `api_version` answers on a path that ends in a response extension
  (#1557).** Header and media-type versions drawn on a path such as
  `/export.json` are tried in drawn order, and the route audit no longer
  reports the later ones as `Duplicate`. A constraint that rejects a request
  is asked once.

- **Schema responses read `Accept` as `respond_with` does, and
  `context.format` always has an answer (#1560).**
  `MimeTypes.get_request_format` still goes by the first media range. It
  answers `"html"` when that is `*/*` or a type with no known extension (it
  returned `nil`), and its return type is `String`. In a schema response, a
  range with a parameter the format is not sent with counts only when no
  other range matches, and plain decimal weights are read to three places. A
  weight above 0 always accepts the type there. `respond_with` with a block
  strips all whitespace around ranges.
  - Upgrade note: code that tested `context.format` for `nil` tests for
    `"html"`. A schema response to
    `Accept: application/cbor;level=1, */*;q=0.5` is now JSON (it was CBOR).

- **`Settings#app_config=` reaches `Amber::Jobs` (#1565).** It rebuilds
  `Amber::Jobs.configuration` from the `jobs:` section it is given, and
  raises `ConfigurationError`, with nothing changed, for a section that
  cannot run. Workers already running keep the configuration they started
  with. `Settings#jobs` returns `Amber::Jobs.configuration`.
  `polling_interval_seconds` and `scheduler_interval_seconds` accept whole
  numbers, and an infinite or oversized interval raises
  `ConfigurationError`. The HTTP/2 and request slots settings in seconds
  also accept a YAML alias (`*interval`) and digit separators (`1_000.5`).
  - Upgrade note: assigning `app_config` replaces jobs settings made earlier
    in code, so call `Amber::Jobs.configure` after it. A config with no
    `jobs:` section and default `jobs` values leaves the jobs configuration
    as it is.

- **Channel messages and `presence_diff` events reach the sockets in the
  room (#1570, #1492).** A message goes to the topic the channel names, or
  to the topic the sender joined; a payload cannot choose the room. A
  channel that called `rebroadcast!` with the message `handle_message`
  received, as the `Channel` doc comment shows, sent it to the channel's
  path (`"chat"`), which no socket joins, and `presence_diff` events went
  there too; both now reach the room. `broadcast!(message, topic)` passes
  *topic* on; it used to drop it. A send that fails on one subscriber's TLS
  connection no longer keeps the message from the others.

  Upgrade note: clients now receive `presence_diff` events on every join
  and leave, including a socket's own `leave`; a client that does not use
  them should ignore that event.

## 2.0.0-beta.19 (2026-12-07)

Amber 2.0.0-beta.19 is a security release. HTTP method names are now
case-sensitive: a request whose method is not uppercase, such as a browser
`fetch()` with `method: "patch"`, matches no route and gets 404. Eleven
security fixes, reported by Renich Bon Ciric (@renich), come with upgrade
notes. The release also fixes header and media-type `api_version` routing
(#1557), `Amber::Jobs` (#1565) and `respond_with` content negotiation
(#1560); runs WebSockets over HTTP/2; and brings an HTTP/2 request and
tunnel close to HTTP/1.1's cost. Amber moves to Mica 0.10.1 and Beryl
0.2.9, and Grant 0.31.0 is the Grant release that pairs with this beta. A
MySQL app moves to crystal-mysql 0.21.0, on Beryl 0.2.9, in the same step.
Amber CLI 2.0.21 still pins 2.0.0-beta.17. Notes:
`RELEASE_NOTES_V2_BETA19.md`.

- **Security hardening release for V2: eleven fixes.**

  ### Security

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

  ### Upgrade notes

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

- **`api_version` blocks on the same path reach every version (#1557).**
  Each `api_version` block with `strategy: :header` or `:media_type` draws
  the same path inside a constraint block, and a request the first-drawn
  route's constraint refused was answered 404, so every later version was
  unreachable. A refused request now falls through to the routes drawn
  after it on the same path (same verb, same path as written), in drawn
  order: the first whose constraint accepts it, or that has none, answers;
  when none does, the answer is 404 as before. A route on another path is
  never tried, and a lookup that does not fall through allocates what it
  did. A path that ends in a response extension (`/export.json`) does not
  fall through yet; the route audit reports the later versions there as
  `Duplicate` errors, and the routing guide states the limit.
  `RouteAudit` no longer reports the second version on a shared path as a
  duplicate.

  `Constraints::Accept.new("application/json")` compiles: without a
  version, the constraint matches the media type, `type/*` for its type
  and `*/*`, and not a suffixed type such as `application/ld+json`. The
  constraint reads each comma-separated entry of the `Accept` header in
  place, ignoring case, and matches the whole media type: the type itself,
  or, with a version, the type followed by a `+suffix`. With a version, `v1` no longer
  matches `application/vnd.myapp.v10+json`, and
  `application/vnd.myapp.v1.compact+json` no longer reaches v1; a
  versioned constraint never matches a wildcard. An entry with `q=0` never
  matches.

- **`Amber::Jobs`: custom adapters, registration, envelopes, dead letters,
  settings and backoff (#1565).**
  - `QueueAdapter#promote_due_jobs` is new and abstract: delayed jobs
    (`enqueue(delay:)`) and retries now reach the adapter through
    `schedule`, and `Scheduler#tick` calls `promote_due_jobs` to move due
    jobs into their queues. **A custom adapter must implement it**; one
    whose `dequeue` already returns due scheduled jobs implements it as an
    empty method. The compiler reports an adapter that lacks it.
  - `QueueAdapter` gives `mark_dead(id, error)` a default that calls
    `mark_failed`, so a custom adapter without it compiles with `Worker`.
  - The worker hands the adapter the envelope it ran, through the new
    `record_completed_job(envelope)` and `record_dead_job(envelope, error)`
    (by default they forward to `mark_completed(id)` and
    `mark_dead(id, error)`, so an existing override still receives the id).
    `MemoryQueueAdapter` keeps each job's attempts, status and last error,
    a job that cannot be deserialized goes only to the dead set, and a dead
    job is recorded once.
  - A job class declared inside a module is registered under its fully
    qualified name, the name its envelope records, so it deserializes.
  - `Amber::Jobs.configuration` is built from the `jobs:` YAML section and
    its `AMBER_JOBS_*` overrides; changes in code still win. It is
    validated: fewer than one worker, an interval that is not positive, or
    an `adapter` other than `memory` raises
    `Amber::Exceptions::ConfigurationError`. `auto_start: true` starts the
    workers from `Server#start`. A start that raises leaves the system
    stopped, with no worker running, so a later `start` works.
  - The default exponential backoff is capped at 2^20 seconds (about 12
    days) from attempt 20 on; attempt 31 used to raise `OverflowError`. A
    job's own `retry_backoff` that raises is logged, and the default
    backoff is used.

- **String and Number extensions, `highlight`, `FileEncryptor` and the
  amber-lsp rule pack (#1591, #1571).** Contributed by Renich Bon Ciric
  (@renich).
  - `String#excludes?` returns true when the value is absent (it returned
    the opposite), and `String#ipv6?` tests for IPv6 addresses (it tested
    for credit card numbers). Review code that calls either.
  - `Number#gt?` exists (a typo had defined it as `self?`), so `lteq?`
    compiles. `lteq?` and `gteq?` use `<=` and `>=`, so a comparison with
    `Float64::NAN` is false.
  - `highlight` matches the phrase against the raw text and escapes the
    output, so a phrase such as `amp`, or an empty one, no longer splits an
    HTML entity.
  - `FileEncryptor.read` and `.encryption_key` close their files at once.
    `.encryption_key` raises `EncryptionKeyMissing` only for an `IO::Error`;
    any other error passes through.
  - Five `line_regex` rules in `.amber-lsp/packs/amber_v2.yml` now match a
    line that starts with the flagged code and skip code named in a comment
    at the end of a line.

- **Schema DSL `validates` and `validates_if` compile in top-level schemas
  (#1549, #1486).** Block arguments and constants resolve for a schema
  declared outside `Amber::Schema`. Contributed by @renich.

- **`respond_with` ranks `type/*` above `*/*` and compares media range
  parameters with the format's own (follow-up to #1584, #1560).** When
  qualities tie, a format matched by `type/*` now beats one matched only
  by `*/*`, so `Accept: */*, text/*` serves HTML, as it did before #1584
  and as jshttp/negotiator does. A media range whose parameters the format
  is sent with (`application/json;charset=utf-8` for `json`,
  `text/markdown;charset=utf-8` for `markdown`) is the most specific match
  for that format, so `application/json;charset=utf-8;q=0` refuses JSON
  even when a bare `application/json` is also listed. A range with a
  parameter the format lacks (`text/html;level=1`) yields to the bare
  type, `type/*` and `*/*`, per the example in RFC 9110 section 12.5.1:
  `text/html;level=1;q=0, text/html, application/json;q=0.5` serves HTML,
  and `text/html;level=1, text/*;q=0` answers `406`. Such a range still
  applies when nothing else matches.

  #1584 also changed two answers that its entry below does not name. A
  malformed `q` value (`q=high`, `q=0.5x`, `q=""`, an empty `q=`) now
  counts as a refusal, and a partial type name (`Accept: json`, `text` or
  `html`) no longer matches by substring. Both requests used to get `200`
  and now get `406` when nothing else in the header is acceptable.

- **`respond_with` negotiates the `Accept` header as RFC 9110 says (#1560).**
  A block that declares all six formats answers the sixth (`markdown`)
  again: the declaration order is now kept in 32 bits instead of 16, which
  held only five formats. The `Accept` header's `q` values count: a format
  with `q=0` is refused, a higher quality beats an earlier position, and
  `type/*` ranges and mixed-case media types match. A header that lists
  several types, none of them declared, now answers `406` instead of the
  first declared format. The header is read in place, so a request with a
  multi-type `Accept` header no longer allocates an array of its types.

- **Mica 0.10.1 and Beryl 0.2.9.** Mica 0.10.1: an HTTP/2 tunnel's direct
  DATA send on a lone stream finds its stream without a table lookup.
  Beryl 0.2.9: `Beryl::TLS::Socket#flush` takes the write lock once instead
  of three times, on HTTP/1.1 and HTTP/2 alike. Amber's outbound TLS (the
  HTTP/2 client and the mailer) now also accepts a server certificate chain
  signed with ML-DSA. Amber apps see no session ticket change: Amber gives
  each TLS context its own random ticket key, so tickets already end with
  the process. Beryl's CNSA 2.0 profile and ML-KEM-1024 are Beryl
  settings and are not offered through `server.ssl`.

- **An outbound WebSocket message over HTTP/2 is copied twice and takes
  two locks, as over HTTP/1.1.** `BoundedProtocol` hands a flushed server
  frame (header and payload) to `StreamTunnel#write_message` in one call;
  with nothing buffered in the tunnel and no other stream open on the
  connection, `ServeConnection#send_frame_directly` takes the connection's
  lock once, checks the stream, the right to write and the outbound queue,
  and has Mica's new `Connection#take_data_frame_header_for_direct_send`
  (Mica 0.10.0) debit both send
  windows and write the DATA frame header. The sender then writes the
  frame header with the WebSocket header, then the payload, straight to
  the socket and flushes once (one TLS record, one write). The payload is
  copied only by Beryl (pending plaintext, then the seal); the right to
  write is given up without the lock: an atomic flag, which every fiber
  that wants the writer sets before it looks at the right, tells the
  direct sender to write what queued meanwhile. A message that does not
  fit the windows or the peer's frame size, or arrives while frames are
  queued, another fiber writes or another stream shares the connection,
  takes the buffered path as before, so a broadcast never waits on the
  socket of a connection it shares with other streams.
  Measured on a loopback TLS tunnel (`benchmarks/h2_tunnel_send_count.cr`),
  per 2,508-byte message: lock takes outside Beryl 15 to 2, payload
  copies 5 to 2; per 36-byte message: 14 to 2 and 6 to 3 (Beryl's AES-GCM
  copies a short record once more, on HTTP/1.1 too). Amber now depends on
  Mica at exactly 0.10.0.

- **An inbound WebSocket message over an HTTP/2 tunnel takes two
  connection lock takes and no other lock, and an idle connection holds no
  read buffer.** The tunnel's handler, alone on its connection, decides
  whether to wait inside `read_request_body`'s one lock take, then reads
  the socket itself; that read's lock take feeds the core, moves the
  tunnel's next DATA frame into its body's view and starts the handler's
  work clock (about nine lock takes per message before, two now). Over
  TLS each read still borrows its buffer from `BufferPool` and gives it
  back once the handler has read it, so a WebSocket at rest holds no read
  buffer; the pool now takes and gives back without a lock (one atomic
  swap or compare-and-set on a slot of its own, bounded at the same idle
  caps). `StreamTunnel#write_message` sends a message with nothing
  buffered straight to `send_frame_directly` without the tunnel's write
  lock; the connection's lock orders it, and it leaves the socket to a
  buffered send under way. A failed direct send starts its teardown from a
  method of its own, so a direct send allocates no closure. A read that
  opens new streams starts their handler fibers under its own lock take,
  so a reader that a hand-off starts meanwhile never starts one twice or
  misses one; a fiber the upgrade block started keeps the right to read
  while it reads, so two fibers never read the socket at once. An empty
  pool or a full one answers at once from an atomic idle count. Every
  spec example runs under a 90-second deadline that ends the run with the
  example's name.

- **One HTTP/2 request costs about what an HTTP/1.1 request costs.** On
  Mica 0.9.0 and later (Amber now pins 0.10.0):
  - Each stream gives its request header list back to Mica's core when it
    ends, so the next request decodes into it instead of a new list.
  - A request field Mica marked `fits_http1_field_syntax?` (checked in the
    same pass as its HTTP/2 rules) goes into `HTTP::Headers` without a
    second byte check and with one key lookup instead of two
    (`HTTP::Headers#add_field_checked_by_http2_core`, internal). Any other
    field, and any pseudo-header name, still goes through `#add`, which
    refuses what HTTP/1.1 refuses.
  - `host` and `expect` are found while the request is built. A repeated
    `expect` asks for no 100 (Continue), as on HTTP/1.1.
  - A finished stream retires its response, releases its body, gives its
    header list back and closes its wakeups under one hold of the
    connection's lock instead of four.
  Measured on an empty response with TLS and 16 connections, an HTTP/2
  request one at a time allocates 1,729 B against HTTP/1.1's 1,809 B and
  takes 4.47 µs of CPU against 4.37 µs (v2-dev: 2,145 B and 4.75 µs); on
  a validated JSON request, 9,795 B against 10,274 B and 12.33 µs against
  12.37 µs.
- **An HTTP/2 tunnel's reads take the connection's lock once per DATA
  frame, not once per read.** A WebSocket decoder makes 3-6 small reads per
  message; `Amber::HTTP2::RequestBody` now moves the rest of a DATA frame
  into a view only the reading fiber touches, credits it, and serves the
  reads after it from that view with no lock. Over one h2c tunnel the
  decoder's lock takes per message fell from 3.0 to 1.0 (36-byte messages)
  and from 6.0 to 2.0 (2,508-byte messages, socket reads included)
  (`benchmarks/http2_tunnel_read_locks.cr`). WINDOW_UPDATE frequency is
  unchanged; a chunk is credited when it moves into the view, so a client
  may now be one DATA frame ahead of what the handler has read. On the
  inline tunnel, a hand-off of reading to a reader fiber (a second stream
  opens, a send waits for window) happens after the current DATA frame's
  view drains, not at the handler's next read; the inline serve limit
  still bounds it. A view of bytes Mica lent stays valid when reading is
  handed to a reader fiber: the connection leaves that read buffer to the
  collector and reads into another.
- **A WebSocket over HTTP/2 holds about what one over HTTP/1.1 holds.**
  Three changes cut what each tunnel connection keeps between messages:
  - The 32 KiB response output a stream retires when it becomes a tunnel
    goes back to the server's `ResponsePool` at the hand-off, instead of
    staying on the connection as its spare output for the connection's
    life.
  - `Amber::HTTP2::BufferPool`: read, write and tunnel buffers are borrowed
    per use from one process-wide pool (4,095 and 24,575-byte buffers) and
    given back as soon as the read, write or message is done. It keeps at
    most 1,024 small and 128 large idle buffers: at most 7 MiB idle, and
    only after a burst had that many in flight. `PlaintextWait` lets a TLS
    connection wait on Beryl's plaintext (`peek`) without a buffer, so it
    borrows one only once a record has arrived; an h2c connection keeps
    its own `ReadBuffer`. The writer's copy and a `StreamTunnel`'s write
    buffer go back on error paths too.
  - Request bodies keep the DATA payloads Mica lends instead of copies.
    Mica 0.8.0 changes the `DataReceived#data` contract: from the block
    form of `receive_data` a payload that lay whole in the read views the
    read buffer. Amber requires that contract and handles it: before the
    next socket read reuses or gives back the buffer, the connection copies
    only what a request body has not read yet (a WebSocket handler reads
    each message first, so it copies nothing), and a pooled TLS read buffer
    that bodies still view stays with the connection until then, even when
    the read's handling raised. Amber moves its Mica pin to 0.8.0 with
    this change.

- **An HTTP/1.1 connection upgraded to a WebSocket no longer holds a
  response buffer for its life.** Since #1540, `RequestLoop` with request
  slots off (the default) kept the connection's heap buffer
  (`server.request_slots.buffer_bytesize`, 32 KiB by default) reachable
  while the upgrade handler ran, through the connection's buffer source
  and through the retired response output that every WebSocket handler's
  context keeps. A relay holding 900 players grew its heap from 57 to 109
  MiB and its GC pause p99 from 50 to 70 ms. Dropping the reference alone
  does not free it: a stale word on the connection fiber's stack keeps the
  lease reachable while the WebSocket runs. The loop now frees the buffer
  (`GC.free`) before it calls the upgrade handler, once its lease is
  released with no write in flight; the lease can never be bound again and
  its pointer is null. Nulling the pointer and leaving the buffer to the
  collector is not enough either: at 1,000 idle WebSockets it kept about
  31 KiB more per connection, most likely through stale stack words that
  point at the buffer itself. The same holds for the heap lease the 101
  was written on when it is not the connection's own (a pool miss's
  fallback lease with request slots on, or a fresh lease with them off):
  the retired output the WebSocket handler keeps no longer keeps its
  buffer, and the buffer is freed. The 101 response is still written as a
  counted call on the lease, which is released exactly once; with request
  slots on, the slot goes back to the pool as before. An idle keep-alive
  connection with request slots off still keeps its one buffer between
  requests, so it is reused rather than allocated for every request.

- **Idle HTTP/1.1 keep-alive connections close after 150 seconds by
  default, on every server and every listener (amber#1539).**
  `server.keep_alive_timeout_seconds` now defaults to 150
  (`ServerConfig::DEFAULT_KEEP_ALIVE_TIMEOUT_SECONDS`). Before, the default
  was 0, and `Amber::Server#build_http_server` returned a
  `DualProtocolServer` with no HTTP/1.1 limit at all unless a connection
  setting was above 0: an app on the earlier defaults held every idle
  keep-alive connection for as long as its client kept it, forever if the
  client never closed it, while the HTTP/2 side closed idle connections
  after `server.http2.idle_timeout_seconds`. Apps generated by Amber CLI
  releases through 2.0.21 write no `keep_alive_timeout_seconds`, so they
  all change behavior with this release. The reproduction in the issue held
  200 of 200 idle HTTP/1.1 connections after 70 s of quiet; at this
  release it holds 0 after 160 s. Set
  `keep_alive_timeout_seconds: 0` to hold idle connections with no limit.

  **Upgrade note for apps behind a reverse proxy or load balancer that
  pools upstream connections:** the proxy's upstream idle timeout must be
  shorter than Amber's keep-alive timeout. When Amber closes an idle
  connection first, the proxy can send a request on it as it closes and
  answer the client with a 502 for any request it cannot safely retry
  (POST, PATCH). The default of 150 s sits above the common defaults:
  Caddy `reverse_proxy` `keepalive` 2 minutes, nginx `keepalive_timeout`
  in an `upstream` block 60 s (upstream keep-alive is on by default since
  nginx 1.29.7), AWS Application Load Balancer idle timeout 60 s. An app
  whose proxy is set longer (an ALB at 300 s, Caddy `keepalive 5m`) sets
  `keep_alive_timeout_seconds` above it, 310 for either; an app that lowers
  Amber's keeps it above its proxy's (130 or more behind Caddy's default).
  Cloudflare keeps an idle connection to its origin for 900 s, a limit no
  plan can change (it answers 520 at the limit): an app Cloudflare proxies
  to directly sets `keep_alive_timeout_seconds: 905` or more, with
  `max_connections` and `keep_alive_timeout_under_pressure_seconds` set as
  the configuration guide shows; behind Cloudflare and Caddy, Amber faces
  Caddy's 2-minute pool and 150 is safe.
  The configuration guide lists the proxies with links to their
  documentation.

  The HTTP/1.1 limits (`max_connections`, the keep-alive, head, body and
  write deadlines, the reaper) now live in `Amber::HTTP2::DualProtocolServer`
  itself, one implementation for HTTP/1.1-only and dual-protocol servers;
  `DualProtocolServer.new` takes `connection_limit:` and `timeouts:`, and
  applies `ConnectionTimeouts.framework_default` (the 150 s keep-alive
  timeout alone) when built without timeouts. With
  `request_head_timeout_seconds` at 0, a new connection gets the keep-alive
  timeout for its first request, so one that connects and sends nothing is
  closed too. The new `Amber::Server::BuildHTTPServer.new(handler,
  server_settings).perform` builds the server from `ServerConfig` with every
  limit, for a process that binds more than one listener on one server (as
  amber_game_kit's `ServeOnPlainAndTlsListeners` does); `Server#start` uses
  it. `HTTPServerWithConnectionLimits` keeps its constructor, but built
  without `timeouts` it now applies `ConnectionTimeouts.framework_default`
  (the 150 s keep-alive timeout and the reaper) where it applied none; pass
  `ConnectionTimeouts.new` for the old behavior. A connection upgraded to a
  WebSocket and HTTP/2 connections (amber#1534, amber#1535 included) have
  no deadline from these settings, as before.

  Each listener bound under a connection limit holds one slot while it
  waits to accept, so every idle listener but the one accepting keeps a
  slot parked. `DualProtocolServer#bind` now raises
  `Amber::Exceptions::ConfigurationError` when a server would have more
  limited listeners than `max_connections`; before, the idle listeners held
  every slot and the busy listener stopped accepting. `ConnectionLimit#open_connection_count`
  no longer counts the slots waiting listeners hold, so
  `keep_alive_timeout_under_pressure_seconds` starts at 90% of
  `max_connections` in open connections, not that minus one per listener;
  `ConnectionLimit#waiting_listener_count` reports them.

  The deadline layer costs a default app about 5% of its HTTP/1.1
  throughput on a hello route: a release build of an app on the framework
  defaults (one route through the `:web` pipeline, the router and a
  controller) served 200,503 requests/s at v2-dev `ffb75097` and 191,318 at
  this change (mean of 3 interleaved 15 s runs each, h2load 1.71.0
  `--h1`, 32 keep-alive connections, Apple M4 Mac mini), with p99 latency
  329 µs against 364 µs (median of the runs; p50 147 µs against 154 µs).
  The runs did not overlap: 199,796 to 201,463 requests/s before, 190,188
  to 192,977 after. An app that sets every connection setting to 0 serves
  through the plain loop, as before. Profiling the layer, on the defaults
  and on the settings Amber CLI generates, is amber#1541.

- **An HTTP/2 server connection reads into 4 KiB at rest, not 64 KiB.**
  Each connection reads its socket through `Amber::HTTP2::ReadBuffer`:
  4,095 bytes at rest (a WebSocket message, a request's headers, a PING),
  24,575 bytes once a read fills that (a whole TLS record's 16,384 bytes
  of plaintext, or a whole 16,393-byte full-size frame, in one read), and
  4,095 again after 16 reads in a row that fit the small size. Both sizes
  sit a byte under what Boehm GC hands out (it adds a byte to every
  object), so they cost 4 KiB and 24 KiB of heap; the old 65,536-byte
  buffer cost 72 KiB for the life of the connection. A plaintext h2c
  socket on an h2-only listener (`bind_http2_only_tcp`) reads straight
  into it (`read_buffering` is turned off), so it no longer makes its own
  32 KiB read buffer either. On a port shared by HTTP/1.1 and h2c, the
  preface check's `peek` has already made that 32 KiB buffer, so such a
  connection still keeps it (it no longer copies each read through it).
  With Mica 0.7.0, whose frame parser parses each read where it lies, an HTTP/2
  WebSocket player costs the game kit relay about 250 KiB instead of 340
  KiB (medians of three runs, 261 and 246 KiB at 400 and 800 players,
  against 348 and 331 before). The public constant `Amber::HTTP2::ServeConnection::READ_BUFFER_BYTESIZE`
  is removed; the HTTP/2 client keeps its own.
- **A request can be abandoned, and a handler can tell its client has
  gone.** `Amber::HTTP2::Client#exec` (both forms) takes `abandon:`, a
  `Channel(Nil)` the caller sends on once or closes: whatever the request
  waits on ends at once (a free HTTP/1.1 connection, the response head, the
  next piece of the body), its HTTP/1.1 connection is closed, never kept,
  and its place under `max_http1_connections` given back, an HTTP/2 stream
  is reset with CANCEL, and `exec` raises the new `AbandonedError`. Before,
  a proxy whose visitor left kept its upstream request until the upstream
  answered or the head timeout passed (100 s in agentc_front_door), and with
  `max_http1_connections` equal to its slot count the abandoned requests
  also starved the next ones. On the server side,
  `HTTP::Request#peer_presence` (an `Amber::Server::PeerPresence`) says
  whether the client is still there: the TCP state from `getsockopt(2)`
  (`TCP_INFO` on Linux, `TCP_CONNECTION_INFO` on macOS), which reads
  CLOSE_WAIT even with unread bytes queued, unlike a `MSG_PEEK` probe, and
  over HTTP/2 the stream's reset. `PeerPresence#watch` yields a channel
  closed once the client has gone, ready to pass as `abandon:`. It is set
  on every HTTP/2 request and on HTTP/1.1 requests served by
  `HTTPServerWithConnectionLimits` with timeouts. Expired idle HTTP/1.1
  connections are now also closed at each checkout, after the connection
  lock is released, so a client whose traffic thinned out does not keep
  them in CLOSE_WAIT, and expiry on release reads the request's own
  settings snapshot (amber#1531 review minors m1 and m2).
- **`Amber::HTTP2::Client` keeps every idle HTTP/1.1 connection under
  `max_http1_connections`.** It closed every connection past eight idle
  ones, so a proxy with more than eight requests in flight closed
  connections after each burst and opened new ones for the next. Each
  close leaves a local port in TIME_WAIT (30 s on macOS, 60 s on Linux);
  under steady load the ephemeral ports ran out and connects failed at once
  with `EADDRNOTAVAIL` (`ConnectionFailedError`, a 502 from a proxy). In a
  32-request closed loop with up to 1 ms between requests, 20 s against a
  local HTTP::Server: 125,977 answers and 32,475 failed connects before,
  959,814 answers and none failed after. Idle connections past
  `http1_idle_timeout` are now closed as others are released, oldest
  first, so they hold no connection the server is about to close. The
  `MAX_IDLE_HTTP1_SESSIONS` constant is removed.
- **HTTP/2 at one stream per connection costs less (Round 28, AC11).** A
  request that arrives whole while no other stream is open is served in the
  connection's reader fiber, as HTTP/1.1 serves a request, with no handler
  fiber and no fiber switch between request and response; when that stream
  must wait (window, outbound room) or its handler runs past 50 ms, reading
  goes on in a new reader fiber. A CONNECT (a WebSocket over HTTP/2) always
  gets its own handler fiber. The writer is woken only
  when frames are queued, a stream's wakeup channel is made at its first
  wait, the `:status` values of codes 100-599 are made once, and finished
  responses share one closed output. On the $4 droplet (TLS 1.3, 16
  connections, h2load `-m 1`) server CPU per request fell from 30.2 to
  27.7 µs for the empty-body GET and from 64.7 to 60.4 µs for schema JSON,
  against 23.1 and 53.7 µs over HTTP/1.1 on the same server.
- **HTTP/2 at one stream per connection, objects reused (Round 28, AC11).**
  A connection keeps its last request's output buffer and HPACK field list
  for its next request, while each request still gets its own response and
  output handle (a reference a handler kept raises on write and reaches no
  later request). With request slots off that output is a pooled one whose
  lease the next request binds under a new generation, kept only when no
  write of the last request was in flight, and its field list is reused
  only once the core has encoded the fields; with request slots on every
  stream gets a fresh output, so there is no spare. A response is made without the `Output` stdlib's
  constructor makes and drops, common response field names lowercase into
  shared Strings, and the connection uses Mica's buffer-reusing block
  forms. A request body that arrives in one
  DATA frame is kept as Mica hands it over, with no copy and no queue; a
  streamed body still queues its frames. With Mica 0.6.0's lone-stream fast paths
  (a spare stream object, a closed-stream ring, header blocks decoded in
  place, and fields from the HPACK tables checked once per connection), on
  the $4 droplet (TLS 1.3, 16 connections, h2load `-m 1`) server CPU per
  request fell from 30.0 to 24.2 µs for the empty-body GET and from 63.6 to
  55.7 µs for schema JSON against v2-dev, and allocation from 4,419 to
  1,687 and from 14,279 to 10,512 bytes per request. HTTP/2 at one stream
  is now 8-13% above HTTP/1.1 on the same server for the GET and 2-6% for
  schema JSON, from 28% and 20%.
- **`Amber::HTTP2::Client` tells the caller when a request was sent
  again.** `exec`, `get`, `post` and the other verbs now return
  `Amber::HTTP2::Client::Response`, a subclass of `HTTP::Client::Response`,
  and the block forms yield one; `response.was_retried?` is true when the
  request went out more than once before this answer (the server refused
  it with REFUSED_STREAM or above a GOAWAY's last stream id, or a reused
  HTTP/1.1 connection turned out closed before any response byte). Code
  that types the result as `HTTP::Client::Response` keeps working.
- **Separate timeouts for the response head and the body.**
  `Amber::HTTP2::Client#response_head_timeout` bounds the wait for a
  response's whole head (the HTTP/1.1 status line and header fields
  however many reads they take, or the HTTP/2 header block), and
  `#body_read_timeout` bounds each read of its body. Both are constructor
  options and properties, `Time::Span?`, and default to nil, which
  keeps `read_timeout` as the bound, as before;
  `read_timeout` still bounds the waits while the request is sent, and
  `request_timeout` still caps the whole request. A timeout names the
  bound that ran out ("within the response head timeout of ...").
- **An HTTP/2 handler can reset its own stream.**
  `Amber::HTTP2::StreamResponse#reset_stream_with_internal_error` sends
  RST_STREAM INTERNAL_ERROR on that request's stream only, for a handler
  that cannot finish a response it has begun (a proxy whose upstream
  failed after the head went out), so the client sees the response fail
  instead of a body that looks complete. The connection and its other
  streams carry on.
- **Post-quantum key exchange on the HTTPS listener.**
  `server.ssl.key_exchange_groups` accepts `X25519MLKEM768` (the hybrid of
  ML-KEM-768 and X25519, draft-ietf-tls-ecdhe-mlkem), and the default list
  is now `["X25519MLKEM768", "x25519", "secp256r1"]`: a browser or
  Cloudflare that offers the hybrid gets it. A client that supports the
  hybrid but sent no key share for it gets one HelloRetryRequest; a client
  that does not list it gets X25519 in the same round trip. An app that
  wants classical groups only lists `x25519` and `secp256r1`.
- **Idle keep-alive connections give way under pressure.**
  `server.keep_alive_timeout_under_pressure_seconds` (or
  `AMBER_SERVER_KEEP_ALIVE_TIMEOUT_UNDER_PRESSURE_SECONDS`, default 0 =
  off): while the server holds at least 90% of `max_connections` open,
  the connection reaper closes keep-alive connections that have waited
  longer than this for their next request, instead of waiting out
  `keep_alive_timeout_seconds`, so idle clients cannot hold every slot
  while new ones wait in the listen backlog.
- **`Amber::HTTP2::Client` keeps an HTTP/1.1 connection only after a clean
  exchange.** A connection is closed, never kept for the next request, after
  any exception of any class while the request is sent or its head read
  (a malformed head now raises `InvalidResponseError`), when the caller's
  block raises or returns before the end of the body (the client no longer
  reads up to 64 KiB of a body the caller left; `MAX_HTTP1_DRAIN_BYTESIZE`
  is gone), when the response is not framed by a length or a complete
  chunked body, when the response body cannot be decoded, and when bytes
  the server sent wait unread. Over TLS a session is kept only when Beryl
  holds no unread byte (decrypted or still encrypted), the kernel receive
  queue is empty and the socket read buffer is empty. An idle
  connection is used again only within `http1_idle_timeout` (default 30 s)
  and after a probe of its socket that never waits (recv(2) with
  `MSG_PEEK | MSG_DONTWAIT`) finds it open and empty. A request whose
  reused connection failed before any response byte is sent once more on a
  newly opened connection: GET, HEAD, OPTIONS, TRACE and requests carrying
  `Idempotency-Key` or `X-Idempotency-Key` after any such failure, any
  other method only when the connection accepted no byte of it (its first
  write failed with `EPIPE` or `ECONNRESET`). A timeout, or a failure on a
  new connection, is never retried. A request with a body qualifies only
  with `should_replay_rewindable_bodies_after_stale_reuse = true` and an
  `IO::Memory` or `File` body, which the client rewinds.
  `should_add_a_default_user_agent = false` sends no `User-Agent` when the
  caller set none.
- **Beryl 0.2.8.** Amber depends on Beryl 0.2.8 (commit `d56f0d1`, release
  tarball sha256 `70f9cec6ead34c79231f2e9be6494c5ff3b255071bc8c684ef7cbfd9c0da8eeb`,
  pinned by checksum in `shard.lock`), up from 0.2.6. From 0.2.7, an idle
  HTTPS connection holds less memory: on a 512 MB droplet with 1,000 idle
  TLS 1.3 connections, process memory per connection fell from 67.1 KB to
  40.3 KB, because the handshake runs in its own fiber and gives its deep
  stack pages back, and the buffers sized for the handshake are released
  when it ends. Each handshake flight goes out in one write. From 0.2.8,
  `Beryl::TLS::Socket#holds_unread_bytes?` reports any byte the peer sent
  that waits in the socket unread, which lets `Amber::HTTP2::Client` keep
  TLS HTTP/1.1 connections (above).
- **Mica 0.6.0.** Amber depends on Mica 0.6.0 (commit `f190263`, release
  tarball sha256 `8b24cf14bed7b4fd2fcd24f8c1a3ae28ce5916deedfa368e0405bb8711744e1f`,
  pinned by checksum in `shard.lock`), up from 0.5.0. Its HTTP/2 connection
  core has the buffer-reusing block forms of `receive_data` and
  `data_to_send` and the lone-stream fast paths that the object-reuse entry
  above builds on; the forms without a block, and every existing behavior,
  are unchanged.
- **WebSocket text messages as reused bytes (Round 28, AC11).** Every
  socket connection is now an `Amber::WebSockets::Connection`, Crystal's
  `HTTP::WebSocket` with a text path that allocates nothing per message:
  `Connection#on_text_bytes` hands over each text message as a view of the
  connection's reused message buffer, and `Connection#send_text` sends bytes
  as one text frame, so one encoded message goes to every recipient as the
  same bytes. `ClientSocket#on_text_bytes` receives those bytes; its default
  makes a String and calls `on_message` as before, so existing sockets
  behave as they did. The game kit's relay built on it allocated 10.6 bytes
  per relayed message, against 4,914 before, on a $4 droplet at 600 players
  (Round 28, AC11); in process (the relay's own code, without TLS or the
  network) it allocated 0.7 bytes against 5,238.
- **Collector ceiling and incremental collection (Round 28, AC11).**
  `server.gc_max_heap_mib` (`AMBER_SERVER_GC_MAX_HEAP_MIB`) caps the garbage
  collector's heap, so a process past it stops and is restarted instead of
  growing until the kernel kills something; 0, the default, sets no cap.
  `server.gc_incremental` (`AMBER_SERVER_GC_INCREMENTAL`) turns on Boehm
  GC's incremental, generational mode on Linux (measured on x86-64 only;
  ignored with a warning on macOS), and `server.gc_pause_target_ms`
  (`AMBER_SERVER_GC_PAUSE_TARGET_MS`) splits each collection into steps of
  about that length; set without `gc_incremental` it does nothing, and a
  warning says so at start. Both are off by default.
  `Amber::Server::ApplyCollectorSettings` applies every `server.gc_*`
  setting; `Server#start` runs it, and a program that binds its own
  listeners runs it too. Measured on the game kit's relay on a $4 droplet
  (AC11): after the change above it collected once in 18 minutes at 600
  players, and it ships `gc_max_heap_mib: 192` with the other settings at
  their defaults; see the configuration guide.

- **HTTP/2 HPACK table size (Round 28, AC3).** `server.http2.header_table_size`
  (or `AMBER_SERVER_HTTP2_HEADER_TABLE_SIZE`) sets the HPACK dynamic table,
  in bytes, that the server keeps for each connection's request headers and
  advertises as `SETTINGS_HEADER_TABLE_SIZE`, from 0 to 65,536. `0` turns the
  table off: less state per connection, larger request headers on the wire.
  Unset, the preset's 4,096 stays, and the SETTINGS frame is unchanged.

- **WebSockets over HTTP/2 (RFC 8441, #1520).** The server sends
  `SETTINGS_ENABLE_CONNECT_PROTOCOL` (`server.http2.extended_connect`,
  `AMBER_SERVER_HTTP2_EXTENDED_CONNECT`, default true). An extended CONNECT
  with `:protocol websocket` reaches the same socket routes, constraints,
  `ClientSocket` and channels as an HTTP/1.1 Upgrade, and runs
  over its stream under HTTP/2 flow control. `Amber::HTTP2::Client#open_websocket`
  opens one on a stream of the shared connection.

- **Request slots and cross-request safety fixes (Round 28, AC12, #1529).**
  `server.request_slots` (off by default) serves response buffers from one
  region outside the collector. With slots off too, a response a handler
  kept can no longer write into the next request's response on the same
  connection, a finished HTTP/2 stream's output is not handed to a new
  stream while a writer of the old one can still resume, and two writers on
  one response on different threads cannot overrun its buffer.

- **Benchmarks: the Round 28 Rails app's Gemfile drops the unpinned
  `tzinfo-data` gem (#1588).** The gem had no version and no checksum and
  was never resolved for the benchmark's one platform; no locked gem or
  checksum changes.

## 2.0.0-beta.18 (2026-12-04)

Amber 2.0.0-beta.18 keeps one server process up on the smallest droplet
(1 vCPU, 512 MB) with TLS on: a connection limit and four wall-clock
deadlines, all off until an app sets them. The server speaks HTTP/2 next to
HTTP/1.1, on by default, and Amber gains an HTTP/2 client
(`Amber::HTTP2::Client`). Typed CBOR (`Amber::Schema::CBOR::Serializable`)
and a COSE object API arrive, with COSE sealing in data-independent timing.
Mica 0.4.0 and Beryl 0.2.6 become shard dependencies. The release also
gains a route audit, a glob-routing fix, and leaner request handling (JSON
bodies read without a 64 KiB buffer, and 527 bytes less per JSON request
than Round 27).
Amber CLI 2.0.21 still pins 2.0.0-beta.17; the CLI release that pins this
beta follows. A MySQL app moves to crystal-mysql 0.20.0, on Beryl 0.2.6, in
the same step. Notes: `RELEASE_NOTES_V2_BETA18.md`.

- **Connection limits, timeouts and server tuning (Round 28, AC6).**
  `server.max_connections` caps the connections one server process holds
  open at once; at the limit it stops accepting and new clients wait in the
  listen backlog, so memory stays bounded. Four wall-clock deadlines keep
  clients from holding slots, over HTTP and HTTPS alike:
  `server.request_head_timeout_seconds` bounds each whole request head (from
  accept for the first request, TLS handshake included, or from the first
  byte of a later one), so a client that sends nothing or trickles its head
  a byte at a time is closed; `server.request_body_timeout_seconds` bounds
  each whole request body, from the end of its head, and a body read it
  ends raises `HTTP::Server::ClientError` in the app (never a short body
  taken as whole), which `Amber::Pipe::Error` and the schema body parsers
  (JSON, forms, CBOR, COSE, a registered parser and the standalone
  fallback) raise again rather than answering a 400 or 500 nobody would
  receive or logging it; the app must start reading a body within the body
  deadline, because a body first read after it is refused, and the request
  dropped with no response, even when every byte has arrived (a
  `before_action` that waits longer than the deadline before the action
  reads `params` has that effect);
  `server.write_timeout_seconds` is a progress deadline for each response:
  it starts at the response's first write and is extended by the write
  timeout each time the client accepts another 64 KiB, so a large download
  or a stream that keeps moving goes on while a client that stops reading,
  or reads slower than 64 KiB per write timeout, is closed; and
  `server.keep_alive_timeout_seconds` bounds the wait for the next request's
  first byte. One reaper fiber per server, about every 250 ms, shuts down
  (shutdown(2), both ways, in a fiber of its own, without flushing) the TCP
  socket of any connection past its deadline, and logs it once at debug;
  the deadlines do not depend on how the IO underneath reads or writes. The
  app's own work on a request has no deadline, and a WebSocket or HTTP/2
  connection has none from these settings. With any deadline set, a
  WebSocket upgrade request that has a body as the server parsed it
  (chunked, or a `Content-Length` above 0, repeated or not; RFC 6455's
  handshake is a GET without one) is answered 400 and closed. All five default to 0 (no
  limit, no deadline), so
  existing apps keep their connection handling; apps generated by the Amber
  CLI release that pins this beta will write 3,000, 10, 30, 30 and 60
  (Amber CLI 2.0.21 writes none of them), sized from Round 28 AC1 (about
  61 KiB per idle TLS connection on Beryl; a 512 MB droplet killed a server
  holding 4,500). With a limit set, the server raises its soft open file
  limit to fit (on macOS up to `kern.maxfilesperproc`), or lowers the limit
  to fit, with one warning. It logs its limit, backlog and timeouts at
  start. Every listener (TCP, TLS, UNIX socket) now uses
  `server.listen_backlog`, default 4,096 instead of Crystal's 128.
  `server.ssl` gains `cipher_suites`, `key_exchange_groups` and
  `session_ticket_count` (defaults: AES-128-GCM and X25519 first, one
  ticket). `server.gc_free_space_divisor` sets the collector's free space
  divisor at start (default 0, the collector's own). Each has an
  `AMBER_SERVER_*` variable, and all are checked again at start. New:
  `Amber::Server::ConnectionLimit`, `ConnectionTimeouts`,
  `ConnectionDeadline`, `ConnectionReaper`, `ConnectionWithDeadlines`,
  `RequestBodyWithDeadline`, `RequestProcessorWithDeadlines`,
  `HTTPServerWithConnectionLimits`, `TCPSocketUnder`, `RaiseOpenFileLimit`
  and `SetCollectorFreeSpaceDivisor`.

  Upgrading: an app that sets none of the new keys changes in four ways
  only.
  - Every listener asks the kernel for a backlog of 4,096 instead of 128.
    On Linux the kernel keeps up to `net.core.somaxconn` (4,096 since 5.4),
    so a burst of new clients queues instead of being dropped; macOS still
    caps it at 128. Set `server.listen_backlog: 128` for the old value.
  - `Amber::TLS::BerylBackend.server_context` and `bind_listener` take the
    new TLS settings as keyword arguments (`ssl_settings:`,
    `listen_backlog:`). Calls written for beta.17 still compile, but their
    default ALPN list is now `h2` then `http/1.1` (see HTTP/2 below). Code
    that binds one of these listeners to a plain `HTTP::Server` passes
    `Amber::TLS::LIST_OF_HTTP1_ALPN_PROTOCOLS` to stay on HTTP/1.1.
  - The server logs one more line at start, with its connection settings.
  - `server.ssl` is validated at start; its defaults pass.

  To adopt the tuned values, add to each `config/environments/*.yml` under
  `server:`: `max_connections: 3000`, `request_head_timeout_seconds: 10`,
  `request_body_timeout_seconds: 30`, `write_timeout_seconds: 30` and
  `keep_alive_timeout_seconds: 60`. An app
  on an earlier beta ignores these keys (they are read only by this release
  and later).
- **Mica and Beryl are shard dependencies.** Amber depends on the tagged
  Mica (0.4.0) and Beryl (0.2.6) shards, pinned by commit and checksum in
  `shard.lock`, instead of carrying copies under `src/amber/vendor`. The
  vendored namespaces `Amber::Mica` and `Amber::Beryl` are gone: code that
  named them uses `Mica` and `Beryl` (for example
  `Beryl::TLS::Context::Server`, `Mica::HTTP2::PREFACE`), and requires
  `mica/http2`, `mica/deflate`, `mica/brotli`, `beryl/crypto` or `beryl`.
  An app with Amber, Grant and asset_pipeline installs one Mica and one
  Beryl. The vendored-copy specs and their manifests are removed. Both
  shards declare Crystal 1.19.0 as their floor, so Amber's floor stays
  1.20.0. CI's linkage job now installs the runtime dependencies with
  `--frozen --without-development`, and a new job installs with a pinned
  Minecart, which verifies every `shard.lock` checksum (stock shards ignores
  them). An app that requires a Mica component itself lists `mica` at
  Amber's exact version; the XML and static-regex guides say so.
- **HTTP/2 (H2.4).** The server speaks HTTP/2 (RFC 9113) next to HTTP/1.1
  on the same listeners, on by default: over TLS the HTTPS listener offers
  `h2` and `http/1.1` in ALPN (`Amber::TLS::LIST_OF_ALPN_PROTOCOLS`), and
  a plaintext or `unix_socket` connection that opens with the HTTP/2
  preface is served as prior-knowledge h2c. `Amber::Server` now starts an
  `Amber::HTTP2::DualProtocolServer` (an `HTTP::Server`); every HTTP/2
  request reaches the pipeline as an ordinary `HTTP::Server::Context`.
  The protocol core, with HPACK, is the Mica shard's
  `Mica::HTTP2::Connection` (`mica/http2`). Per
  connection: one reader, one writer and one watchdog fiber, one handler
  fiber per request; flow control becomes backpressure on handler writes;
  the preface, header, idle and PING timeouts are enforced; a client that
  stops reading is shut out one second after a forced close, and a
  blocked write fails after the PING timeout, while a slow client that
  still reads gets every byte of a drain; connections close lingering
  (half-close, then wait for the client); shutdown drains with
  two GOAWAYs and loses no accepted request, even when another connection
  has already failed; `Expect: 100-continue` is answered with `100`.
  Settings live in `server.http2`
  (`Amber::Configuration::HTTP2Config`) with `AMBER_SERVER_HTTP2_*`
  overrides. `DualProtocolServer#bind_http2_only_tcp` binds a listener
  that speaks only HTTP/2. `benchmarks/http2_hello_server.cr` serves a
  fixed page for h2load and h2spec runs.

  Upgrading: HTTP/2 is on for every app, with no new keys set. Over TLS
  the listener offers `h2` first, so browsers move to HTTP/2, and a
  plaintext or `unix_socket` connection that opens with the preface is
  served as h2c. Those connections run under `server.http2`'s own
  timeouts (preface 10 s, header 10 s, idle 300 s, PING 20 s, drain 30 s),
  not the connection deadlines above. `server.http2.enabled: false` turns
  HTTP/2 off (the TLS listener then offers `http/1.1` only), and
  `server.http2.h2c: false` turns off h2c alone.
- **HTTP/2 client (H2.5).** `Amber::HTTP2::Client`, shaped like
  `HTTP::Client` (`exec`, `get`, `post` and the rest, block forms,
  `close`), on the same Mica core. Over Beryl TLS 1.3 it offers `h2` and
  `http/1.1` in ALPN and falls back to HTTP/1.1 on the same socket when
  the server picks it; `h2c: true` speaks prior-knowledge h2c. One
  multiplexed connection per client honors the peer's
  MAX_CONCURRENT_STREAMS, with flow control both ways. Streams refused or
  above a GOAWAY's last stream id are retried on a new connection, only
  before any response headers reached the caller. Connect, read, idle and
  optional total request timeouts, PING liveness, a 64 MiB default
  response limit (`max_response_body_bytesize`), decode limits, gzip,
  deflate and Brotli decoding, and a per-client HTTP/1.1 connection cap
  (`max_http1_connections`, 32). Errors are named, under
  `Client::Error < IO::Error`. `amber/tls` adds the Beryl constructors it
  uses.
- **Typed CBOR, a COSE object API, and leaner CBOR and COSE (AC7).**
  - `Amber::Schema::CBOR::Serializable` (new) decodes and encodes a type
    field by field. It honors the `JSON::Field` and `JSON::Serializable`
    options the type already carries (`Strict` and `after_initialize`
    included) and refuses the rest at compile time.
  - `Amber::Schema::COSE.seal_object` and `.decrypt_object` (new) seal a
    document (`Hash(String, JSON::Any)`) as CBOR and open one straight back
    to it; a plaintext of up to 1 KiB stays on the stack and is wiped.
  - COSE seal and open run on Beryl's key-direct ChaCha20-Poly1305 in
    data-independent timing; plaintexts and ciphertexts kept on the stack
    are wiped after use. The wire
    format is unchanged: earlier messages open, and a parsed message
    serializes back to the same bytes.
  - `respond_with` writes CBOR and COSE straight to the response, with a
    Content-Length.
  - The CBOR reader builds each text string once and pools repeated map
    keys; the encoder sizes a value first and writes it into one buffer.
    Every bound and rejection of the earlier reader stays.
- **Route audit.** `Amber::Router::RouteAudit::AuditRouteTable` reads the
  router's real tree and reports, each with the file and line that drew the
  route: duplicate, shadowed and never-matching routes, including a route
  whose parameter rule accepts no segment (errors, proven: no request
  reaches them); routes it cannot prove reachable, ambiguous overlaps,
  redundant HEAD and OPTIONS routes, and parameter rules the router ignores
  or applies unasked (warnings); plus the table's node count and approximate
  build bytes. Parameter rules are compared by value; character runs
  (presets and length variants) and `OneOf` rules exactly, through sample
  segments for every answer the runs can give; custom rules through the
  table's words and everyday probes. `amber routes --check`, which ships
  with the next Amber CLI release (2.0.21 does not have it), runs it and
  exits 1 on an error, or 2 when the audit cannot run. A property spec checks it against the
  router on 300 random tables of 10,000 requests each. To support it,
  `Router#add` takes where the routing DSL drew a route and whether a verb
  line drew it on its own, and `Router` keeps
  `#list_of_drawn_routes` (`DrawnRoute`: the route, `#declared_in_file`,
  `#declared_on_line`, `#drawn_as_companion?`) in draw order, outside the
  tree, so `Route` and each lookup stay the size they were. `CharacterRun`
  gains `#includes_every_match_of?`, `#shares_a_match_with?` and
  `#accepts_character?`.
- **Glob routes: a later route is no longer hidden by an earlier one whose
  tail does not fit.** With `get "/*h/b"` drawn before `get "/*h/b/a"`, the
  span router returned no route for `/x/b/a`: it chose the first-drawn route
  below the glob before checking it against the request. A route drawn *n*
  segments below a glob can only match the request's last *n* segments, so
  the router now tries those lengths in the order their routes were drawn
  and stops once no untried one can win. It finds the segments walking back
  from the request's end once, keeps them (the first 64 on the stack), and
  matches each length against the kept segments. Each length is dropped at
  the first segment, counted from the end, that none of its routes takes
  (by fixed word or by parameter rule), so the walk goes no further back
  than a length that still fits needs. Each rule's answer on each segment
  is kept as a bit for the lookup, so a rule judges a segment once, for up
  to 16 distinct rules below the glob and 512 answers; past either, rules
  are asked again per length. When every route below a glob ends at it, as
  in the generated app's `/*`, the glob takes the rest of the request
  directly; when they all have one length, the router walks back that tail
  once, dropping it at a last segment none of them ends with, and matches
  the segments it kept (a tail deeper than 64 is matched forward from its
  start). Measured on an M4 Mac mini against v2-dev, `--release`, five
  rounds, 333 cases (the median of each): the generated app's `/*`
  catch-all takes 32 ns per lookup (v2-dev: 31 ns), and a glob with a fixed
  tail 51 to 53 ns (v2-dev: 44 to 45 ns), the price of checking the tail.
  Every other case but one shape is within 1.2 times v2-dev or faster, up
  to 26 times faster where v2-dev allocated thousands of bytes, with one
  benchmark artifact: a one-route glob table read 0.6 to 0.7 µs against
  v2-dev's 0.2 µs in all five rounds, on an 8 KB request timed over 300
  calls after one warm-up call; with 5,000 warm-up calls, on a laptop, both
  sides read 0.29 to 0.31 µs. The one shape is short
  routes drawn before long ones below a glob, with a request that only a
  long route could match: v2-dev answers there in 0.04 to 1.2 µs and this
  branch in 0.08 to 32 µs, because v2-dev skips the longer routes and this
  branch reads the segments a long route needs. The skip is the bug above:
  in that shape v2-dev misses the long route when it does match. Outside
  that shape each lookup allocates the same or less: 192 bytes for the
  catch-all, and 514 bytes instead of 908 for three routes of different
  depths below one glob. In that shape this branch allocates more: a custom
  rule copies each segment it is asked about (about 8.7 KB against 383
  bytes for 40 segments of 200 bytes), a match v2-dev misses allocates its
  parameters, and a request deeper than 64 segments allocates for the
  segments past them. A route with two globs still never matches, which
  keeps every lookup linear in the request's length; the audit reports
  such routes.

- **JSON and other document bodies are read without a 64 KiB heap buffer per request.**
  `ParamBudget#read_bounded` and `#skip_bounded` (from the parameter-limit work in
  #1419) allocated a fresh 64 KiB buffer for every body they read, so a 257-byte
  JSON request allocated about 80 KiB. They now read through an 8 KiB buffer on
  the fiber stack. On an M4 mini the schema-validated JSON benchmark went from
  33-57 to 18-21 microseconds of server CPU per request. Limits and their errors
  are unchanged.
- **The request path is back to Round 27's allocation (AC9, #1514).** A JSON
  request allocates 527 bytes less than in Round 27. The query-string limit
  scan is skipped when the query is empty, Accept is scanned in place, a body
  that fits the 8 KiB stack buffer becomes the result directly, and content
  type and e-mail checks work in place. Behavior and every parameter
  limit are unchanged.

## 2.0.0-beta.17 (2026-11-29)

Amber 2.0.0-beta.17 finishes the move to Beryl: the one-release
`-Duse_openssl` opt-out from beta.16 is gone, and HTTPS and the mailer's TLS
run on Beryl TLS 1.3 in every build. Accepted connections get `TCP_NODELAY`
by default, compressed responses are guarded against BREACH, and the mailer
writes its headers where mail servers expect them. It ships with Grant
0.30.0, crystal-mysql 0.19.0, asset_pipeline 0.41.0, Beryl 0.2.5,
crystal-alpha 1.22.3-incremental-7 and Amber CLI 2.0.19. Notes:
`RELEASE_NOTES_V2_BETA17.md`.

- **Beryl is the only TLS backend; `-Duse_openssl` is removed.** The
  one-release opt-out from 2.0.0-beta.16 is gone: `Amber::TLS::OpenSSLBackend`
  is removed and `Amber::TLS::Backend` is always `Amber::TLS::BerylBackend`.
  `require "amber/tls"` serves HTTPS and the mailer's STARTTLS and implicit TLS
  on Beryl TLS 1.3 only, and a build that still passes `-Duse_openssl` gets
  Beryl and links no OpenSSL. `Amber::SSL#generate_tls`,
  `Amber::TLS.compiled_in?` and the `server.ssl` and mailer settings are
  unchanged.
- **WebSocket heartbeat on a dead socket.** `ClientSocket#beat` now treats
  `Amber::Beryl::TLS::Error` on a dead TLS socket as a disconnect, as it
  treats `IO::Error`, and the second error that closing the dead socket
  raises (the close frame goes to the same wire) is dropped too. Before, that
  second error escaped `beat` and ended the heartbeat fiber with an unhandled
  exception, after the socket had left `ClientSockets`. Specs cover both
  errors; the TLS one builds a fixture that requires `amber/tls`.
- **A heartbeat disconnect runs the full disconnect cleanup and closes the
  wire.** The heartbeat and the peer's close now share one cleanup, run once
  per socket: it leaves every joined channel (so presence no longer lists the
  socket), calls `on_disconnect`, records the reconnection entry and removes
  the socket from `ClientSockets`. Before, the heartbeat only removed the
  socket. When the close frame to a dead wire fails, the server's protocol
  (`Amber::WebSockets::BoundedProtocol#close`) now closes the wire itself, and
  `beat` logs the errors it drops at debug level.
- **Upgrading from beta.16:** drop `-Duse_openssl` from build scripts; it no
  longer does anything. An app whose database uses client certificates, which
  beta.16 told to build with `-Duse_openssl`, moves to Grant 0.30.0 for
  PostgreSQL (`sslcert`/`sslkey` on Beryl, released with this Amber) and to
  crystal-mysql 0.19.0 for MySQL (`ssl-cert`/`ssl-key`), and builds with no
  flag. Every peer still needs TLS 1.3. Every WebSocket disconnect, a peer's
  close included, now runs each joined channel's `handle_leave` and
  `after_leave`, and `on_disconnect` runs after the socket has left
  `ClientSockets` with its subscriptions cleared. An app that announces a
  departure in both `on_disconnect` and `handle_leave` announces it twice;
  keep per-channel work in `handle_leave`/`after_leave`.
- **TCP_NODELAY on accepted connections, on by default.** The plain-HTTP
  listener accepts on `Amber::Server::TCPListener`, which sets `TCP_NODELAY` on
  each accepted socket, and the HTTPS listener sets it through Beryl
  (`Beryl::TLS::Server#tcp_nodelay`). `server.tcp_nodelay: false` (or
  `AMBER_SERVER_TCP_NODELAY=false`) keeps Nagle on. On Linux a relay writing
  many small WebSocket messages per socket measured about 35 ms more p95
  latency per message without it: the kernel held each small write until the
  peer acknowledged the one before, and Linux delays that acknowledgment 40 ms
  or more.
- The vendored Beryl (`src/amber/vendor`, `Amber::Beryl`) moves from 0.2.1
  (6afec73) to 0.2.5 (cc0948f), re-vendored with Beryl's
  `scripts/vendor_into.rb` and pinned by commit and per-file sha256 in
  `BERYL_VENDORED.json`. It brings 0.2.2's smaller TLS sockets (about 8 KiB
  per connection instead of about 103 KiB), 0.2.4's TCP_NODELAY on
  `Beryl::TLS::Server`'s accepted sockets and x86-64 speed work (AES-GCM,
  ChaCha20-Poly1305, SHA-512, RSA and P-256 on the vector and wide-multiply
  instructions, chosen at run time; X25519 and Ed25519 on a four-word field),
  and 0.2.5's MD5 at OpenSSL's speed on AMD Zen. Beryl 0.2.4 also zeroes the
  `into:` buffer of a failed `decrypt(..., into:)`; Amber decrypts without
  `into:`, so nothing in Amber changes.
- **Mailer: Content-Type in the header block, and dot-stuffed DATA.**
  `Amber::Mailer` wrote the blank line that ends the header block before the
  body's `Content-Type` and `Content-Transfer-Encoding`, so every message
  carried those two headers as body text; each body writer now ends the header
  block itself. The SMTP adapter now doubles a leading dot on each body line
  (RFC 5321 section 4.5.2), so a line of a single dot no longer ends the
  message early and a line that starts with a dot keeps it.
- **BREACH guard for compressed responses (CVE-2013-3587).**
  `Amber::Pipe::Compression` now sends the identity coding to a cross-site
  request that is not a top-level page load (`Sec-Fetch-Site: cross-site`
  without `Sec-Fetch-Mode: navigate` and `Sec-Fetch-Dest: document`) and, for a
  client that sends no fetch metadata, to a request whose `Referer` names
  another host or port. Same-origin, same-site and user-initiated requests, and
  top-level page loads from other sites, stay compressed. The rule is
  `Amber::Pipe::BreachGuard.may_compress_response_to?`, and responses through
  the pipe carry `Vary: Accept-Encoding, Sec-Fetch-Site, Sec-Fetch-Mode,
  Sec-Fetch-Dest`.

## 2.0.0-beta.16 (2026-11-25)

Amber 2.0.0-beta.16 adopts Beryl: an `amber new` app links no OpenSSL with no
flag and no setting, whether it serves HTTPS itself, sends mail over TLS, or
talks to PostgreSQL or MySQL over TLS. TLS 1.3 is the only version spoken.
It ships with Grant 0.28.0, asset_pipeline 0.40.1, Beryl 0.2.1 and Amber CLI
2.0.17. Notes: `RELEASE_NOTES_V2_BETA16.md`.

**`require "amber/tls"` runs on Beryl: TLS 1.3, no OpenSSL.** The HTTPS
listener and the SMTP mailer's TLS now use Beryl, Amber's own TLS 1.3 written
in Crystal, from the vendored copy (`Amber::Beryl::TLS`). An `amber new --tls`
app links no libssl or libcrypto. TLS 1.3 is the requirement everywhere:
a client or mail server that cannot speak it is refused.

- **HTTPS listener:** the PEM certificate chain (`server.ssl.cert_file`) and
  private key (`server.ssl.key_file`, P-256, RSA or Ed25519), SNI read, ALPN
  `http/1.1`. Each handshake runs in its connection's fiber, and a client
  whose handshake fails ends that connection quietly.
- **Mailer:** STARTTLS (`use_tls`) and, new, implicit TLS
  (`use_implicit_tls`, port 465). The server's chain is verified to the
  Mozilla roots, or to `ca_certificates_file` (new), and must name the
  host. A mail server that offers only TLS 1.2 fails delivery with an error
  that names the TLS 1.3 requirement (`Amber::TLS::TLS_1_3_REQUIREMENT`).
- **Opt-out for one release:** building with `-Duse_openssl` serves the same
  settings from OpenSSL, held to TLS 1.3.
- The vendored Beryl moves to 0.2.1: v0.2.0's TLS 1.3 with per-connection
  record buffer reuse, `TLS::Socket#closed?`, and issuer matching by name for
  certificates without an authority key identifier (private database CAs).

## 2.0.0-beta.15 (2026-11-24)

Amber 2.0.0-beta.15 makes TLS opt-in. On crystal-alpha 1.22.3-incremental-1,
an `amber new -d sqlite` app with a scaffold links no libssl, libcrypto,
libz, libiconv or PCRE2 without any build flag, and peaked at 18.2 MiB of
RSS under load at the 8 MiB heap on an M4 Mac mini, against 20.0 MiB for the
beta.14 app on the same compiler. An app that serves HTTPS itself or sends
mail with `use_tls` adds `require "amber/tls"`. Responses are compressed
with Brotli when the client asks for it, and the vendored Mica and Beryl
move to their current releases. Apps pin asset_pipeline 0.40.0.

**TLS is opt-in: `require "amber/tls"`.** Amber no longer compiles its TLS
listener into every app. An app that serves HTTPS itself (`server.ssl`) or
sends mail over SMTP STARTTLS (mailer `use_tls`) adds `require "amber/tls"`
to `config/application.cr`, right after `require "amber"`; `amber new --tls`
writes it. Without it, a server whose settings ask for TLS stops at start,
before it forks or binds, with `Amber::Exceptions::TLSNotCompiledIn`, whose
message names `require "amber/tls"`. Amber's own files require
`http/server` instead of `http`, so Amber brings in no `HTTP::Client`.
On crystal-alpha with the opt-in TLS standard library (crimson-knight/crystal
`http/server/tls`), a default `amber new -d sqlite` app with a scaffold then
links no libssl or libcrypto without any build flag. On stock Crystal,
`http/server` still requires `openssl`; `-Dwithout_openssl` keeps its
meaning there, and it cannot be combined with `require "amber/tls"`.

**Upgrading:** an existing app that serves HTTPS itself or sends mail with
`use_tls` adds `require "amber/tls"` after `require "amber"` in
`config/application.cr`.

**`Amber::Pipe::Compression` sends Brotli (`br`).** The pipe now offers
Brotli, gzip and deflate and picks the one the client accepts best, with
`Accept-Encoding` q-values honored (RFC 9110, section 12.5.3): `gzip;q=0`
never gets gzip, and on a tie Brotli comes first. Brotli comes from a pinned
copy of Mica's pure-Crystal encoder at quality 5, so an app links no
libbrotli (`Compression.new(brotli_quality: nil)` offers gzip and deflate
only). A body shorter than 1,024 bytes is sent without a content coding.
`Amber::Pipe::Static` serves a precompressed `file.br` as well as `file.gz`,
whichever the request accepts best. The negotiation lives in
`Amber::Pipe::ContentCoding`, which both pipes share.

In an app made by `amber new` on an M4 Mac mini, the rendered
`GET /posts/new` form (1,806 bytes) came back as 808 bytes of Brotli against
961 of gzip, at a median 158 µs per request against 142 µs for gzip and
135 µs uncompressed.

- The vendored copy of Mica under `src/amber/vendor` (`Amber::Mica`) moves from
  `4cc69ece` to amberframework/mica `84812fd1`, pinned by commit and per-file
  sha256 in `MICA_VENDORED.json`. The Brotli writer now sizes its hash tables
  to a body shorter than one metablock (amberframework/mica#34), Brotli
  decoding is at least as fast as libbrotlidec 1.2.1
  (amberframework/mica#35), and the Deflate and Zlib readers stop at the end
  of the stream (amberframework/mica#38). The encoder stays the Z6b port of
  libbrotlienc 1.2.1 (amberframework/mica#36 and amberframework/mica#37),
  which `4cc69ece` already carried. Mica `84812fd1` also holds the HTTP/2 frame codec
  and HPACK (amberframework/mica#30); they are not part of the `compression`
  component Amber vendors.
- The vendored copy of Beryl under `src/amber/vendor` (`Amber::Beryl`) moves from
  `7d678c08` to amberframework/beryl `b1df8cc1`, pinned by commit and per-file
  sha256 in `BERYL_VENDORED.json`. The hashes, HMAC, HKDF and AEADs Amber
  calls now run with the processor's Data Independent Timing mode on
  (amberframework/beryl#9) and give the same bytes. The copy also carries
  Beryl's public-key code (X25519, Ed25519, P-256, P-384 and RSA at
  OpenSSL's speed or better, F3b, amberframework/beryl#14 and
  amberframework/beryl#15), X.509 path validation (amberframework/beryl#10)
  and the x86-64 timing fix that gives every window of a curve
  multiplication fresh operands (amberframework/beryl#18). Amber does not
  call the public-key code.

## 2.0.0-beta.14 (2026-11-22)

Amber 2.0.0-beta.14 lets an app drop libz and OpenSSL. Built with
`-Dwithout_zlib -Dwithout_openssl`, an `amber new -d sqlite` app with a
scaffold links none of PCRE2, libyaml, GMP, libz, libssl or libcrypto,
still gzips its responses, and peaked at 17.4 to 17.5 MiB of RSS under load
at the 8 MiB heap on an M4 Mac mini, against 19.8 to 19.9 MiB for the
default build. The flags are opt-in: a default build still links libz and
OpenSSL through Crystal's own `HTTP` and `OpenSSL` code. Amber's cookie and
session cryptography runs on Beryl, whose hashes and ciphers use the
processor's own instructions on Apple Silicon, Linux AArch64 and x86-64.
Every regex in Amber runs on Mica, and `logging.severity` from the
environment file now sets the level the app logs at. The new
`docs/guides/performance.md` (#1471) gives the patterns and settings that
make an app fast and small from the first build, each with its measurement.

**`logging.severity` from the environment file now sets the level the app
logs at (#1461).** Amber read and validated `logging.severity` (and
`AMBER_LOGGING_SEVERITY`) but nothing applied it to Crystal's `Log`, so
every app logged at `info` whatever the file said, and at `debug` in
development the request logger wrote nothing. The new
`Amber.settings.logging.apply_severity_to_log` binds every `Log` source to
that level; the app calls it once at boot, before `Amber::Server.start`.
Amber CLI 2.0.15 writes the call into `src/<app>.cr`. An app generated
earlier adds the one line itself:

```crystal
Amber.settings.logging.apply_severity_to_log
Amber::Server.start
```

- The vendored copy of Mica under `src/amber/vendor` (`Amber::Mica`) moves to
  amberframework/mica `37e8b019` (amberframework/mica#29, faster Inflate),
  pinned by commit and per-file sha256 in `MICA_VENDORED.json`. Only
  the decoder (`mica/deflate/inflater.cr`) changed: it inflates the same
  bytes faster.

**`Amber::Pipe::Compression` now compresses with Mica, in Crystal, and an app
built with `-Dwithout_zlib` links no libz.** The pipe gzips and deflates
responses with a pinned copy of
[Mica](https://github.com/amberframework/mica)'s DEFLATE encoder under
`src/amber/vendor` (`Amber::Mica`, pinned by commit and per-file sha256 in
`MICA_VENDORED.json`). Before, a build with `-Dwithout_zlib` compiled the
pipe to a pass-through; now it compresses the same way with or without the
flag. A request body with a `Content-Encoding` is still answered `415` before
any pipe runs. `scripts/check_linkage.sh` builds the probe app with the flag
and checks that it links no libz, answers a gzip response and refuses a
gzip-encoded request body.

Behavior changes in `Amber::Pipe::Compression`:

- The compressed bytes are Mica's, not zlib's. They decode in every gzip and
  zlib decoder, and over the benchmark corpus they are 0.04% smaller than
  zlib's at level 6; they are not byte for byte what
  `HTTP::CompressHandler` writes.
- A gzip response carries no modification time (the header field is 0), so
  the same body always compresses to the same bytes. It used to carry the
  time of the first write.
- `idle_compressors:` and the `pool` getter are gone. Each response's
  compressor takes its tables (about 270 KB) from `malloc`, outside the
  collected heap, and frees them when the response closes; there is no pool
  to size. `Amber::Pipe::Compression.new(level: 6)` and a subclass with an
  empty body, as Amber CLI generates, need no change.

**Amber's own cryptography now runs on Beryl, in Crystal, and an app built
with `-Dwithout_openssl` links no OpenSSL.** Cookie signing and encryption,
flash, encrypted files and COSE call a pinned copy of
[Beryl](https://github.com/amberframework/beryl) under `src/amber/vendor`
(`Amber::Beryl`, pinned by commit and per-file sha256 in
`BERYL_VENDORED.json`). OpenSSL remains only for TLS: the HTTPS listener and
SMTP STARTTLS. An app that sits behind a proxy which terminates TLS can be
built with `crystal build -Dwithout_openssl`; it then links neither libssl
nor libcrypto, and turning on `server.ssl` or mailer `use_tls` in such a
build raises `Amber::Exceptions::TLSNotCompiledIn`, which names the flag.

- The vendored copy of Beryl under `src/amber/vendor` (`Amber::Beryl`) moves from
  `6eef806d` (B2, portable code) to amberframework/beryl `7d678c08`
  (F1, amberframework/beryl#3, and F2, amberframework/beryl#4), pinned by
  commit and per-file sha256 in `BERYL_VENDORED.json`. SHA-2, HMAC, AES-GCM,
  ChaCha20-Poly1305 and XChaCha20-Poly1305 run on the processor's SHA, AES,
  carry-less multiply and vector instructions on Apple Silicon, Linux AArch64
  and x86-64, and on portable code elsewhere; Beryl measures every hash, HMAC
  and AEAD at least as fast as OpenSSL 4.1.0 on an Apple M1 Max. The bytes
  each one produces are unchanged.

**New encrypted message format (version 2).** `MessageEncryptor` (encrypted
cookies, encrypted sessions, `FileEncryptor`) now writes
`"AMB2" | nonce (24 bytes) | ciphertext | tag (16 bytes)`:
XChaCha20-Poly1305 under a key derived from the secret with HKDF-SHA256.
Version 1 values (AES-256-CBC with HMAC, written by every earlier release)
are still read under the current secret and each previous secret, so
existing cookies and encrypted files keep working and are rewritten in
version 2 the next time they are saved. A version 2 value is 12 bytes
shorter than version 1 for most messages. An app that must roll back to an
earlier release after writing version 2 values will find those values
unreadable there; visitors are then signed out once.

**Behavior change: the signing digests are a closed set.** `MessageVerifier`
and `MessageEncryptor` accept `:sha256` (the default), `:sha384`, `:sha512`
and `:sha1` (for cookies signed by Amber 1). Any other digest name raises
`ArgumentError` at construction; before, the name went to OpenSSL at the
first signature. `MessageEncryptor` accepts `"aes-256-cbc"` as the cipher
of version 1 messages and raises `ArgumentError` for any other.

COSE (`Amber::Schema::COSE`) is unchanged on the wire: the same
ChaCha20-Poly1305 bytes as before, checked against messages captured from
the OpenSSL implementation.

- **Every regex in Amber runs on Mica**, the default `Regex` engine of
  crystal-alpha from 1.21.0-incremental-6. `HTML.encode_entities` and
  `Amber::Markdown::HTMLEntities::Encoder` are removed: the encoder called
  `Hash#key`, which Crystal does not have, so no program that called it ever
  compiled, and its pattern for surrogate pairs is one Mica refuses to
  compile. `HTML.decode_entities` and `HTML.decode_entity` are unchanged.
- CI checks every regex in `src` and `spec` against Mica's dialect
  (`scripts/check_regex_literals.cr` from amberframework/mica, pinned by
  commit), so a pattern with lookaround, a backreference, an atomic group or
  a possessive quantifier fails the build.

## 2.0.0-beta.13 (2026-11-22)

**Security: a form's `charset` is held to the WHATWG Encoding Standard.**
Through beta.12 the `charset` a client declared on a URL-encoded form went
straight to iconv, so on Linux a request could open any converter glibc
ships by naming it. From this release only the labels of the WHATWG Encoding
Standard (https://encoding.spec.whatwg.org/#names-and-labels) are accepted,
whatever their letter case, and each opens the one decoder Amber maps it to.
A form with any other `charset` (`UTF-7`, `ISO-2022-CN-EXT`, an empty or
oversized name, and the standard's `replacement`, `x-user-defined`,
`windows-1255` and `windows-1258` encodings) is answered with `415 Unsupported Media Type` before its body is
read; it raises `Amber::Exceptions::UnsupportedCharset`, a `BadRequest`, and
a schema parse reports it as `unsupported_media_type`. A UTF-8 label parses
the form directly, with no converter. Multipart and JSON bodies never took
an encoding name from the request and are unchanged.

## 2.0.0-beta.12 (2026-11-22)

**Behavior change: `store: signed_cookie` now keeps the session in a cookie.**
`signed_cookie` is the default store in every generated app. Through beta.11
every store, `signed_cookie` included, quietly kept sessions in the server's
memory. From beta.12 a `signed_cookie` or `encrypted_cookie` app keeps the
session in the visitor's cookie and nothing on the server, so session values
travel with every request and must fit in a 4,096-byte cookie (a larger
session raises `Amber::Exceptions::CookieOverflow`), the visitor can read (but
not change) a `signed_cookie` session, and `regenerate_session!` does nothing.
An app that needs server-side sessions sets `store: adapter` under `session:`
(or `AMBER_SESSION_STORE=adapter`).

- Asset tags are rendered once per manifest. `stylesheet_link_tag`,
  `javascript_include_tag`, `image_tag` and `favicon_tag` for a logical path
  without extra attributes, and `javascript_importmap_tag`, keep their HTML in
  the manifest's `RenderedTags` and return it on later calls without
  allocating. A generated layout's three tags cost 6.9 KB per page before. A
  manifest reloaded in development starts empty, a missing asset stores
  nothing, and each kind of tag stores at most 1,024 entries.
- `Amber::Pipe::Compression` gzips or deflates responses for clients that
  accept it, with the same bytes as Crystal's `HTTP::CompressHandler`. Its zlib
  streams come from `malloc`, outside the collected heap, and are reused through
  a small pool (`idle_compressors:`, 4 by default), where `HTTP::CompressHandler`
  allocates about 270 KB from the collected heap for every compressed response.
  Like the `CompressedResponsePipe` that Amber CLI generates, it answers range
  requests uncompressed and adds `Vary: Accept-Encoding`; a generated app can
  make that class a subclass of it. Request bodies are untouched: a compressed
  request body is still answered `415` before any pipe runs.
- `Amber::Pipe::Logger` allocates nothing when the log level filters its lines
  out. At the default `info` level it used to build every debug line before
  `Log` dropped it, parse the params, and create a session, about 11.8 KB per
  request while writing nothing. When it does write, each line is built inside
  the `Log` block and headers are read in place.
- A request with a compressed body is answered `415 Unsupported Media Type`,
  with `Accept-Encoding: identity` and `Connection: close`, before routing or
  any pipe reads its body. Crystal before 1.21.1 inflates gzip and deflate
  request bodies inside `HTTP::Server` with no size limit
  ([GHSA-jfq5-c3x6-w7jj](https://github.com/crystal-lang/crystal/security/advisories/GHSA-jfq5-c3x6-w7jj)),
  so a 1 MiB gzip body could become 1 GiB. Amber recognizes a compressed body
  in both forms a compiler can hand it:
  - a `Content-Encoding` header naming any coding other than `identity`
    (Crystal 1.21.1 and later, and crystal-alpha with the advisory backport,
    leave the header and the raw body in place);
  - a body that `HTTP::Server` already wrapped in `Compress::Gzip::Reader`,
    `Compress::Deflate::Reader` or `Compress::Zlib::Reader` (Crystal before
    1.21.1 does this for `gzip` and `deflate` and deletes the
    `Content-Encoding` header). That reader inflates only as it is read, so a
    refused body is never inflated.

  The protection covers gzip and deflate bodies on every compiler, and any
  other coding that arrives with its `Content-Encoding` header. An app that
  accepts compressed uploads sets `params.accepts_encoded_request_bodies: true`
  (or `AMBER_PARAMS_ACCEPTS_ENCODED_REQUEST_BODIES=true`) and must bound the
  body itself; on Crystal before 1.21.1 that body arrives as a reader that
  inflates without limit.
- `Amber::Pipe::Static` honors `q` values in `Accept-Encoding`. It used to serve
  the precompressed `.gz` file to `Accept-Encoding: gzip;q=0`, because the
  standard library only looks for the word `gzip`. `Static.accepts_gzip?` holds
  the rule: the `gzip` or `x-gzip` entry decides, then `*`.
- `Amber::Pipe::Flash` writes the session only when the flash has messages, or
  when it must clear a flash the session still holds. It used to write
  `session["_flash"] = "{}"` on every response, so every request without a
  session cookie created a session. With the memory adapter, each such request
  kept about 413 bytes for two weeks: a `:web` route served to clients that do
  not send cookies back grew from 441 MiB after 30 s to 858 MiB after 90 s.
- `session.store` is honored. `signed_cookie` (the default) and
  `encrypted_cookie` keep the session in the visitor's cookie and nothing on
  the server; `adapter` (new) and `redis` keep it on the server through
  `session.adapter`. Every store used to build the memory adapter session.
  Apps that relied on server-side sessions, for example to call
  `regenerate_session!`, set `store: adapter`.
- `MemorySessionAdapter` keeps at most `session.max_memory_sessions` sessions
  (default 10,000, `AMBER_SESSION_MAX_MEMORY_SESSIONS` overrides it) and drops
  the session used longest ago when it is full. `validate!` rejects a value
  below 1. It used to have no limit.

## 2.0.0-beta.11 (2026-11-20)

- `respond_with` accepts a `NamedTuple` as documented
  ([#1425](https://github.com/amberframework/amber/issues/1425)). It used to
  build a hash with `Symbol` keys, so the call did not compile. The tuple now
  becomes `Hash(String, JSON::Any)` through its JSON form, which also accepts
  `Int32`, arrays and nested tuples as values. `scripts/check_linkage.sh` answers
  one route this way, so the path stays free of PCRE2.
- `respond_with` accepts any JSON-serializable `Hash` (`Hash(String, String)`,
  `Hash(Symbol, Int32)` and the like). It used to accept only
  `Hash(String, JSON::Any)`, and any other hash failed to compile with
  "can't use NamedTuple(T) in unions yet".
- `respond_with` honors `q` values in the `Accept` header and chooses among the
  formats the response schema declares. `Accept: application/cbor;q=0,
  application/json` used to answer CBOR, and a JSON-only schema answered `406`
  to `Accept: application/cbor, application/json;q=0.5` though JSON was acceptable.
- `server.gc_initial_heap_mib` (default 0) grows the garbage collector's heap to
  that many MiB in every server process before it takes requests;
  `AMBER_SERVER_GC_INITIAL_HEAP_MIB` overrides it and `validate!` rejects a
  negative value ([#1452](https://github.com/amberframework/amber/pull/1452)).
  0 keeps the collector's own starting size, so existing apps see no change.
  Amber CLI 2.0.11 writes 16 into every generated environment file. That is the
  smallest starting heap that kept a generated app's POST p50 at or below
  beta.10's, and it adds about 8 MiB of peak memory.
- A default `amber new -d sqlite` app links no PCRE2. With Grant 0.24.0 and
  asset_pipeline 0.38.0, which keep `Regex` off their default require paths, the
  app Amber CLI 2.0.11 generates shows no `libpcre2` in `otool -L` and no `pcre2_`
  symbol in `nm`, before and after `amber generate scaffold` adds a Grant model.
  Amber CLI CI checks this on macOS and Linux.

## 2.0.0-beta.10 (2026-11-07)

- A JSON API built on Amber no longer reaches `Regex` on its request path, so
  with the router and fixed-pattern changes it links no PCRE2 on stock Crystal.
  The `Cookie` header, form keys, form values, named schema formats, backtrace
  frames and `String#url?` are read by hand-written checks (`HeaderParser`,
  `FormKey`, `Amber::Support::TextFormats`). Each format check is tested against
  the pattern it replaced on 40,000 generated strings.
- An app that uses a pattern still links PCRE2, and only that app: `pattern:`,
  `filename_pattern:` and a custom `format:` on a schema field, a `Regex` passed
  to `Validator::Pattern`, `Validator::Format` or `Pipe::CORS`, and the
  locale-based `String` checks.
- `Validator::Format` with `FormatType::URL` answers in linear time. The pattern
  it replaces raised `Regex::Error` (match limit exceeded) on short crafted input.
- One malformed cookie no longer fails a request: that pair is left out and the
  others are kept. Otherwise the parser finds the same cookies as
  `request.cookies`, tested on 60,000 generated headers.
- The exception page colors source lines with `ExceptionPage::CodeColoring`, so
  apps no longer compile the compiler's lexer.
- **Breaking:** a `Set-Cookie` header on a request is ignored. Browsers never send
  one, and specs that replayed response headers as a request must send `Cookie`.
- **Breaking:** `Validator::Format::PATTERNS` is removed.
  `Backtracer::Configuration#app_dirs_pattern` becomes the prefix list
  `list_of_app_directories`, and `modules_path_pattern` becomes the prefix
  `modules_directory`. `Pipe::CORS#origins` holds strings and
  `OriginRule` procs. `CORS.new` accepts `CORS::OriginType` as before, and now
  also `Array(String)`, the form that links no regex engine. The pipe copies its
  origin list when it is built, so add origins before that; `cors.origins << regex`
  no longer compiles.
- **Breaking:** a phone number or the host of a `FormatType::URL` value accepts
  ASCII digits only. The old patterns also accepted other scripts' digits (`١٢`).
- The schema examples move from `src/amber/schema/examples` to `examples/schema`,
  so `require "amber"` no longer compiles them.
- Route parameter constraints are typed rules instead of `Regex`, and the
  router (`src/amber/router/**`) uses no regular-expression engine; a program
  that uses only `Amber::Router::RouteSet` no longer links libpcre2. A route
  names a preset (`{"id" => :numeric}`; also `:uuid`, `:slug`, `:alpha`,
  `:alnum`, `:hex`), passes a rule from `Amber::Router::ParamConstraints`
  (`NUMERIC.with_length(3)`, `OneOf.new("draft", "published")`,
  `CharacterRun.new(...)`, `Custom.new("label") { |segment| ... }`), or its own
  type that includes `Amber::Router::ParamConstraint`. **Breaking:** a
  `Regex` constraint no longer compiles; replace `{"id" => /\d+/}` with
  `{"id" => :numeric}` (see "URL Parameter Constraints" in
  `docs/guides/routing.md`). A rule judges the whole segment, so
  `{"cart" => /\d\d\d/}`, which matched `he110`, becomes
  `NUMERIC.with_length(3)`, which matches only three digits.
  `CONSTRAINT_PRESETS` now holds these rules, and an unknown preset symbol
  raises `ParamConstraints::UnknownPresetError` when routes are drawn. The
  character presets are ASCII: `:numeric` no longer matches other scripts'
  digits (`١٢`), which the Unicode-aware `\d` did, and the response-extension
  check no longer finds `.json` before a trailing newline, which `$` did.
- Rule-checked lookups are 15 to 27% faster, and a hit allocates 32 bytes less,
  because the built-in rules read the path in place
  (`benchmarks/router_constraints.cr`).
- `HTTP::Request#port` reads a `Host` header without a regex. A bare IPv6
  literal (`[::1]`) or an unbracketed one (`::1`) no longer reports port 1, and non-digit or out-of-range
  port text falls back to the request URI's port instead of raising or
  reading a prefix.
- `Amber::Router::Router::PATH_EXT_REGEX` is replaced by `PATH_EXTENSIONS`
  (`[".html", ".json", ...]`, from `Content::TYPE`), and
  `Amber::Router::Params::TYPE_EXT_REGEX`, an unused alias of
  `Amber::Support::MimeTypes::TYPE_EXT_REGEX`, is removed.

## 2.0.0-beta.9 (2026-11-06)

This release adds trusted proxies, a UNIX socket listener and a security headers
pipe, and ships Amber's rules and guides with the framework. See
`RELEASE_NOTES_V2_BETA9.md`.

- `server.trusted_proxies` decides the client IP and HTTPS from listed proxies
  only; applications can listen on a UNIX socket (#1415).
- `Amber::Pipe::SecurityHeaders`, with a typed `security_headers` section (#1422).
- `.amber-lsp/packs/amber_v2.yml`: rule pack and session guidance for amber-lsp.
- `.amber-lsp/api/amber.yml`: API card for `amber-lsp lookup`. Public params and
  validator methods declare concrete return types.
- `ai_docs` installs every guide in `docs/guides/`, with an `amber-guides` skill.

## 2.0.0-beta.8 (2026-11-01)

This release builds on every Crystal version that `shard.yml` declares and
lets an application set its own cache policy for static files. See
`RELEASE_NOTES_V2_BETA8.md`.

- Compile on Crystal 1.20 again (#1434, #1436). Beta.7 passed `writable:`
  to `IO::Memory.new`, a parameter name that Crystal 1.21 introduced; both
  calls pass the read-only flag positionally. CI now runs the suite on
  Crystal 1.20.0, the lowest version `shard.yml` declares.
- `Amber::Pipe::Static` keeps a `Cache-Control` that an earlier handler set,
  and takes its own policy from a protected `#cache_control(request_path)`
  hook that a subclass can override (#1435, #1437). Without either, the
  policy is the same as before: immutable for a 16 to 64 character hex
  fingerprint, otherwise the configured static `Cache-Control` or
  `no-cache`. A configured `Cache-Control` is matched in any spelling
  `HTTP::Headers` accepts.
- `Amber::Pipe::Static` adds asset headers to GET and HEAD requests only, the
  methods it serves; a POST to a static path no longer receives an immutable
  `Cache-Control` on its 405 or on the response of a following handler.

## 2.0.0-beta.7 (2026-11-01)

This release makes the fixes that AgentC applications carried on a fork
part of Amber itself, so those applications can depend on an official
release again. It also routes `.md` paths to their declared routes again,
bounds request parameter parsing, and adds a credentials directory reader.
See `RELEASE_NOTES_V2_BETA7.md`.

- Route a path that ends in a response extension to the route that declares
  that extension in its own path. `get "/projects/:id/insights/overview.md"`
  answers `/projects/7/insights/overview.md` again instead of a later
  `get "/*"` catch-all, which beta.6 reached after removing `.md`. A path no
  route declares still has its extension removed first, so `/users/1.json`
  matches `/users/:id`.
- Restore the request body after Amber parses an urlencoded form, so a
  controller behind the CSRF pipe can still read `request.body`. The bytes
  the bounded parse read are handed back, so the copy never exceeds
  `params.max_form_body_bytes`.
- Delete upload tempfiles when the request finishes. `Amber::Pipe::Pipeline`
  releases them in its `ensure`; to keep an upload, call
  `Amber::Router::File#move_to` or `#retain!` during the action (see
  Security below).
- Restore a multipart request body up to `params.max_multipart_restore_bytes`
  (8 MiB by default, `0` turns it off, `AMBER_PARAMS_MAX_MULTIPART_RESTORE_BYTES`)
  by copying it to a tempfile in the private upload directory, which is
  deleted with the uploads. A body is copied only when its declared
  `Content-Length` is within both that limit and
  `params.max_multipart_body_bytes`; a larger body, or one without
  `Content-Length`, stays drained after parsing.
- Load custom config sections without deserializing through every
  `YAML::Serializable` type. `AppConfig#custom_configs` now holds each
  section as raw YAML (`Hash(String, String)`), `AppConfig#custom` reads it as
  the requested type or returns the registered default, and an unregistered
  key raises `Amber::Exceptions::ConfigurationError`. An app whose Grant models
  have UUID columns compiles with custom config again.
  `Amber::Configuration.load_custom_from_yaml` is removed.
- Add `Amber::Configuration::CredentialsDirectory` and
  `Amber::Configuration.register_credentials`, which read a systemd-style
  `$CREDENTIALS_DIRECTORY` (one file per credential) into a typed, registered
  settings section. Each read opens the directory once and works relative
  to that open directory. The reader rejects path traversal, symlinks
  outside the directory, FIFOs and other special files, unreadable files,
  files over a per-file cap, and reads over a total cap with named errors,
  opens each file without following a final symlink, and never logs or
  quotes values. A section reads only the files its type declares. Windows
  raises `CredentialsDirectoryUnsupported`.
- Extend the `AMBER_{SECTION}_{KEY}` environment override pass to registered
  custom sections, including nested sections that are nil or absent and
  nil-valued fields. Values follow the field's type as in the built-in pass,
  and a section is rebuilt from the YAML or credentials it was loaded from,
  or from its registered default: each field Amber can write as YAML keeps
  the default's value, and any other field takes its declared default. A
  `Hash` field takes a variable for each key it already holds.
- Raise a `ConfigurationError` when a credentials section is also defined in
  the environment YAML file.

- Load settings at first use instead of while `amber` is required (#1424),
  so a custom section registered in `config/initializers` reads its YAML
  value, and `config/application.cr` can still set `Amber.path` and
  `Amber.env`. Amber colors its own log lines from `logging.colorize`
  through `Amber::Support::LogColor` and leaves the process-wide
  `Colorize.enabled` flag alone.
- Build without compiler warnings (#1421): the 25 deprecation warnings from
  `Params#validation` are gone. Specs that compile fixture programs use the
  compiler named by `CRYSTAL`, otherwise `crystal-alpha`.
- The ecosystem agent context names Micrate, Gemma and Mica, and the schema
  guide shows XML through Mica (#1417).
- Spec sockets write to their own `IO::Memory` instead of `STDOUT`, so a
  closing test socket no longer closes the spec runner's output (#1431).

### Security

- Bound request parameter parsing. A bracket index such as `items[N]` is now
  converted with a checked conversion and must be at most
  `params.max_array_index` (default 100) and at most
  `params.max_array_index_gap` (default 32) past the end of its array; the
  empty entries added to fill gaps are capped per request by
  `params.max_array_padding` (default 1,000). Previously a single request
  could make Amber pad an array to the index it named, or raise an overflow
  error that surfaced as a 500.
- Add explicit defaults for the number of parameters (`max_params`, 1,000),
  key nesting depth (`max_nesting_depth`, 32), key length (`max_key_bytes`,
  1 KiB), field value length (`max_value_bytes`, 1 MiB), URL-encoded body
  size (`max_form_body_bytes`, 8 MiB), multipart body size
  (`max_multipart_body_bytes`, 128 MiB), multipart part headers
  (`max_part_header_bytes`, 16 KiB), and uploaded file size
  (`max_file_bytes`, 64 MiB). Query strings and URL-encoded bodies are
  scanned byte by byte (`&` and `;` both separate pairs), with key, value and
  body sizes enforced as the bytes arrive; the query is read from the raw
  request target before the URI is parsed. Multipart bodies, headers and
  files are counted while they stream, and bounded reads keep no more than
  their limit. JSON and other document bodies read for schemas or `params`,
  including bodies read by a parser registered with
  `ParserRegistry.register_body_parser`, are bounded by
  `max_document_body_bytes` (8 MiB); a longer body is answered with
  `400 parameter_limit_exceeded`.
- Each request has one parameter budget (`HTTP::Request#param_budget`)
  shared by its query string, body, and schema conversion, so counts and
  array padding are cumulative. `HTTP::Request#query_params` checks the query
  against it before parsing, which covers every reader of the query string.
  `HTTP::Request#form_params` and `#form_params?` reuse Amber's bounded,
  cached form parse for any request method, so a middleware or action read
  of a URL-encoded body is bounded too and shares one result with `params`.
- URL-encoded and multipart bodies are recognized by their media type,
  compared without regard to letter case, rather than by a prefix of the
  `Content-Type` header.
- Every query, form and multipart pair is checked when it is admitted, so
  plain `params` readers see the same key, value, count and depth limits
  as schema contracts: a key nested deeper than `max_nesting_depth` is
  answered with `400 Bad Request`. Bracketed array indices are checked
  where a schema parser reserves array slots for them, so a form that
  names records by id in brackets, such as `users[1700000][name]`, still
  reads as ordinary `params`.
- A request beyond any limit is answered with `400 Bad Request` (schema
  contracts report the `parameter_limit_exceeded` code). Configure the limits
  in the new `params:` section of `config/environments/<env>.yml` or with
  `AMBER_PARAMS_<KEY>` environment variables; the loader validates them at
  boot, and V1-format settings files accept the same section and overrides.
- Uploaded files are copied into a tempfile with a fixed `amber-upload`
  name keeping a plain extension, and `Amber::Router::File#size` reports the
  bytes received rather than the client's declared size. During the action
  `params.files["doc"].file` is a readable handle, opened on first use;
  `#path` names the tempfile. Amber closes that handle and deletes upload
  tempfiles when the request finishes, when a later part is rejected, or
  when a later part with the same name replaces one. **To keep an upload,
  call `Amber::Router::File#move_to(path)` during the action, or `#retain!`
  to keep the tempfile at `#path` and take over deleting it, for example
  before passing the path to a background job.** Malformed multipart framing
  or part metadata is answered with `400 Bad Request`
  (`Amber::Exceptions::BadRequest`).
- WebSocket routes read each connection through
  `Amber::WebSockets::BoundedProtocol`, which caps a message across its
  frames and fragments as they arrive (`max_websocket_message_bytes`,
  2 MiB) and closes the connection with code 1009 when it is exceeded. The
  handshake's query string is checked before the 101 response.
  `BinaryDecoder` defaults its frame limit to the ingress limit, and a
  smaller decoder limit also closes the socket with 1009.
- Upload tempfiles live in one directory per user,
  `<tmpdir>/amber-uploads-<uid>`, created with mode 0700 and checked to be
  owned by that user, which every worker and restart reuses. Cleanup removes
  a tempfile only when Amber still owns it and its path, when checked, still
  names the file Amber created. If another local user has claimed that
  directory in a shared temporary directory, the process uses a new
  private directory with an unpredictable name instead. A move across file
  systems copies to a file beside the destination and renames it into
  place, so a failed copy leaves both files as they were.
- A rejected request body is remembered on the request
  (`HTTP::Request#guard_body_read`): every later read of `params`,
  `form_params`, or a schema contract for that request raises the same
  error, so a caller that catches it never sees a parse of the bytes left
  in the stream. Rejections raised after the body was read (such as a CBOR
  or COSE decoding error) are remembered the same
  way, and a cached parse is not served once the body is rejected. Schema
  parsers check each key, and reserve its array slot, before they read or
  parse its value, so a rejected key never loads an upload into memory.
  Each request's schema data is parsed once and reused, so repeated
  schema reads charge its limits once. Upload cleanup continues past a
  file that fails to close or delete, keeps the original error, and
  retries a failed delete when a later request finishes. A schema's
  declared media types are checked on every schema read, including one
  served from that cached data. CBOR and COSE bodies are read under
  `max_document_body_bytes` as well as their decoders' own limits, checked
  before a declared length is allocated; long values are read, and arrays
  grow, as their bytes arrive. Malformed JSON in a schema read is answered with
  `400 Bad Request` and stays rejected for later reads of that request.
- URL-encoded bodies that declare a `charset` are decoded to UTF-8 while
  they stream, as Crystal's `HTTP::Request#form_params` does; an unknown
  charset is answered with `400 Bad Request`. `max_form_body_bytes` counts
  the raw bytes before decoding.
- Error pages escape what they show of the request: the error response's
  type is chosen by Amber (JSON, HTML or plain text, from the first
  `Accept` entry without its parameters) rather than echoed from the
  header, the production HTML error page HTML-escapes the error message,
  and the development
  exception page escapes the method, path and title. A development error
  page for a rejected query or form shows the request-line method and no
  query parameters, so the 400 is not raised again while rendering.
- `Amber::Schema::RequestParseError` raised from an action (for example by
  calling `ParserRegistry.parse_request` directly) is answered with its own
  status, such as 400, by the pipeline and the Error pipe, rather than 500.
- The pipeline detects a WebSocket upgrade the way the WebSocket handler
  does (`Upgrade: websocket` in any letter case, with `Upgrade` in
  `Connection`), and a route that only has a socket handler no longer
  raises `NilAssertionError`: an upgrade reaches the handler, and a plain
  request is answered with 404.
- The WebSocket binary decoder caps each frame (`max_frame_bytes:`, by
  default `max_websocket_message_bytes`) before Base64 decoding, rejects a length prefix or field count
  larger than the message, and rejects bytes after the declared fields.
- Indexed nested keys such as `items[0][name]=alice` now build
  `[{"name" => "alice"}]` in `JSONParser` instead of a null entry.

## 2.0.0-beta.6 (2026-11-01)

This release takes libxml2 out of every Amber V2 application. XML request
bodies become opt-in, served by Mica, a pure-Crystal parser, so a static
build of an Amber V2 + Grant application no longer links libxml2 or the
liblzma it brings. See `RELEASE_NOTES_V2_BETA6.md` for measurements.

- Remove the libxml2-backed XML request parser (#1414). XML bodies are
  answered with 415 unless the application registers a parser.
- Add `ParserRegistry.register_body_parser` so an application opts in to
  another body format with one call at boot (#1414).
- Pin CI: Crystal 1.22.1 tarballs checked by sha256, actions by full commit
  SHA, the CircleCI image by digest, dependencies from a committed
  `shard.lock` with `--frozen`, and a crystal-alpha job (#1420).
- Fix specs that built HTTP messages Crystal 1.22 rejects (#1418).

### Breaking Changes

#### XML request parsing removed

Amber V2 parses request bodies as JSON and form data
(`application/x-www-form-urlencoded`, `multipart/form-data`), plus the
existing bounded CBOR and COSE schema formats. The XML request parser added
during the beta line is gone:

- `Amber::Schema::Parser::XMLParser`, its example, and its README are removed.
- A request whose `Content-Type` is `application/xml`, `text/xml`, or any
  `+xml` type is answered with `415 Unsupported Media Type`
  (`unsupported_media_type`), including when a schema lists that media type in
  `content_type`.
- A standalone `ParserRegistry.parse_request` call no longer sniffs a body
  that starts with `<` as XML; it returns an empty hash, as it does for any
  other unrecognized body.
- Amber no longer requires Crystal's `xml` module, so applications built on
  Amber stop linking libxml2.

XML request bodies are opt-in. 415 stays the default answer; an application
turns XML on explicitly, for example with Mica, a pure-Crystal XML parser
(`amberframework/mica`), which reads a body into the same fields a JSON object
gives. Add it to the application's `shard.yml`:

```yaml
  mica:
    github: amberframework/mica
    version: 0.1.0
```

Upgrade: an application that accepted XML bodies through the Schema API either
moves those endpoints to JSON or registers its own XML parser once at boot and
keeps `application/xml` in the schema's `content_type` list:

```crystal
# config/initializers/request_body_parsers.cr
require "mica/xml/fields"

{"application/xml", "text/xml"}.each do |media_type|
  Amber::Schema::Parser::ParserRegistry.register_body_parser(media_type) do |body|
    Mica::XML::Fields.read(body)
  end
end
```

A registered parser that raises answers the request with
`400 invalid_request_body`.

## 2.0.0-beta.5 (2026-08-13)

This release makes Amber V2 schemas executable request and response contracts,
keeps the deprecated V1 validator working for incremental upgrades, and moves
the optimized router and request path into the V2 release line.

- Enforce declared controller request schemas before actions and expose
  request-local typed values through `validated_as`.
- Validate response status, content type, and shape before sending a declared
  API response.
- Generate OpenAPI 3.1 operations from the same enforced request and response
  contracts.
- Parse JSON, XML, URL-encoded forms, multipart forms, bounded CBOR, and
  authenticated COSE Encrypt0 requests.
- Negotiate JSON, CBOR, and COSE responses with explicit contract errors for
  malformed, unsupported, invalid, or unavailable request paths.
- Let server-rendered controllers override schema-failure rendering so ECR
  forms can return field errors with the correct HTTP status.
- Make the allocation-light span router the V2 default and reduce request,
  params, pipeline, and responder allocations.
- Preserve `params.validation` as a functional deprecated compatibility bridge;
  applications may upgrade first and migrate one action at a time.

## 2.0.0-beta.4 (2026-08-11)

This release adds the framework side of Amber V2's production static-asset
contract while preserving the database-backed web path from beta.3.

- Resolve logical asset names through a strict, reloadable manifest and expose
  ECR helpers for stylesheets, modules, import maps, images, and favicons.
- Emit Subresource Integrity metadata for stylesheets, JavaScript modules, and
  module preloads.
- Serve fingerprinted files with immutable caching, correct portable MIME
  types, configured static headers, conditional requests, byte ranges, and
  precompressed gzip variants.
- Prefer `AMBER_DATABASE_URL` while accepting the conventional `DATABASE_URL`
  fallback used by many hosting providers.
- Reject malformed or inconsistent asset manifests at startup instead of
  silently emitting broken public URLs.

## 2.0.0-beta.3 (2026-08-11)

This release completes the framework side of the database-backed default web
application introduced by Amber CLI 2.0.4.

- Parse URL-encoded and multipart form bodies in schema controllers, including
  requests whose bodies were already read by routing or CSRF protection.
- Repair background-job work stealing so idle workers can claim queued work
  without corrupting the request activity count.
- Normalize rendered view paths on Windows.
- Document `respond_with` HTML and JSON negotiation with executable examples.

## 2.0.0-beta.2 (2026-07-31)

This release supersedes beta.1 for the supported Amber CLI web-app path.

- Replaced `Process.fork` in the HTTP server cluster launcher with portable
  process spawning. This restores application compilation and launch with
  Crystal 1.21's default multithreaded runtime on macOS and Linux.
- Kept the beta.1 framework API and release-gated surface unchanged.

## 2.0.0-beta.1 (2026-07-31)

This release represents a major architectural revision of the Amber framework.
The primary goals were to remove all runtime dependencies, modernize the
Crystal language patterns in use, and add first-class support for background
jobs, email, and typed configuration. The CLI has been extracted to a separate
repository.

### Breaking Changes

#### CLI removed from framework

The `amber` CLI tool — generators, scaffolding, database commands, `amber
watch`, `amber routes`, `amber encrypt`, `amber exec` — has been removed from
this repository. Amber V2 is a library shard, not a CLI tool.

A replacement CLI is maintained as a separate project:
https://github.com/amberframework/amber_cli

#### Zero runtime dependencies

All runtime shards have been removed from `shard.yml`. The following were
either dropped or internalized:

| Dependency | Disposition |
|---|---|
| `redis` / `crystal-redis` | Replaced by adapter pattern; memory adapter is default |
| `amber_router` | Internalized into `src/amber/router/engine/` |
| `backtracer` | Internalized into `src/amber/` |
| `exception_page` | Internalized into `src/amber/` |
| `kilt` | Removed; ECR only |
| `slang` | Removed; ECR only |
| `pg` / `mysql` / `sqlite3` | Removed; add the driver you need at app level |
| `compiled_license` | Removed |
| `micrate` | Removed; handle migrations at app level |

The only remaining dependency is `ameba` (development only) for linting.

#### Template engine: ECR only

Kilt and Slang have been removed. Templates must use Crystal's built-in ECR
(Embedded Crystal). Rename `.slang` files to `.ecr` and convert syntax
accordingly. See [docs/migration-guide.md](docs/migration-guide.md) for a
conversion table.

#### YAML.mapping replaced with YAML::Serializable

The deprecated `YAML.mapping` macro no longer works in Crystal 1.x. All
framework internals have been updated to `include YAML::Serializable`. Any
application code using `YAML.mapping` must be updated; the change is
mechanical (see migration guide).

#### Configuration restructured

The flat YAML configuration format has been replaced with typed, sectioned
configuration structs. Sections: `server`, `database`, `session`, `logging`,
`jobs`, `mailer`. Every property can be overridden with an environment variable
using the `AMBER_{SECTION}_{KEY}` naming convention (e.g.,
`AMBER_SERVER_PORT=8080`, `AMBER_DATABASE_URL=postgres://...`).

`Amber::Server.configure` supports both the V1 block-parameter form and the V2
DSL form. New applications use the DSL form, while existing applications can
migrate incrementally without changing every configuration assignment at once.

#### Session defaults changed

Default session store changed from `redis` to `signed_cookie`. Default adapter
is `memory` (no external service required). The `expires` field is an integer
(seconds).

### New Features

#### Schema API

A type-safe request validation and coercion layer. Define a schema class with
typed fields and validators (required, length, format, range, pattern, enum).
Parsers handle JSON, multipart, query string, and XML bodies. Existing
`params["key"]` usage continues to work unchanged via `SchemaParamsWrapper`;
the Schema API is opt-in per action.

See [docs/guides/schema-api.md](docs/guides/schema-api.md).

#### Typed configuration with environment variable overrides

`Amber::Configuration::AppConfig` holds all framework settings as typed Crystal
structs. Any field can be overridden at runtime via environment variables
following the `AMBER_{SECTION}_{KEY}` pattern without changing YAML files.
Custom configuration sections can be registered in the same registry.

See [docs/guides/configuration.md](docs/guides/configuration.md).

#### Built-in background jobs

A work-stealing job queue that runs inside idle web workers — no separate
process required. Includes retry logic and a pluggable adapter interface (memory
adapter ships by default). Redis and other backends can be added via custom
adapters.

See [docs/guides/background-jobs.md](docs/guides/background-jobs.md).

#### Built-in mailer

Fluent API for composing and sending email. Ships with an SMTP adapter and a
memory adapter for testing. The memory adapter records sent mail so tests can
assert on it without a real mail server.

See [docs/guides/mailer.md](docs/guides/mailer.md).

#### WebSocket modernization

- Message decoders: plug in a decoder to parse incoming frames into typed
  messages before they reach your channel handler
- Presence tracking: built-in presence API that tracks which users are
  connected and broadcasts join/leave events
- Connection recovery: automatic reconnect with exponential backoff and
  last-message-id replay
- Improved error handling and channel lifecycle callbacks

See [docs/guides/websockets.md](docs/guides/websockets.md).

#### Named routes, constraints, and API versioning

- `route_url(:route_name, param: value)` — generate URLs by name rather than
  hardcoded strings
- Route constraints: host, subdomain, format, and custom lambda constraints
- API versioning middleware (`ApiVersion` pipe) with header- and
  URL-segment-based version detection
- Route introspection: list all registered routes with names, methods, and
  paths at runtime

See [docs/guides/routing.md](docs/guides/routing.md).

#### Built-in markdown renderer

A GFM-compatible Markdown renderer with autolinks, footnotes, table-of-contents
generation, and syntax highlighting hooks. No external dependency.

See [docs/guides/markdown.md](docs/guides/markdown.md).

#### Action helpers

Helper methods for views: form builders, URL helpers, asset helpers, text
formatting, and number formatting.

See [docs/guides/action-helpers.md](docs/guides/action-helpers.md).

#### Built-in test framework

`Amber::Testing::ContextBuilder` simulates HTTP requests against your
controllers without starting a real server. Includes WebSocket test helpers and
assertion methods for response status, headers, body content, and redirects.

See [docs/guides/testing.md](docs/guides/testing.md).

#### Session security improvements

`MessageEncryptor` and `MessageVerifier` updated to SHA-256. SameSite cookie
attribute support. Key rotation support. Session regeneration on privilege
escalation.

### Adapter Pattern

Sessions, PubSub, jobs, and mailer now all use a pluggable adapter interface.
The `AdapterFactory` allows registering custom backends at startup. This is the
supported path for adding Redis sessions, Redis pub/sub, or any other backend
without coupling the framework to a specific shard.

### Documentation

A full documentation suite has been added under `docs/`:

- [Migration guide](docs/migration-guide.md) — complete V1 to V2 upgrade instructions
- [Schema API guide](docs/guides/schema-api.md)
- [Configuration guide](docs/guides/configuration.md)
- [Routing guide](docs/guides/routing.md) (named routes, constraints, API versioning)
- [WebSocket guide](docs/guides/websockets.md)
- [Background jobs guide](docs/guides/background-jobs.md)
- [Mailer guide](docs/guides/mailer.md)
- [Testing guide](docs/guides/testing.md)
- [Markdown guide](docs/guides/markdown.md)
- [Action helpers guide](docs/guides/action-helpers.md)
- [LSP setup guide](docs/guides/lsp-setup.md) (Claude Code integration)

---

For changes prior to V2, see the git log at
https://github.com/amberframework/amber/commits/master
