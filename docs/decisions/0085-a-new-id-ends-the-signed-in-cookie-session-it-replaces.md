# 0085. A new id ends the signed-in cookie session it replaces

Date: 2026-12-25.

## What was chosen

`CookieStore#regenerate_id` lists the ids of a session that is signed in already in `RevokedSessionList`, until that session's own end, before it gives the session a new id. `destroy` lists ids the same way (decision record 0009). A session that is not signed in, meaning that `regenerate_id` never marked it, is not listed. An id that is listed twice stays listed until the later of its two ends. The list in the process keeps that end; an entry in a shared adapter is written again, and its padding of twice the clock skew reaches past the first end.

A session whose id is listed is read as empty, and the response replaces its cookie only when the request writes to the session. An expired session's cookie is still replaced.

When the list in the process is full, the id that is one too many makes the list refuse every session issued up to a cut-off, and empties it (decision record 0009). The cut-off is the second in which the list overflows. It is read from the server's clock under the lock that guards the list. It only moves forward: a later overflow at an earlier second keeps the later cut-off. When a session that was revoked here has an issue time after that second, the cut-off is that issue time. So a clock that stepped backward makes no session readable that the list still holds when it overflows.

A full list first drops the entries that had ended when the request read its session. An entry has ended when the clock equals its end. The clock can have run ahead then and be corrected later (#2453). So each entry keeps the session's issue time beside its end, and the list remembers the latest end and the latest issue time among the entries it dropped. Reading a session, ending one and starting one each read the clock under the lock. The first of them that finds the clock before that latest end raises the cut-off to that latest issue time, logs a warning, and forgets the two times, because the cut-off covers the dropped sessions from then on. A session that starts afterward gets a later issue time and is read. An entry whose issue time is not known counts as issued in the second of its end, the latest it can be; the cookie stores always know the issue time.

A cookie session keeps two times apart:

- `_issued_at`, the issue time, is what the cut-off is compared with. It is the clock's second, or the second after the cut-off when the clock has not passed the cut-off yet. A session issued in the second of the cut-off is refused.
- `_started_at`, the start, is the clock's second. It is written only when it differs from the issue time, and a renewal that gives equal times removes it. The session's age, the 300 seconds that a session may be ahead of the clock, and the time its id stays listed are counted from the start, or from the issue time when the key is absent. A session whose start cannot be read is read as empty, as one whose issue time cannot be read is.

Both times come from one reading of the clock under the lock of the list. So the renewed session of the request that overflows the list stays readable. After a clock that ran ahead is corrected, people can sign in at once, however large the correction was, and their sessions end `max_age_seconds` after they started. A restart of the process empties the list and its cut-off; it ends none of these sessions.

A shared adapter has no cut-off. It lists every id, and both times of a new session are the server's clock, so `_started_at` is never written.

Decision record 0009 counts a session's lifetime and the 300 seconds from its issue time. That still holds for every session without `_started_at`; for the others the start takes that place.

## Why

An app calls `regenerate_session!` again when a person changes a password or gains rights. The adapter store deletes the earlier session then. The cookie stores listed nothing, and a later sign-out knew only the newest id. A copy of the earlier cookie stayed signed in for up to `max_age_seconds`.

Listing the id when it is replaced is the one moment at which the server knows it. The list is written before the session changes, so a shared adapter that cannot be reached raises and leaves the session as it was.

A browser can send a request with the earlier cookie beside the one that gives the session a new id. An empty cookie in that answer, arriving last, would replace the new cookie and sign the person out.

Until #2447 the cut-off was the second in which the overflowing request read its session. A session that was issued and ended between that second and the overflow was gone from the list and newer than the cut-off, so a copy of its cookie was signed in again. A second overflow by a request that read its session earlier moved the cut-off back.

Issue times are whole seconds. A session issued in the second of the overflow may be one that the emptied list held, and nothing on the server can tell any more. Refusing it costs a person one more sign-in. Accepting it could bring an ended session back.

The sessions that this cut-off refuses beside the dropped ones were issued no later than the latest of them. They have the same lifetime, so each would have ended by that latest end anyway. Only a session that carries a start could have lived longer: sessions that share an issue time ahead of the clock are refused together. It costs each of those people one more sign-in.

Record 0009 says that filling the list takes `session.max_memory_sessions` sign-ins, which the sign-in rate limit governs. Now one signed-in person can also fill it by renewing the session that often, so the guides tell authors to limit those actions too.

## Evidence

`spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr` ("a signed-in session that is given a new id", "the second a full revoked list records (#2447)", "a session that starts while the cut-off is ahead of the clock (#2447)" and "a full list that dropped ended entries while the clock was ahead (#2453)"), `spec/amber/router/session/shared_revocation_clock_skew_spec.cr` ("an id that is listed twice in a shared adapter") and `spec/amber/pipes/session_and_cookie_emission_spec.cr`, for both cookie stores with the list in the process and in a shared adapter.

## Rejected

- Keeping the earlier ids inside the cookie and listing them at sign-out: the earlier copy would work until then, and the cookie would grow with each new id.
- Listing anonymous sessions too: any visitor could fill the list, which record 0009 rules out, and the anonymous copy holds nothing of the signed-in person.
- Taking the cut-off from the overflowing request, as before #2447: that request can be older than a session that was ended meanwhile.
- One time for both purposes, with the 300 seconds counted from the clock: after a correction of an hour, an overflow would keep everyone from signing in for 55 minutes.
- One time for both purposes, with the 300 seconds counted from the cut-off: a session that starts before the clock reaches the cut-off would outlive `max_age_seconds` by the whole correction, and a restart would refuse it.
- Raising the cut-off whenever ended entries are dropped, without waiting for a correction: sessions that share an issue time ahead of the clock would be signed out by an ordinary clock.
- Keeping ended entries for longer before they are dropped: no length covers every correction, and a full list would refuse everyone sooner.
- Comparing the latest end with the time the request read its session: a request that is older than the drop would raise the cut-off with no correction.
- Giving the renewed session the clock's second as its issue time: the request that overflows the list would always sign its own visitor out.

## What would change it

An overflow signs out everyone whose session was issued up to the cut-off. An app that renews signed-in sessions often reaches `session.max_memory_sessions` sooner; a report of that reopens the capacity setting.
