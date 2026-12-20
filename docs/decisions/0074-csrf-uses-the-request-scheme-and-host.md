# 0074. CSRF uses the resolved request scheme and Host

Date: 2026-12-19. Pull request: #2291. Issue: #2283.

## What was chosen

When Fetch Metadata is absent, compare a supplied Origin with the scheme
from `request.scheme` and the authority in `Host`. Compare effective ports,
including the defaults for HTTP and HTTPS. The app can also trust whole
origins in `csrf.trusted_origins`. The list starts empty. Every unsafe
request still needs a token.

## Why

Amber already resolves the browser-facing scheme at a trusted proxy.
The proxy must preserve the public Host. Reusing that boundary keeps the
CSRF check consistent with secure cookies and transport security headers.

## Evidence

- [RFC 6454 sections 5 and 6](https://www.rfc-editor.org/rfc/rfc6454#section-5) define origin comparison and serialization.
- `src/amber/router/request_scheme.cr` resolves the configured header family for trusted peers.
- `spec/amber/pipes/csrf_spec.cr` checks both proxy families, peer trust and differences in scheme, host and port.

## Rejected

- Comparing only the authority would treat an HTTP page and an HTTPS page on the same host as the same origin.
- Reading a forwarded host independently would introduce a second proxy trust policy.

## What would change it

Revisit the authority source if Amber adds a shared public authority
resolver that authenticates the proxy and selects its forwarding headers.
