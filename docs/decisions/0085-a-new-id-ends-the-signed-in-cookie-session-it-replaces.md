# 0085. A new id ends the signed-in cookie session it replaces

Date: 2026-12-25.

## What was chosen

`CookieStore#regenerate_id` lists the ids of a session that is signed in already in `RevokedSessionList`, until that session's own end, before it gives the session a new id. `destroy` lists ids the same way (decision record 0009). A session that is not signed in, meaning that `regenerate_id` never marked it, is not listed. An id that is listed twice stays listed until the later of its two ends. The list in the process keeps that end; an entry in a shared adapter is written again, and its padding of twice the clock skew reaches past the first end.

A session whose id is listed is read as empty, and the response replaces its cookie only when the request writes to the session. An expired session's cookie is still replaced.

When the list in the process is full, the id that is one too many makes the list refuse every session issued up to a cut-off, and empties it (decision record 0009). The cut-off is the second in which the list overflows. It is read from the server's clock under the lock that guards the list. It only moves forward: a later overflow at an earlier second keeps the later cut-off. When a session that was revoked here has an issue time after that second, the cut-off is that issue time, so a clock that stepped backward makes no ended session readable.

A session issued in the second of the cut-off is refused. A session that starts after the overflow gets the clock's second as its issue time, or the second after the cut-off when the clock has not passed the cut-off yet. So the renewed session of the request that overflows the list stays readable.

A cookie session issued more than 300 seconds ahead is read as empty (decision record 0009). When the cut-off is ahead of the clock, those 300 seconds are counted from the cut-off. So after a clock that ran ahead is corrected, people can sign in at once, however large the correction was. The revoked list keeps such a session's id until the session's own end, for at most 2,147,483,647 seconds (68 years), the largest lifetime an entry can have.

A shared adapter has no cut-off. It lists every id, and a new session's issue time is the server's clock.

## Why

An app calls `regenerate_session!` again when a person changes a password or gains rights. The adapter store deletes the earlier session then. The cookie stores listed nothing, and a later sign-out knew only the newest id. A copy of the earlier cookie stayed signed in for up to `max_age_seconds`.

Listing the id when it is replaced is the one moment at which the server knows it. The list is written before the session changes, so a shared adapter that cannot be reached raises and leaves the session as it was.

A browser can send a request with the earlier cookie beside the one that gives the session a new id. An empty cookie in that answer, arriving last, would replace the new cookie and sign the person out.

Until #2447 the cut-off was the second in which the overflowing request read its session. A session that was issued and ended between that second and the overflow was gone from the list and newer than the cut-off, so a copy of its cookie was signed in again. A second overflow by a request that read its session earlier moved the cut-off back.

Issue times are whole seconds. A session issued in the second of the overflow may be one that the emptied list held, and nothing on the server can tell any more. Refusing it costs a person one more sign-in. Accepting it could bring an ended session back.

Record 0009 says that filling the list takes `session.max_memory_sessions` sign-ins, which the sign-in rate limit governs. Now one signed-in person can also fill it by renewing the session that often, so the guides tell authors to limit those actions too.

## Evidence

`spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr` ("a signed-in session that is given a new id" and "the second a full revoked list records (#2447)"), `spec/amber/router/session/shared_revocation_clock_skew_spec.cr` ("an id that is listed twice in a shared adapter") and `spec/amber/pipes/session_and_cookie_emission_spec.cr`, for both cookie stores with the list in the process and in a shared adapter.

## Rejected

- Keeping the earlier ids inside the cookie and listing them at sign-out: the earlier copy would work until then, and the cookie would grow with each new id.
- Listing anonymous sessions too: any visitor could fill the list, which record 0009 rules out, and the anonymous copy holds nothing of the signed-in person.
- Taking the cut-off from the overflowing request, as before #2447: that request can be older than a session that was ended meanwhile.
- Counting the 300 seconds from the clock alone: after a correction of an hour, an overflow would keep everyone from signing in for 55 minutes.
- Giving the renewed session the clock's second: the request that overflows the list would always sign its own visitor out.

## What would change it

An overflow signs out everyone whose session was issued up to the cut-off. An app that renews signed-in sessions often reaches `session.max_memory_sessions` sooner; a report of that reopens the capacity setting.
