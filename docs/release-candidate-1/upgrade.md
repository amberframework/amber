# Upgrade an Amber V2 beta to 2.0.0-rc.1

The [release notes](../../RELEASE_NOTES_V2_RC1.md) list the versions that belong together.

## Steps for every app

1. Find your starting version in `shard.lock`.
   Save the working revision, lock, tools, executable, assets, configuration and keys.
   Restore a backup to a disposable database.
   For SQLite, stop all users before copying the file and its matching `-wal` and `-journal` files.
   Run [Grant’s checks](https://github.com/crimson-knight/grant/blob/v0.32.6/docs/migration/check-and-repair-sqlite-files.md) on the copy.
2. [Install the tools](install.md).
   For older betas, check the [intervening releases](https://github.com/amberframework/amber/releases) for APIs you use.
   Keep the same strong `AMBER_SERVER_SECRET_KEY_BASE` across hosts.
   To generate a new secret privately, run `openssl rand -hex 32`.
3. Read the [compatibility table](#compatibility-since-beta261) and update your code.
   Wait for all the versions you need before changing the manifest.

## Update the dependencies

Find your starting version in the table. Use only the rows that apply to your app.
The [rc.1 release page](https://github.com/amberframework/amber/releases/tag/v2.0.0-rc.1) gives the target commit and Minecart checksum for Amber.

| Shard | From beta.26 | From beta.26.1 | To rc.1 |
|---|---|---|---|
| `amber` | 2.0.0-beta.26 | 2.0.0-beta.26.1 | 2.0.0-rc.1 |
| `grant` | 0.32.5 | 0.32.6 | 0.32.6 |
| `asset_pipeline` | 0.44.3 | 0.45.0 | 0.45.0 |
| `mysql` | 0.22.0 or 0.22.1 | 0.22.2 | 0.22.2 |
| `beryl` | 0.2.10 | 0.2.14 | 0.2.14 |
| `mica` | 0.10.6 | 0.10.6 | 0.10.6 |
| `db` | 0.15.0 | 0.15.0 | 0.15.0 |

The beta.26.1 recipe for Asset Pipeline requires 0.45.0. Version 0.44.3 requires the older Beryl.

**PostgreSQL schema tenants moving from Grant 0.32.5** should read [Grant 0.32.6](https://github.com/crimson-knight/grant/releases/tag/v0.32.6) first.
Check tenant tables for rows left by saves whose callbacks raised.
If a transaction began before `Grant::SchemaTenant.with`, committing or rolling it back inside the block raises `Grant::Transaction::TenantBlockOpenError`.
End it after the block or start it inside.

In `shard.yml`, replace each old `version:`, `branch:` or `commit:` line for these direct dependencies with one `version:` line from the target column.
Keep other dependencies. Leave indirect ones out of the manifest.
For an app with Grant and Asset Pipeline, use the [release recipe](../../RELEASE_NOTES_V2_RC1.md#apps-with-grant-or-asset_pipeline).

```yaml
dependencies:
  amber:
    github: amberframework/amber
    version: 2.0.0-rc.1
  grant:
    github: crimson-knight/grant
    version: 0.32.6
  asset_pipeline:
    github: amberframework/asset_pipeline
    version: 0.45.0
```

For MySQL, add this line under `dependencies:` alongside `grant:`.

```yaml
  mysql: {github: crimson-knight/crystal-mysql, version: 0.22.2}
```

Run **one** command from your app folder. Add `beryl`, `mica` or `db` to that same command for each one you pin directly.

| Direct dependencies | Command |
|---|---|
| Amber only | `minecart update amber` |
| Amber and Grant | `minecart update amber grant` |
| Amber and Asset Pipeline | `minecart update amber asset_pipeline` |
| Amber, Grant and Asset Pipeline | `minecart update amber grant asset_pipeline` |
| The same three with MySQL | `minecart update amber grant asset_pipeline mysql` |

For other combinations, include every direct dependency from the table that you use, including `mysql` for MySQL.

## Verify and deploy

Open `shard.lock`. Check for Amber `2.0.0-rc.1`.
Compare every version, full `sha256-v2:` checksum and any recorded commit with the [pinned dependencies and lock examples](../../RELEASE_NOTES_V2_RC1.md#pinned-dependencies).
For Amber, use **Amber commit** and **Amber Minecart checksum** from the [rc.1 release page](https://github.com/amberframework/amber/releases/tag/v2.0.0-rc.1).
Stop if any required value is missing or differs.

Use separate disposable development and test databases.
Run one line at a time and stop at the first failure.
Skip the migration lines for apps without migrations.
If you have no `app/assets`, use your usual development server in place of `amber watch` and skip `amber assets check`.

```bash
unset DATABASE_URL AMBER_DATABASE_URL AMBER_ENV
minecart install --frozen
amber database migrate
AMBER_ENV=test amber database migrate
AMBER_ENV=test crystal-alpha spec
amber watch
```

Expect zero failures and errors.

Grant keeps its SQLite locks in files beside the database.
In an app from Amber CLI 2.0.34 or older, add the line `*.db.grant-lock-*` to `.gitignore`.
Create and edit a record.
If your app uses sign-in, open a form before signing in.
After sign-in, submit that form and check for 403.
Reload the form and try again, then sign out.
Stop the watcher with **Ctrl-C**.
Commit the manifest, lock and app changes together.
Build last. The watcher writes a development executable to the same path.

```bash
amber build
amber assets check
```

Check that the build succeeded and the file named in its output is executable (`bin/my_app` for the example app).
Ship that file with the assets from this build (`public/assets` including `manifest.json` in a generated app).
Run it with `AMBER_ENV=production`.
Restart every worker.

## Compatibility since beta.26.1

Check these changes from either beta. Check typed return values even if you use the default limits.
Check the range before converting a signed value. Keep `nil` for an unknown length or an optional limit.

| Code to check | Beta.26.1 | rc.1 and what to change |
|---|---|---|
| `server.ssl.key_file` and `server.ssl.cert_file` | With only one set, the app served plain HTTP. | The app stops at startup and names the missing one. Set both for HTTPS, or remove both for plain HTTP. Unset an environment variable that is empty. With the older flat settings file, or without a settings file in development, the two environment variables are ignored and the app still serves plain HTTP ([#2515](https://github.com/amberframework/amber/issues/2515)); check that the startup line shows `https://`. |
| `settings.params` getters and setters | `Int32` or `Int64` | Use `UInt16` for `max_nesting_depth`, `UInt64` for `max_multipart_body_bytes` and `max_multipart_restore_bytes`, and `UInt32` for all others, including `max_file_bytes`. Drop signed suffixes on literals. |
| `ParamsConfig::INT32_RANGES` and `ParamsConfig::INT64_RANGES` | Two tables | Use `ParamsConfig::RANGES` with `UInt64` endpoints. Numeric defaults and bounds stay the same. |
| `ParameterLimitExceeded` | Both constructors took `Int`. `limit_value` returned `Int64`. | Use `UInt64` in constructors and error handlers. |
| `ParamBudget` counters and indexes | `param_count`, `padding_used` and `reserve_array_slot!` returned `Int32`. `check_depth!` took `Int32`. | Use `UInt32` for all four. Update wrappers and array index calculations. |
| `ParamBudget#read_bounded` and `skip_bounded` | `max_bytes` took `Int`. | Pass `UInt32` to both. |
| `BoundedIO` | Total limit and `bytes_read` used `Int64`. `begin_segment` took `Int`. | Use `UInt64` for the total and count, `UInt32` for a segment. |
| `HTTP::Request#declared_content_length` and `known_body_length` | Returned `Int64?`. | Return `UInt64?` from wrappers. A file or memory body past its end has zero bytes left. |
| `FormData.copy_body` | `declared_length` took `Int64`. | Pass `UInt64` for a known length. |
| `Amber::Router::File.new` | `max_bytes` took `Int64?`. | Pass `UInt32?`. The default remains `nil`. |
| `BoundedProtocol` and `BinaryDecoder` | `max_message_bytes` took `Int` and returned `Int64`. `max_frame_bytes` used `Int32`. | Both constructors and getters use `UInt32`. Pass a `Bool` for `sync_close` (default `true`). |
| CBOR and COSE | Document limits took `Int32?`. | Use `UInt32?` for `max_document_body_bytes` in `decode_object`, `decode_typed`, `from_cbor(io)`, `decrypt0` and `decrypt_object`, and for `CBOR::Reader`’s `document_limit`. |
| Channel subscriptions and joins | `subscribe_to_channel` and `error_refusing_join` accepted untyped arguments. | Pass a `ClientSocket` and a `Message`. Pass a `Message` to `encode` in place of a hash. |
| Schema shortcuts, `ControllerIntegration` and `CBOR::Serializable` | App constants such as `String` or `JSON` could hide the intended types. | Generated code uses root names such as `::String` and `::JSON`. Use an explicit `field` type for a custom class. |
| `Params#[]?` and `fetch_all` | Read the route’s parameter map. | Both read the current route match directly. `[]?` explicitly returns `String?`. Keep the missing-key case. |
| `resources` in both routers | Extra slashes could appear in generated paths. | `/users//` now gives `/users` and `/users/:id`. A slash-only name uses the current scope. Check nested routes too. |
| OpenAPI for an action without a declared response | `200` with “Successful response” | Expect `default` with “The action declares no response” or declare the response and regenerate clients. |
| Session revocation | `revoke` took an ID, lifetime and optional time. | `RevokedSessionList` and `RevokedSessionsInProcess` also accept `issued_at : Int64? = nil`. Forward it in overrides. `session_start` returns a `SessionStart` with separate issue and start times. |
| `HTTP2::Client` connection helpers | `PendingDial#wait` and `finish` coordinated callers. | Let the client open connections. The dial now closes `finished_signal` and counts callers with `UInt32`. |
| `HTTP2::Client::UpstreamSocket.new` | Inherited `TCPSocket` constructors. | Pass a `String` host, `Int32` port and optional `Time::Span?` timeout. The overload with a `PendingDial` requires a timeout. |
| Signed, encrypted and permanent cookies | Deletion went through the plain store. | Use the owning store’s `delete` (returns `String?`) and `deleted?` (returns `Bool`). The path defaults to `"/"` and the domain to `nil`. |
| Installed files under `lib/amber` | Included the full source tree. | Minecart 2025.11.25.15 follows `.minecart-exclude`. Read `benchmarks`, `examples`, `fixtures`, `spec`, `scripts` and `.github` from a verified full checkout of the tag. Runtime files stay installed. |

## Other changes that can stop compilation

| Before | Now | What to do |
|---|---|---|
| Older betas built with Crystal 1.20 or 1.21. | Amber requires Crystal 1.22.0 or later in the 1.x series. | Update the `crystal` requirement in `shard.yml` and rebuild. |
| JSON helpers returned untyped values. | Parameter and test helpers take a type. | Pass your payload type and decode into a `JSON::Serializable` object. |
| A validation block could take an unused second argument. | `validate` and `validates_if` reject it. | Remove the second argument. Give `validates_if` a block. Use either a method or a block with `validate`. |
| A channel could skip a join check or message handler. | `handle_joined` and `handle_message` must be instance methods with two parameters. | Remove `self.` and extra arguments. Declare `: Nil` on `handle_message`. |
| A hook could name a socket subclass or use a type alias. | Typed parameters must match exactly. | Leave them untyped or use `::Amber::WebSockets::ClientSocket` and `::Amber::WebSockets::Message`. Check the subtype inside the hook. |
| Overloads and hooks on the base channel could hide checks. | Amber rejects conflicting signatures. An identical later definition still replaces the first. | Keep hooks in your subclass or an included module. Rename helpers. Use `previous_def` to keep an earlier check. |

## Changes you might miss

| Before | Now | What to do |
|---|---|---|
| Before beta.22, signed and encrypted values carried no cookie name. | Values are bound to their cookie name. Old cookies read as missing. | Plan for sign-in again. Reissue other signed and encrypted cookies. |
| Sessions could last indefinitely. | The default lifetime is two weeks from first write or sign-in. | Review `session.max_age_seconds` and keep clocks in sync. |
| A replaced cookie could still work. | Renewing a signed-in session ends the earlier one. | Renew at sign-in. Use a shared adapter across processes. To end sessions replaced before beta.26, change the secret. This signs everyone out. |
| With in-memory revocation, a copy of a cookie could be read again after overflow or a clock correction. | A session that was signed out or replaced stays refused. Other visitors may need to sign in again. | Watch for warnings. Test sign-out with a second copy of a test cookie. |
| Apps could use `_started_at` for their own data. | Cookie sessions can store the actual start there. | Rename your key before upgrading. Read `_started_at` first, then `_issued_at`. |
| An open form could survive sign-in. | Session renewal drops the CSRF token. | Reload forms in other tabs. Fetch a fresh token after scripted sign-in. |
| A valid token could be enough. | On unsafe requests, the CSRF pipe checks the browser origin before the token. A failed check returns 403. | Keep sending `_csrf`. List trusted exceptions in `csrf.trusted_origins`. |
| Redirects could leave the site. | Another host, a subdomain or an HTTPS downgrade requires permission. | Use `allow_other_host: true` only for trusted destinations. Give `redirect_back` a local `fallback_location`. |
| Changing a CORS array in place changed the policy. | Origins, methods and headers are copies. | Assign each whole list. Supply `expose_headers` in the constructor. Test an allowed and a refused origin. |
| Deleting a cookie with a space or percent sign could leave it in place. | `plain_value`, `delete` and `deleted?` prefer the encoded name. | Check both names if clients send both. Use `get` for a literal name. |
| Some paths with extra slashes matched. | Requests with empty or dot segments get 404. | Fix client links and route expectations. A single trailing slash still works. |
| A semicolon separated form and query pairs. | Only `&` separates pairs. | Update links and form encoders. |
| In an action with a request schema, an `id` in the body replaced the `id` in the address. | The address wins for every route parameter. A `nested` field named like one gives 422 until it names its source. | To read the body's `id`, use `field :id, String, source: Amber::Schema::ParamSource::Body` or `field :record_id, String, source_name: "id"`. See [#2510](https://github.com/amberframework/amber/issues/2510). |
| Child schemas could skip parent rules. | They inherit fields and validations. | Check optional fields and remove duplicate rules. |
| UUID format checks could reject compact or URN values. | They accept both, like typed UUID fields. | Add a pattern if you require hyphens. |
| A halt or redirect in `respond_with` could send the status number as text. | The response carries the intended body. | Check status, content type and body together. |
| A server error could show the exception. | Outside development, a 5xx error page holds fixed text and a request ID. | Find that ID in the log. Update response assertions. |

## Changes for special setups

| Before | Now | What to do |
|---|---|---|
| Short secrets worked. | Server and previous secrets and file encryption keys need at least 32 bytes. | Before upgrading, rewrite encrypted files with a strong key using the old app. Remove short previous secrets. |
| A missing environment file could go unnoticed. | Only development and test can start without one. | Ship `config/environments/production.yml` or `config/environments/.production.enc`. Check `AMBER_ROOT`. |
| An override could hide an invalid parameter limit. | Amber checks each source as it reads it. | Correct the YAML first, then check `AMBER_PARAMS_*`. |
| Disabled HTTP/2 could hide bad settings. | The server checks every `server.http2` setting before opening a listener. | Fix each named setting or remove it to use the preset. |
| WebSocket origins with explicit default ports never matched browsers. | They stop startup. | Remove HTTPS port 443 and HTTP port 80 from `websockets.allowed_origins`. |
| A reserved WebSocket opcode gave 1006. | The close frame and callback use 1002. | Update close tests. |
| Zero or very long client timeouts could pass. | `Amber::HTTP2::Client` accepts one nanosecond through 2,147,483,647 milliseconds. | Set `request_timeout` to `nil` for no overall deadline. For `response_head_timeout` and `body_read_timeout`, `nil` uses `read_timeout`. |
| Connecting or reading buffered bytes could outlast a request. | The deadline covers both. Abandoning a request can raise `AbandonedError`. | Budget for the connection. Handle `TimeoutError` and cancellation. |
| An idle HTTP/2 connection could wait for a ping. | It closes on `idle_timeout`. | Check reuse with your normal delay between requests. |
| A released tunnel could report end of stream with unread bytes. | A direct read raises `StreamClosedError`. | Handle a closed tunnel separately. |
| Restarting your own worker could run two polling loops. | Polling resumes after the current job finishes. | Remove extra restart loops. Test with a slow job. |
| Mail could accept invalid UTF-8 and refuse joined emoji. | Invalid text raises `InvalidEmailError` during validation. Subjects accept joined emoji. | Check delivery results. Remove characters that set the reading direction from attachment names and quoted display names. |
| A large Linux heap could leave incremental collection off. | With `server.gc_incremental` enabled, Amber requests incremental collection before growing the heap and warns on refusal. The default is off. | Check startup logs and measure pauses again. |
| Beta.26 used Beryl 0.2.10. Beta.26.1 already uses 0.2.14. | Since Beryl 0.2.12, TLS connections without a post-quantum key exchange log a warning. Beryl 0.2.13 dropped Intel Mac support. | Check your hosts, direct pins and `beryl.tls` logs. |
| Custom job times could omit the `T` or the colon in a zone offset. | The queue rejects those timestamps. | Check stored `scheduled_at` and `created_at` values before restarting workers. |
| A truncated final SMTP reply could count as success. | Delivery reports failure even if the server accepted the mail. | Check acceptance before retrying to avoid duplicates. |

## Go back

Stop the candidate and its workers.
Restore the old revision, tools, configuration, executable and assets.
Reconcile new writes before switching to a verified restore.
Check the schema and row counts.
Run `minecart install --frozen` with the old lock and rerun the old tests.
Check sign-in and a saved record before accepting traffic.
Keep the app offline if it cannot read the restored data safely.

## Coming from Amber 1.x

Start with the [1.x to V2 migration guide](../migration-guide.md).
It covers templates, database drivers and configuration before these beta upgrade steps apply.
