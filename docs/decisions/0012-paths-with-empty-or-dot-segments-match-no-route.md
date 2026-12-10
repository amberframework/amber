# 0012. A request path with an empty or dot segment matches no route and answers 404

Date: 2026-12-10. Pull request: #1873. Issue: None.

## What was chosen
`Amber::Router::Router#match` returns no route for a path that has an empty segment before its last byte (`//admin`, `/admin//`, `/a//b`) or a segment that is `.` or `..`, each dot written as `.`, `%2E` or `%2e` (RFC 3986, section 3.3; WHATWG URL Standard, path state). The request then answers 404 like any unknown path. One trailing slash (`/admin/`) still matches, as it did before. When a path ends in a response extension, the path with the extension cut off is matched only when it passes the same check and does not end in `/`; otherwise the path is matched as sent, extension included.

## Why
The route table used to skip empty segments, so `//admin` and `/admin//` reached the action drawn for `/admin`, and a glob captured `a//b` as `a/b`. A path is a sequence of segments (RFC 3986, section 3.3), and an empty segment is one of them, so `//admin` names a different resource from `/admin`. Refusing those spellings means whatever reaches the `/admin` action was spelled `/admin` (or `/admin/`). A 404 needs no new response path: the existing not-found handling, logging and error pages apply unchanged.

## Evidence
- `spec/amber/router/empty_path_segments_spec.cr` fails on the parent commit: `//admin`, `/admin//`, `POST //admin//users` and `/files/a//b` matched there; on this branch they answer 404 over a real connection and the protected action never runs.
- The check scans the path bytes in place and allocates nothing; the allocation ceiling specs in `spec/amber/allocation_ceilings/` still pass (unverified on Linux until CI runs them).

## Rejected
- A 308 redirect to the path with empty segments removed (what `HTTP::StaticFileHandler` does with a 302): it makes the router answer, with a redirect, paths no route declares, and it re-sends a POST body to the new location. The redirect target is built from the request, so `//host/x` must be written carefully to avoid a protocol-relative `Location`. An app that wants the redirect can add a pipe before the router.
- Fixing the segment walk inside `RouteSet` so an empty segment is a real segment: correct, but it touches three matching strategies (`find`, `find_best`, `find_span`) and glob capture, and would still need a separate answer for dot segments. The guard at `#match` gives one rule for every strategy.

## What would change it
Reports from apps that need doubled slashes inside a glob capture (for example a path that carries a URL such as `/proxy/https://host`); that would move the rule into the glob capture and keep it at `#match` for fixed and variable segments.
