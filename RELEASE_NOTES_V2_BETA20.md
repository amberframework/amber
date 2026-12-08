# Amber 2.0.0-beta.20

Amber 2.0.0-beta.20 moves to [Beryl 0.2.10](https://github.com/amberframework/beryl/releases/tag/v0.2.10)
and [Mica 0.10.2](https://github.com/amberframework/mica/releases/tag/v0.10.2).
Grant 0.31.1 is the Grant release that pairs with this beta, and
crystal-mysql 0.21.1 the MySQL driver release. It also carries the routing,
controller, flash, `Accept` and jobs fixes merged since beta.19.

**Security: built with Crystal 1.20.x or 1.21.0? Upgrade.** An attacker
could hide a second request in a request body the application leaves unread,
and the server ran it (HTTP request smuggling on a keep-alive HTTP/1.1
connection; #1619, below). Apps on 2.0.0-beta.19 are affected by default, and
apps on 2.0.0-beta.18 when they set a connection timeout. Crystal 1.21.1 and
later were never affected.

The current Amber CLI is 2.0.22, which generates apps pinned to
2.0.0-beta.19. Move an app to this beta by hand (see Upgrading).

## Changes

Read the entries marked "Upgrade note" and "Changed" before you upgrade.

- **Mica 0.10.2 and Beryl 0.2.10.** Beryl 0.2.10: see its
  [release notes](https://github.com/amberframework/beryl/releases/tag/v0.2.10).
  Mica 0.10.2: a small HTTP/2 response takes 4 fewer locks, and a received
  DATA frame on the stream used last skips the stream table. Grant 0.31.1
  pins the same two releases, and crystal-mysql 0.21.1 the same Beryl.

- **Routing allocates 80 bytes less per request (#1608).** The check that a
  request's method is uppercase ASCII letters, added in 2.0.0-beta.19, reads
  the bytes in place instead of building an iterator. Every method gets the
  same answer as before.

- **Security: a request whose body an action, a 404 or a halted filter never
  reads no longer desyncs a keep-alive connection on Crystal before 1.21.1
  (#1619).** Amber replaces `request.body` with a connection-deadline wrapper
  (and, for a form, a size-bounded or re-readable reader). On Crystal 1.20.x
  and 1.21.0 the standard library's HTTP/1.1 loop checks `request.body` only
  after the handler and does not recognize the wrapper, so it kept a
  connection whose body was left unread and parsed the leftover bytes as the
  next request. With default connection deadlines (on since 2.0.0-beta.19) a
  POST whose body the application ignores (an action that does not read it, a
  404, or a before_action that halts) let a request smuggled in that body
  run. 2.0.0-beta.18 is affected when the app sets a connection timeout.
  Amber now records the body the server built and restores it when the
  request ends, so the server's loop closes a connection whose body was left
  unread. Crystal 1.21.1 and later, and Amber's own request loop on Crystal
  1.22 and later, were never affected. Applications that cannot move off
  Crystal 1.20.x or 1.21.0 at once can turn the connection deadlines off,
  which stops the body from being wrapped: set
  `server.keep_alive_timeout_seconds: 0`, and, when the app sets any of
  `request_head_timeout_seconds`, `request_body_timeout_seconds`,
  `write_timeout_seconds` or `keep_alive_timeout_under_pressure_seconds`, set
  those to `0` as well (they are `0` by default, so a default app needs only
  the keep-alive line). This gives up the idle keep-alive timeout and
  whichever of those deadlines were in use; upgrading Crystal to 1.21.1 or
  later, or taking this fix, is the real remedy.

- **Reading `HTTP::Request#method` leaves the request body as it was
  (#1597).** Amber's `method` looks for a `_method` form field, and used to
  replace or drain the body to do it: a form body could not be rewound, and
  a multipart body over 8 MiB, or a chunked one, reached the action empty.
  A body that can be rewound is now the same object at the same position. A
  body that streams is searched only when it can be put back whole: it has
  a `Content-Length` within `params.max_form_body_bytes` (URL-encoded) or
  `params.max_multipart_restore_bytes` (multipart), both 8 MiB by default.
  Any other body is left unread for the action, which reads it through
  `params` or `request.body`. As before, a multipart body over
  `max_multipart_restore_bytes` is read once: after `params` (which the CSRF
  pipe reads) `request.body` is empty.
  - **Changed: `_method` in a large or chunked form.** A `_method` field in
    a multipart body over `max_multipart_restore_bytes`, or in a form body
    sent without a `Content-Length`, no longer chooses the route; the
    request is routed as a POST. Put the method in the query string
    (`action="/photos/1?_method=PATCH"`), send `X-HTTP-Method-Override`, or,
    for a large form with a `Content-Length`, raise
    `params.max_multipart_restore_bytes`. An app that sets it to `0` does
    the same for every multipart form.
  - The size limits hold for a POST form whoever reads it. A body declared
    longer than `max_form_body_bytes` or `max_multipart_body_bytes` is
    answered 400 before it is read, and a body of unknown length is answered
    400 by the read that passes the limit, `request.body` included. This
    now also covers a POST with `_method` in its query string.
  - `method` no longer raises for a form body that breaks a parameter limit
    or is malformed. Routing answers 400 as before.
  - `Amber::HTTP2::Client` sends the method the caller gave, over HTTP/2
    and HTTP/1.1, whatever `_method` field the form holds.

- **Controller filters run in subclasses and stop after a halt; an action
  keeps the body it wrote (#1558).** A subclass runs its parent's
  `before_action` and `after_action` filters as well as its own, and a
  second block in one class adds to the first (each block used to replace
  the filters before it). An empty filter block runs nothing (it raised
  `KeyError`). When a before filter calls `halt!` or `redirect_to`, no
  later filter runs. `halt!(403, "Access denied")` in an action sends
  "Access denied", not "403". `redirect_to` with `params:` joins them to a
  location's existing query string with `&`, and places them before a
  `#fragment`.
  - Upgrade note: an action that writes the response (for example with
    `respond_with`, `halt!` or `redirect_to`) and then returns a different
    value now sends what it wrote, not the returned value.
  - Upgrade note: a parent controller's filters now run in its subclasses.
    Review the filters on `ApplicationController` and other parents: they
    now run for every subclass action they match.
  - Upgrade note: `redirect_back` without a `Referer` header raises
    `Exceptions::Controller::Redirect` (it raised `KeyError`).

- **A route drawn in a namespace keeps its prefix after the block ends
  (#1585, #1552).** Each route now holds its own copy of the scope it was
  drawn in; before, every route shared one scope, which was empty once
  routes were drawn. This covers `namespace`, `routes :web, "/prefix"` and
  URL-based `api_version`. `NamedRoutes.path`, `router.all_routes`,
  `redirect_to(Controller, :action)` and a controller's `route_scope`
  include the prefix, and the route audit no longer reports namespaced
  routes as `never_matches`. OpenAPI paths include the namespace prefix
  too (the prefix item of #1564). An error raised while drawing a namespace
  no longer leaves its prefix on the routes drawn after it. Contributed by
  Renich Bon Ciric (@renich).

- **Flash accessors treat String and Symbol keys the same way (#1559).**
  `flash.notice`, `flash.alert` and `flash["key"]` mark the message as read
  and return `nil` when it is unset. `keep` carries every message, or the
  one named; `now(:key, value)` compiles; a value written after the old one
  was read is carried to the next request.
  - Upgrade note: `flash.notice`, `flash.alert` and `flash[String]` return
    `String?` (they returned `String` and raised `KeyError` when unset).
    Code such as `flash.notice.upcase` handles `nil` first. ECR output such
    as `<%= flash.notice %>` is unaffected.
  - `merge!` without a block returns the flash store, not the underlying
    Hash.

- **Every `api_version` answers on a path that ends in a response extension
  (#1557).** Header and media-type versions drawn on a path such as
  `/export.json` are tried in drawn order, and the route audit no longer
  reports the later ones as `Duplicate`. A constraint that rejects a request
  is asked once.

- **Schema responses read `Accept` as `respond_with` does, and
  `context.format` always has an answer (#1560).**
  `MimeTypes.get_request_format` still goes by the first media range. It
  answers `"html"` when that is `*/*` or a type with no known extension (it
  returned `nil`), and its return type is `String`. In a schema response, a
  range with a parameter the format is not sent with counts only when no
  other range matches, and plain decimal weights are read to three places. A
  weight above 0 always accepts the type there. `respond_with` with a block
  strips all whitespace around ranges.
  - Upgrade note: code that tested `context.format` for `nil` tests for
    `"html"`. A schema response to
    `Accept: application/cbor;level=1, */*;q=0.5` is now JSON (it was CBOR).

- **`Settings#app_config=` reaches `Amber::Jobs` (#1565).** It rebuilds
  `Amber::Jobs.configuration` from the `jobs:` section it is given, and
  raises `ConfigurationError`, with nothing changed, for a section that
  cannot run. Workers already running keep the configuration they started
  with. `Settings#jobs` returns `Amber::Jobs.configuration`.
  `polling_interval_seconds` and `scheduler_interval_seconds` accept whole
  numbers, and an infinite or oversized interval raises
  `ConfigurationError`. The HTTP/2 and request slots settings in seconds
  also accept a YAML alias (`*interval`) and digit separators (`1_000.5`).
  - Upgrade note: assigning `app_config` replaces jobs settings made earlier
    in code, so call `Amber::Jobs.configure` after it. A config with no
    `jobs:` section and default `jobs` values leaves the jobs configuration
    as it is.

## Upgrading

1. In `shard.yml`, replace `amber`'s `commit:` line with
   `version: 2.0.0-beta.20`. Remove the `commit:` line: when both are
   present, Minecart uses the commit and the app stays on the old release.
2. Move `grant` (`github: crimson-knight/grant`) to
   `commit: 702e1c5b59ae18a11d4d0a853c274eab8baa758c # v0.31.1`.
3. If the app lists `mica` or `beryl` itself, set them to Amber's exact
   versions, `0.10.2` and `0.2.10`.
4. Run `minecart update amber grant`. A MySQL app first moves `mysql` too
   (see "MySQL apps" below) and runs `minecart update amber grant mysql`.
5. Check that `shard.lock` lists `amber` at `2.0.0-beta.20`.
6. Run `minecart install --frozen` from then on.

**Shard pins.** `shard.lock` records:
- `beryl` 0.2.10, `sha256-v2:f7edf663b1b7dc537e60662ff7aa039b1186d636ae974696dd90523a435b11ad`
- `mica` 0.10.2, `sha256-v2:113e9cc6ea0b29fd2ac1b394c863858b596824319ddb5016416548a1868373f9`

**MySQL apps.** crystal-mysql 0.21.0 requires Beryl 0.2.9, so a MySQL app
moves to [crystal-mysql 0.21.1](https://github.com/crimson-knight/crystal-mysql/releases/tag/v0.21.1)
in the same step as this beta. In `shard.yml`, pin `mysql`
(`github: crimson-knight/crystal-mysql`) to
`commit: a7f8bf8ca865783a8a8faa7c207ab5a13a2d09ee # v0.21.1`.

## Credit

The namespace prefix fix (#1585) was contributed by Renich Bon Ciric
(@renich).

## Checks at the tagged commit

<!-- FILL-AT-TAG: the merge commit's PR head and its GitHub Actions run, then
the output of `scripts/release_checksums.sh v2.0.0-beta.20` and the
shard.lock checksum. -->

```
Commit: FILL-AT-TAG (scripts/release_checksums.sh v2.0.0-beta.20)
Tree: FILL-AT-TAG
Tarball: amber-2.0.0-beta.20.tar.gz (git archive --format=tar.gz --prefix=amber-2.0.0-beta.20/ <commit>)
Tarball sha256: FILL-AT-TAG
shard.lock checksum (Minecart 2025.11.25.9 and newer): FILL-AT-TAG
```
