# 0009. Sessions expire after session.max_age_seconds (default two weeks), and sign-out revokes a cookie session through a list kept in the session adapter

Date: 2026-12-10. Pull request: #1858. Issue: none (session handling stability work).

## What was chosen
A new typed setting, `session.max_age_seconds` (default 1,209,600, two weeks; valid 1 to 34,560,000), is the longest a session lives from its first write or from sign-in (`regenerate_id`), in every store. The cookie stores keep the issue time inside the signed or encrypted session as `_issued_at`; the adapter store keeps it in the encrypted cookie beside the session id (`<issued_at>|<session id>`). Both refuse an older session when it is read, and the adapter store also caps the server's time to live at the end of the lifetime, so `expires: 0` no longer leaves a session on the server with no time to live. `session.expires` is now checked to 0 to 34,560,000. `CookieStore#destroy` (sign-out) lists the session id in a `RevokedSessionList`, kept in the adapter `session.adapter` names (`memory` by default), for the rest of the session's lifetime; a cookie session whose id is listed is read as empty.

## Why
A cookie session holds everything in the visitor's cookie, so a copied cookie worked forever, sign-out included, because the payload had no issue time and nothing on the server could refuse it. An issue time inside the signature bounds the life of any copy. Revocation needs something on the server; every Amber app already configures a session adapter (`memory` unless set), so a list of revoked ids there needs no new setting and no application code: `session.destroy`, which generated sign-out actions already call, revokes. Each entry lasts only until the session would have expired anyway, so the list holds at most the sign-outs of one lifetime. The two-week default matches the `expires` that `amber new` writes, so a generated app keeps its users signed in as long as before. 34,560,000 seconds (400 days) is the cap browsers put on a cookie's lifetime (RFC 6265bis, sections 5.6.1 and 5.6.2).

## Evidence
- `spec/amber/router/session/session_lifetime_and_sign_out_spec.cr`, "reproductions": a copy of the sign-in cookie replayed after sign-out reads `user_id` on the parent commit and reads nothing here, for `signed_cookie` and `encrypted_cookie`; a cookie session issued an hour and a minute ago (lifetime one hour) is read on the parent and refused here; an adapter session with `expires: 0` gets no time to live on the parent and one of `max_age_seconds` here.
- Boundary specs in the same file: a session exactly `max_age_seconds` old is read, one second older is refused, for both stores.

## Rejected
- An issue time plus a per-user generation the app bumps at sign-out: Amber has no user model, so every app would have to store the generation and check it on each request, and a sign-out would end that user's sessions on every device. An app that wants "sign out everywhere" can still build it on `_issued_at`.
- A per-session nonce stored on the server for every cookie session (an allow list): every cookie session would then need a server entry, which is what `store: adapter` already is; with the per-process `memory` adapter, a multi-process app would sign visitors out whenever a request reached another process.
- A sliding lifetime for cookie sessions: the cookie would have to be rewritten on every request.
- Reusing `session.expires` as the lifetime: its default 0 means a cookie that ends with the browser session, and making it two weeks would turn every default session cookie into a persistent one.

## What would change it
Revocations lost in practice: the `memory` adapter's list is per process and shares `session.max_memory_sessions` with any adapter sessions, so a multi-process app needs a shared adapter (Redis) for every process to see a sign-out, and more sign-outs within one lifetime than `max_memory_sessions` drop the oldest entries. Reports of either, or of apps that need every device signed out at once, reopen the choice in favor of a per-user generation.
