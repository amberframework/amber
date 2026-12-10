# Amber 2.0.0-beta.21

Amber 2.0.0-beta.21 fixes two security issues, described under "Security",
and carries ten pull requests from @renich: schema, router, Markdown,
OpenAPI, mailer, configuration, testing and documentation fixes, some with
upgrade notes. It moves to Mica 0.10.3 and Grant 0.31.2; Beryl 0.2.10 and
crystal-mysql 0.21.1 stay as they were in beta.20.

The current Amber CLI is 2.0.22, which generates apps pinned to
2.0.0-beta.19. Move an app to this beta by hand (see Upgrading).

## Security

This release fixes two security issues in the Amber V2 betas. We recommend every
V2 app update.

### Cookies could be signed with an empty key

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

### A chunked request body could be read as two requests (request smuggling)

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

## Changes

Read the entries marked "Upgrade note" before you upgrade.

- **Mica 0.10.3 and Grant 0.31.2.** With Mica 0.10.2, a program that uses
  `Mica::Deflate::CRC32` built its CRC-32 tables with the CRC-32
  instructions at startup, so it stopped with SIGILL on an ARMv8.0 arm64
  processor without the optional CRC extension. Mica 0.10.3 builds the same
  tables without those instructions; output and speed are unchanged. See the
  [Mica 0.10.3 release notes](https://github.com/amberframework/mica/releases/tag/v0.10.3).
  Grant 0.31.2 moves to the same Mica and changes nothing else. Upgrade
  note: an app that lists `mica` moves it to 0.10.3, and an app on
  asset_pipeline 0.42.0 moves to asset_pipeline 0.42.1 (see Upgrading).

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

## Upgrading

Before you update, do steps 1 and 2 of "What to do" under "Security". An app whose cookies already
use a good secret keeps it.
An app already on beta.20 changes `amber`, and `grant` and `mica` if it lists
them: steps 1 to 6. A MySQL app on beta.20 already has crystal-mysql 0.21.1.

1. In `shard.yml`, replace `amber`'s `commit:` or `version:` line with
   `version: 2.0.0-beta.21`. Remove the `commit:` line: when both are
   present, Minecart uses the commit and the app stays on the old release.
2. If the app lists `grant`, move it (`github: crimson-knight/grant`) to
   `commit: 4f8363ecfa22504dafa618554ec7b0a61ce9a5a3 # v0.31.2`.
3. If the app lists `mica` or `beryl` itself, set them to Amber's exact
   versions, `0.10.3` and `0.2.10`.
4. Run `minecart update amber grant`, adding `mica` if the app lists it. A
   MySQL app first moves `mysql` too (see "MySQL apps" below) and runs
   `minecart update amber grant mysql`.
5. Check that `shard.lock` lists `amber` at `2.0.0-beta.21`.
6. Run `minecart install --frozen` from then on.

**Shard pins.** `shard.lock` records:
- `beryl` 0.2.10, `sha256-v2:f7edf663b1b7dc537e60662ff7aa039b1186d636ae974696dd90523a435b11ad`
- `mica` 0.10.3, `sha256-v2:ef02311320ba955b07f7f4bde4c606fe32ad48f66f3349fe5bed4c265bf32a79`
- `grant` 0.31.2 at `4f8363ec`, `sha256-v2:a9d45eef6d4aafbf99e075334a7f1bcc2bb8deebf3931ed1ff1b9c8e98e8ef22`

[Grant 0.31.2](https://github.com/crimson-knight/grant/releases/tag/v0.31.2)
changes only its Mica pin. Its source tarball's sha256 is
`eddca3f5f0fd4dc412907ae58eba62f898f0ce1de7e7c559e141237a63c2e3ce`.

**asset_pipeline apps.** asset_pipeline 0.42.0 pins Mica 0.10.2, so an app on
it cannot resolve with beta.21. Move it to
[asset_pipeline 0.42.1](https://github.com/amberframework/asset_pipeline/releases/tag/v0.42.1)
in the same step: `version: 0.42.1`, commit `86e3170302421fbb0d9f91a0f570f6940079cb49`,
source tarball sha256
`c0e6b39982c642a7c7a57b961b050d83829f098484bc4d2d472252d0f11fd948`, and run
`minecart update amber grant asset_pipeline`. `shard.lock` then records
`asset_pipeline` 0.42.1, `sha256-v2:ac675c569ebb84bb87bcd96d473a7c76b476feca9a1c5351c3e31a02d5b2d6d1`.
0.42.1 is 0.42.0 with Mica 0.10.3 and one drawn-label fix.

**MySQL apps.** crystal-mysql 0.21.0 requires Beryl 0.2.9, so a MySQL app
moves to [crystal-mysql 0.21.1](https://github.com/crimson-knight/crystal-mysql/releases/tag/v0.21.1)
in the same step if it has not yet. In `shard.yml`, pin `mysql`
(`github: crimson-knight/crystal-mysql`) to
`commit: a7f8bf8ca865783a8a8faa7c207ab5a13a2d09ee # v0.21.1`.

## Credit

Thank you to Renich Bon Ciric (@renich) for the ten pull requests in this
release: #1592, #1615, #1620, #1621, #1622, #1623, #1624, #1625, #1626 and
#1628.

## Checks at the tagged commit

<!-- FILL-AT-TAG: the merge commit's PR head and its GitHub Actions run, then
the output of `scripts/release_checksums.sh v2.0.0-beta.21` and the
shard.lock checksum. -->

```
Commit: FILL-AT-TAG (scripts/release_checksums.sh v2.0.0-beta.21)
Tree: FILL-AT-TAG
Tarball: amber-2.0.0-beta.21.tar.gz (git archive --format=tar.gz --prefix=amber-2.0.0-beta.21/ <commit>)
Tarball sha256: FILL-AT-TAG
shard.lock checksum (Minecart 2025.11.25.9 and newer): FILL-AT-TAG
```
