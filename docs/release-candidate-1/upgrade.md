# Upgrade an Amber V2 beta to 2.0.0-rc.1

The [release notes](../../RELEASE_NOTES_V2_RC1.md) list the versions that belong together.

## Steps for every app

1. Find your starting version in `shard.lock`.
   Save the working revision, lock, tools, executable, assets, configuration and keys.
   Restore a backup to a disposable database.
   For SQLite, stop all users before copying the file and its matching `-wal` and `-journal` files.
   Run [Grant’s checks](https://github.com/crimson-knight/grant/blob/v0.32.6/docs/migration/check-and-repair-sqlite-files.md) on the copy.
2. [Install the tools](install.md).
   Read the tables below before changing the app.
   For older betas, check the [intervening releases](https://github.com/amberframework/amber/releases) for APIs you use.
   Keep the same strong `AMBER_SERVER_SECRET_KEY_BASE` across hosts.
   To generate a new secret privately, run `openssl rand -hex 32`.
3. Wait for the [release table](../../RELEASE_NOTES_V2_RC1.md#pinned-dependencies), including Grant.
   In `shard.yml`, replace old branch or commit selectors with exact versions for the dependencies you use.
   Update them together from the app folder.
   Use this example for a generated SQLite app.

```bash
minecart update amber grant asset_pipeline
grep -A3 '^  amber:' shard.lock
```

Omit unused names.
Include `mysql`, `beryl`, `mica` or `db` if you changed those direct pins.
Check for `2.0.0-rc.1` and compare all changed versions, commits and checksums with the published locks.
Stop on any missing or different value.

Use separate disposable development and test databases.
Unset `DATABASE_URL`, `AMBER_DATABASE_URL` and `AMBER_ENV`.
Run one line at a time and stop at the first failure.
Skip the migration lines for apps without migrations.

```bash
minecart install --frozen
amber database migrate
AMBER_ENV=test amber database migrate
AMBER_ENV=test crystal-alpha spec
amber build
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
Deploy with `AMBER_ENV=production`, matching assets and the new executable.
Restart every worker.

## Changes that can stop compilation

| Before | Now | What to do |
|---|---|---|
| Older betas built with Crystal 1.20 or 1.21. | Amber requires Crystal 1.22.0 or later in the 1.x series. | Update the `crystal` requirement in `shard.yml` and rebuild. |
| JSON helpers returned untyped values. | Parameter and test helpers take a type. | Pass your payload type and decode into a `JSON::Serializable` object. |
| A validation block could take an unused second argument. | `validate` and `validates_if` reject it. | Remove the second argument. Give `validates_if` a block. Use either a method or a block with `validate`. |
| A channel could skip a join check or message handler. | `handle_joined` and `handle_message` must be instance methods with two parameters. | Remove `self.` and extra arguments. Declare `: Nil` on `handle_message`. |
| A hook could name a socket subclass or use a type alias. | Typed parameters must match exactly. | Leave them untyped or use `::Amber::WebSockets::ClientSocket` and `::Amber::WebSockets::Message`. Check the subtype inside the hook. |
| Overloads and hooks on the base channel could hide checks. | Amber rejects conflicting signatures. An identical later definition still replaces the first. | Keep hooks in your subclass or an included module. Rename helpers. Use `previous_def` to keep an earlier check. |
| Tests could subscribe with text or encode a hash. | Both operations take a WebSocket `Message`. | Pass the socket and message to `subscribe_to_channel`. Pass the message to the encoder. |
| Signed variables worked for `settings.params`. | Nesting uses `UInt16`. Multipart body and restore bytes use `UInt64`. Other limits use `UInt32`, including file bytes. | Check ranges before converting. Drop signed suffixes on literals. Use `ParamsConfig::RANGES`. |
| Low-level readers accepted signed limits. | Reader limits are unsigned. `ParameterLimitExceeded` takes and returns a `UInt64` limit. | Update constructors and error handlers. |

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
| Deleting a cookie with a space or percent sign could leave it in place. | Plain reads and deletion prefer the encoded name. Literal getters use the wire name. | Delete signed, encrypted and permanent cookies through their own stores. |
| Some paths with extra slashes matched. | `resources` cleans up declarations. Requests with empty or dot segments get 404. | Fix client links and route expectations. A single trailing slash still works. |
| A semicolon separated form and query pairs. | Only `&` separates pairs. | Update links and form encoders. |
| Child schemas could skip parent rules. | They inherit fields and validations. | Check optional fields and remove duplicate rules. |
| UUID format checks could reject compact or URN values. | They accept both, like typed UUID fields. | Add a pattern if you require hyphens. |
| OpenAPI assumed status 200. | An undeclared response appears under `default`. | Declare the status and schema or regenerate clients. |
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
| Zero or very long client timeouts could pass. | `Amber::HTTP2::Client` accepts one nanosecond through 2,147,483,647 milliseconds. | Use `nil` to disable `response_head_timeout`, `body_read_timeout` or `request_timeout`. |
| Connecting or reading buffered bytes could outlast a request. | The deadline covers both. Abandoning a request can raise `AbandonedError`. | Budget for the connection. Handle `TimeoutError` and cancellation. |
| An idle HTTP/2 connection could wait for a ping. | It closes on `idle_timeout`. | Check reuse with your normal delay between requests. |
| A released tunnel could report end of stream with unread bytes. | A direct read raises `StreamClosedError`. | Handle a closed tunnel separately. |
| Restarting your own worker could run two polling loops. | Polling resumes after the current job finishes. | Remove extra restart loops. Test with a slow job. |
| Mail could accept invalid UTF-8 and refuse joined emoji. | Invalid text raises `InvalidEmailError` during validation. Subjects accept joined emoji. | Check delivery results. Remove characters that set the reading direction from attachment names and quoted display names. |
| A large Linux heap could leave incremental collection off. | Amber enables it before growing the heap and warns on refusal. | Check startup logs and measure pauses again. |
| Beta.26 used Beryl 0.2.10. | Beryl 0.2.14 drops Intel Mac support and warns on TLS connections without a post-quantum key exchange. | Check your hosts, direct pins and `beryl.tls` logs. |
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

Start with the [1.x to V2 migration guide](https://github.com/amberframework/amber/blob/v2-dev/docs/migration-guide.md).
It covers templates, database drivers and configuration before these beta upgrade steps apply.
