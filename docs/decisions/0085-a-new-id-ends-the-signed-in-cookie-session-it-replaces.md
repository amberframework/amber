# 0085. A new id ends the signed-in cookie session it replaces

Date: 2026-12-25.

## What was chosen

`CookieStore#regenerate_id` lists the ids of a session that is signed in already in `RevokedSessionList`, until that session's own end, before it gives the session a new id. `destroy` lists ids the same way (decision record 0009). A session that is not signed in, meaning that `regenerate_id` never marked it, is not listed. An id that is listed twice stays listed until the later of its two ends. The list in the process keeps that end; an entry in a shared adapter is written again, and its padding of twice the clock skew reaches past the first end.

A session whose id is listed is read as empty, and the response replaces its cookie only when the request writes to the session. An expired session's cookie is still replaced.

## Why

An app calls `regenerate_session!` again when a person changes a password or gains rights. The adapter store deletes the earlier session then. The cookie stores listed nothing, and a later sign-out knew only the newest id. A copy of the earlier cookie stayed signed in for up to `max_age_seconds`.

Listing the id when it is replaced is the one moment at which the server knows it. The list is written before the session changes, so a shared adapter that cannot be reached raises and leaves the session as it was.

A browser can send a request with the earlier cookie beside the one that gives the session a new id. An empty cookie in that answer, arriving last, would replace the new cookie and sign the person out.

Record 0009 says that filling the list takes `session.max_memory_sessions` sign-ins, which the sign-in rate limit governs. Now one signed-in person can also fill it by renewing the session that often, so the guides tell authors to limit those actions too.

## Evidence

`spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr` ("a signed-in session that is given a new id"), `spec/amber/router/session/shared_revocation_clock_skew_spec.cr` ("an id that is listed twice in a shared adapter") and `spec/amber/pipes/session_and_cookie_emission_spec.cr`, for both cookie stores with the list in the process and in a shared adapter.

## Rejected

- Keeping the earlier ids inside the cookie and listing them at sign-out: the earlier copy would work until then, and the cookie would grow with each new id.
- Listing anonymous sessions too: any visitor could fill the list, which record 0009 rules out, and the anonymous copy holds nothing of the signed-in person.

## What would change it

When the list is full, the request that adds one more refuses every session issued up to the second in which that request read its session, and the list is emptied then. A renewal in the same second refuses the renewed session too. A listed session that was issued after that second is readable again; this takes a full list and a request that runs into the next second. An app that renews signed-in sessions often reaches `session.max_memory_sessions` sooner; a report of that reopens the capacity setting.
