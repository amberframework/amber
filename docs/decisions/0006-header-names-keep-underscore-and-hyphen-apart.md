# 0006. Header names that differ by `_` and `-` are different fields

Date: 2026-12-10. Pull request: (this pull request). Issue: none.

## What was chosen
Amber replaces `HTTP::Headers::Key#normalize_byte` (`src/amber/extensions/http_header_names.cr`) so that header names compare by ASCII letter case only. `X_Forwarded_For` and `X-Forwarded-For`, `Content_Length` and `Content-Length`, are kept as separate fields. The replacement applies to every `HTTP::Headers` in a program that requires Amber.

## Why
RFC 9110 section 5.1 defines a field name as a token compared case-insensitively; `_` and `-` are distinct token characters. Crystal's `HTTP::Headers` folds `_` into `-` (a 2015 choice, crystal-lang/crystal#1459), so a request carrying `Content_Length` or `Transfer_Encoding` is framed by them, and `X_Forwarded_For` joins the `X-Forwarded-For` field. A proxy in front of the app treats those names as unrelated fields, so the proxy and the app would disagree on where a request ends or which address sent it.

## Evidence
`spec/amber/extensions/http_header_names_spec.cr`: on the parent commit the underscore examples fail (one field instead of two, a body framed by `Content_Length`); on this branch they pass. `HTTP::Headers::Key` has the same comparison in Crystal 1.20.0 and 1.22.3, the range `shard.yml` declares. A macro in the file fails the build, naming the method, if a later Crystal removes `normalize_byte`.

## Rejected
- Refusing a request whose header names contain `_`: some clients send such names on purpose (custom `X_*` fields behind HAProxy or Envoy), and the RFC allows them.
- Parsing request headers in Amber's own code: a second header parser to keep in step with stdlib, for a one-method difference.
- Leaving stdlib as it is: the request loop would keep framing bodies by `Content_Length`.

## What would change it
Crystal's `HTTP::Headers` stops folding `_` into `-` (then this file is removed), or renames the method (the build fails and names it).
