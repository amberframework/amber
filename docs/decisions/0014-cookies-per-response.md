# 0014. Amber emits a separate Set-Cookie field for each queued name

Date: 2026-12-13. Issue: #1859.

## What was chosen
Keep the existing behavior when an application queues more than 50 distinct cookies. A later write for one name replaces its pending field. Flushing drains the pending changes once.

## Why
[RFC 6265 section 6.1](https://www.rfc-editor.org/rfc/rfc6265.html#section-6.1) describes the minimum number of cookies a browser should store per domain. The server cannot infer the browser's existing collection from the changes it is about to send.

## Evidence
The response count example in `spec/amber/router/cookies_spec.cr` checks every field by name and value after zero, one, 50 and 51 writes and checks a second flush. See the spec job on this pull request.

## Rejected
- Capping responses at 50 would discard a queued change or turn a successful action into an error for applications that already send more.

## What would change it
A separate limit on the response header budget with a defined error and a migration plan would warrant revisiting this rule.
