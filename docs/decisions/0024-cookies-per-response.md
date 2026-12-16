# 0024. Amber emits a separate Set-Cookie field for each queued name

Date: 2026-12-13. Issue: #1859. Amended 2026-12-16 for #1961 (the name counts toward the size budget).

Numbered 0014 until it was renumbered for #2020, since other records shared that number. Its old file name was `0014-cookies-per-response.md`.

## What was chosen
Keep the existing behavior when an application queues more than 50 distinct cookies. A later write for one name replaces its pending field. Flushing drains the pending changes once.

## Why
[RFC 6265 section 6.1](https://www.rfc-editor.org/rfc/rfc6265.html#section-6.1) describes the minimum number of cookies a browser should store per domain. The server cannot infer the browser's existing collection from the changes it is about to send.

## Evidence
The response count example in `spec/amber/router/cookies_spec.cr` checks every field by name and value after zero, one, 50 and 51 writes and checks a second flush. See the spec job on this pull request.

## Rejected
- Capping responses at 50 would discard a queued change or turn a successful action into an error for applications that already send more.

## Encoded name and value budget
Amended for #1961 (2026-12-16): the name now counts.

Each store refuses a cookie whose encoded name plus its value, as it will be sent (after encoding, signing or encryption), exceeds `MAX_COOKIE_SIZE` (4,096) bytes, and raises `Amber::Exceptions::CookieOverflow` with `Cookie name and encoded value exceed 4096 bytes together` (`Amber::Router::Cookies::COOKIE_OVERFLOW_MESSAGE`) before either pending queue changes. This is the measure [draft-ietf-httpbis-rfc6265bis-22 section 5.6](https://datatracker.ietf.org/doc/html/draft-ietf-httpbis-rfc6265bis-22#section-5.6) step 5 gives browsers: a user agent ignores a cookie whose name and value together exceed 4,096 octets, so Amber never queues one the browser would drop. Attributes are not counted: rfc6265bis-22 section 5.6 counts only the name and value, and gives each attribute value its own 1,024-byte limit, which Amber already checks for Path, Domain and extensions.

Measuring the sent value means one limit covers the plain, signed and encrypted stores, and the largest input depends on the name. For the default session cookie `amber.session` (13 bytes): the largest plain value is 4,083 bytes; the largest signed input is 3,027 bytes (sent as 4,082 bytes; 3,028 would send 4,086); the largest encrypted input is 3,016 bytes (sent as 4,080 bytes; 3,017 would send 4,084). For a one-byte name the edges are 4,095, 3,036 and 3,025 bytes. A name alone may use the whole budget: a 4,096-byte name with an empty value is accepted and a 4,097-byte name refused.

The boundary examples in `spec/amber/router/cookies_spec.cr` ("checks the plain value after encoding and retains the last accepted write", "counts the cookie name: amber.session holds 4083 value bytes, and a name alone holds 4096", "checks the final sizes of signed, encrypted and permanent values" and "recomputes the signed and encrypted input edges for the amber.session name") accept each edge and refuse one byte more with the exact message, and keep the last accepted value after each refusal.

### Rejected
- Name plus value plus attributes (the RFC 6265 section 6.1 wording "as measured by the sum of the length of the cookie's name, value, and attributes"): that sentence sets a minimum a browser should store, not a limit browsers apply, and counting attributes would refuse cookies every browser keeps, such as a 4,000-byte value with a long Path.
- The value alone (Amber's rule from #1859 until #1961): it accepted cookies, such as an encrypted `amber.session` near the limit, that browsers silently drop.

## What would change it
A separate limit on the response header budget with a defined error and a migration plan would warrant revisiting this rule.
