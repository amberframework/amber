# 0089. OpenSSL is a supported build choice for HTTPS and SMTP

Date: 2026-12-30. Pull request: #2503. Issue: #2504.

## What was chosen

An app that requires `amber/tls` uses Beryl by default.
Building with `-Duse_openssl` selects OpenSSL for the listener and SMTP.
Both listeners require TLS 1.3.
Only the fallback accepts TLS 1.2 for mail.
The HTTP/2 client stays on Beryl.
This replaces the removal of the flag that [the linkage plan](../plans/zero-external-linkage.md) recorded on 2026-11-28.

## Why

An operator may need to reach an SMTP service that offers only TLS 1.2.
That choice has no bearing on the protocols a web client can use.
Both backends take the app's existing settings.
An unsupported setting stops startup so the operator can decide what to offer.
Crystal 1.22.0 switches on option bits that OpenSSL 3 uses for other features.
With kernel TLS among them, closing a connection failed when the client had closed it first.
The fallback turns those bits off, as Crystal 1.22.1 does.

## Evidence

Commit `67683770` introduced a one-release opt-out.
[PR 1485](https://github.com/amberframework/amber/pull/1485) removed it.
Commit `cd80613f` later added listener settings on Beryl.
The [TLS examples](../../spec/amber/ssl/tls_opt_in_spec.cr) check the protocol
boundaries against both builds.
[The linkage check](../../scripts/check_linkage.sh) inspects both binaries.

## Rejected

- A runtime switch would link OpenSSL into every TLS app.
- Dropping a group that the library cannot use would silently change the operator's policy.

## What would change it

Revisit the mail version boundary when the services that require TLS 1.2 support TLS 1.3.
