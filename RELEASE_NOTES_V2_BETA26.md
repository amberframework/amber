# Amber 2.0.0-beta.26

A security release on top of [beta.25](https://github.com/amberframework/amber/releases/tag/v2.0.0-beta.25).
It keeps the same compiler, dependency pins and configuration.
Most apps change one line in `shard.yml`. Read the [upgrade notes](#upgrade-notes) first if your app
has one of these:

- `halt!` or `redirect_to` inside a format's block of `respond_with`
- a queue adapter that reads stored jobs with `Amber::Jobs::JobEnvelope.from_json`
- an action that calls `regenerate_session!` for a person who is signed in already

## Security

This release fixes one security issue of medium severity in the Amber V2 betas. We found it ourselves.

### A cookie session stayed signed in after `regenerate_session!` replaced it

**Affected:** apps on 2.0.0-beta.12 to beta.25 that keep the session in the cookie (`signed_cookie`, the
default, or `encrypted_cookie`) and call `regenerate_session!` more than once in a session, for example
at sign-in and again when the person changes a password. Through beta.11 these stores kept the session on
the server. The `adapter` store is not affected from beta.19 on.

On beta.22 to beta.25 the browser got a new session, but the earlier cookie stayed valid. Someone who
held a copy of it stayed signed in until `session.max_age_seconds`. Signing out did not end it either.

Beta.12 to beta.21 had no `session.max_age_seconds` and no list of ended sessions, so a copy of any cookie
session stayed valid, also after a sign-out. On beta.12 to beta.18 `regenerate_session!` left a cookie
session as it was.

Replacing a signed-in session now ends the earlier one at once. As for sign-outs, use a shared
`session.adapter` when the app has several processes, or when this must last through a restart: the default
list is in memory, and a restart empties it.

**After you update,** the server knows only the sessions that are replaced from then on. To end the ones
replaced before, change the app's secret. That signs everyone out.

**If you can't update yet,** use the `adapter` session store. On beta.12 to beta.18 the action must also
read the session, for example `session[:user_id]`, before it calls `regenerate_session!`; without that the
call does nothing. On beta.22 to beta.25 a shorter `session.max_age_seconds` also helps.

Advisory: "A cookie session stays signed in after `regenerate_session!` replaces it", on the
[advisories page](https://github.com/amberframework/amber/security/advisories).

## Fixed

- `halt!` and `redirect_to` inside a format's block of `respond_with` are the whole answer. The body was
  the status as text, such as `403`. `context.halted?` tells whether `halt!` has answered (#2389).
- `Amber::Pipe::CORS#credentials=` and `#origins=` keep the earlier policy when they refuse a value. An
  app that rescued the error sent credentials to the origin `null`, which any page can send (#2369).
- An SMTP reply that is cut off by a closed connection fails the delivery. It could count as delivered
  (#2415).
- A stored job with an invalid time raises `JSON::SerializableError`, which names the field (#2409).
- Text that is not valid UTF-8 fails a schema's `pattern:`, `format:` or `filename_pattern:` like any
  other text that does not match. It was a 500. A schema's error messages are valid UTF-8 (#2408).

The [changelog](CHANGELOG.md) lists every change.

## Upgrade notes

### Halts and redirects in `respond_with`

- `html { halt!(403, "Forbidden") }` sent the text `403` as `text/html`. It sends `Forbidden` as
  `text/plain`. A redirect sends `Redirecting to` and the address. Update a test that compares this body.
- To send a page with the status of a halt, call `halt!` before `respond_with` or beside its formats.
- `halt!(200)` inside `respond_with(201)` answers 200. It answered 201.

### Sessions

- Limit how often one person can call an action that renews a signed-in session. Each call adds one id to
  the revoked list. When the list is full, the request that adds one more ends every cookie session issued
  up to the second in which that request read its session.
- A request that arrives with the replaced cookie reads an empty session.
- In the `signed_cookie` and `encrypted_cookie` stores, the response to a request with the cookie of a
  session that was signed out or replaced sends `Set-Cookie` only when the action writes to the session. For
  a signed-out session it always sent an empty one before. Update a test that expects that cookie.

The [session guide](docs/guides/cookies-and-sessions.md) has the rules.

### Stored jobs

- `JobEnvelope.from_json` refuses text after the zone, a missing `T`, hour 24 and an offset without its
  colon (`+0530`). It accepted them. Jobs that Amber stored itself stay readable.
- A queue adapter that rescued `Time::Format::Error` or `ArgumentError` rescues `JSON::ParseException`.

### Mail

- A delivery whose last reply was cut off now raises. The server may have accepted that mail, so sending
  it again can deliver it twice.

### Update the version

From beta.25, change the Amber line in `shard.yml` and update the lock:

```yaml
dependencies:
  amber:
    github: amberframework/amber
    version: 2.0.0-beta.26
```

```bash
minecart update amber
minecart install --frozen
```

Commit both files. From an older release, follow the
[beta.25](RELEASE_NOTES_V2_BETA25.md#upgrade-notes) and
[beta.24](RELEASE_NOTES_V2_BETA24.md#upgrade-notes) upgrade notes first.

### Apps with Grant or asset_pipeline

Move Grant to [0.32.5](https://github.com/crimson-knight/grant/releases/tag/v0.32.5) and asset_pipeline to
[0.44.3](https://github.com/amberframework/asset_pipeline/releases/tag/v0.44.3). Both pin the same
versions of Beryl and Mica as Amber, so one app can use them all.

- Grant 0.32.5 repairs `return` and `break` in transaction blocks, which could lose saved rows on every
  database. Read [its notes](https://github.com/crimson-knight/grant/releases/tag/v0.32.5) first.
- On MySQL, update Grant before crystal-mysql 0.22.1, or both together. crystal-mysql 0.22.0 still works.
- From Grant 0.32.3 or earlier with `grant/adapter/sqlite/grant_engine`, follow the
  [steps of beta.25](RELEASE_NOTES_V2_BETA25.md#apps-with-grant) as well.
- asset_pipeline 0.44.3 is a much smaller download: 29 MB instead of 708 MB.

| Shard | Version | Commit | Checksum in `shard.lock` |
|---|---|---|---|
| `grant` | 0.32.5 | `5e6e3dbd77194c699ac4da30b0fc57a4cb7dba4b` | `sha256-v2:785fdd77cc8b05ba3171326f577379a5acaa6c8caf0d41ed0c28faa84918239b` |
| `asset_pipeline` | 0.44.3 | `8cf6749bfc6df133d0fcc646a37216141e97906d` | `sha256-v2:b1a8a42f52a0c13ab4dc0b2818be37726a70c1273221f900a851e2c0b121ca0a` |

## Pinned dependencies

| Dependency | Version |
|---|---|
| Crystal | `>= 1.22.0, < 2.0` |
| Beryl | 0.2.10 |
| Mica | 0.10.6 |

Beryl 0.2.10 has three published notices (two medium, one low), fixed in 0.2.14. Amber's servers do not
reach them. Outgoing TLS connections, `Amber::HTTP2::Client` and the mailer, can. A later release moves
Amber, Grant and asset_pipeline together.

`shard.lock` holds the checksum of each.
