# 0024. Amber emits a separate Set-Cookie field for each queued name

Date: 2026-12-13. Issue: #1859.

Numbered 0014 until it was renumbered for #2020, since other records shared that number. Its old file name was `0014-cookies-per-response.md`.

## What was chosen
Keep the existing behavior when an application queues more than 50 distinct cookies. A later write for one name replaces its pending field. Flushing drains the pending changes once.

## Why
[RFC 6265 section 6.1](https://www.rfc-editor.org/rfc/rfc6265.html#section-6.1) describes the minimum number of cookies a browser should store per domain. The server cannot infer the browser's existing collection from the changes it is about to send.

## Evidence
The response count example in `spec/amber/router/cookies_spec.cr` checks every field by name and value after zero, one, 50 and 51 writes and checks a second flush. See the spec job on this pull request.

## Rejected
- Capping responses at 50 would discard a queued change or turn a successful action into an error for applications that already send more.

## Encoded value budget
Each store refuses a cookie whose value, as it will be sent (after encoding, signing or encryption), exceeds 4,096 bytes, and raises `Amber::Exceptions::CookieOverflow` with `Encoded cookie value exceeds 4096 bytes` before either pending queue changes. Measuring the sent value means one limit covers the plain, signed and encrypted stores: the largest signed input is 3,036 bytes (sent as 4,094 bytes; 3,037 would exceed the budget) and the largest encrypted input is 3,028 bytes (sent as 4,096 bytes), and a plain value is measured after percent-encoding. [RFC 6265 section 6.1](https://www.rfc-editor.org/rfc/rfc6265.html#section-6.1) describes browser capacity per cookie; the name is not counted here, and #1961 decides whether to count it.

The boundary examples in `spec/amber/router/cookies_spec.cr` ("checks the plain value after encoding and retains the last accepted write" and "checks the final sizes of signed, encrypted and permanent values") accept a 4,096-byte sent value and refuse one byte more, accept signed and encrypted inputs of 3,036 and 3,028 bytes and refuse one byte more, and keep the last accepted value after each refusal.

## What would change it
A separate limit on the response header budget with a defined error and a migration plan would warrant revisiting this rule.
