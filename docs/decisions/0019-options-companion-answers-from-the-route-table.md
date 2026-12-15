# 0019. The OPTIONS route a verb line draws answers 204 with Allow from the route table and runs no action

Date: 2026-12-10. Pull request: #1852. Issue: none (found in an internal review of the router).

Numbered 0005 until it was renumbered for #2020, since other records shared that number. Its old file name was `0005-options-companion-answers-from-the-route-table.md`.

## What was chosen
The `OPTIONS` route that a `get`, `post`, `put`, `patch` or `delete` line draws beside its own (in `Amber::DSL::Router` and `Amber::DSL::SchemaRouter`) is handled by `Amber::Router::AnswerOptionsFromRoutes`: status `204 No Content`, an `Allow` header from `Amber::Router::Router#allowed_methods_at` (the methods drawn for the path whose routes would take this request, so a method drawn only in a `constraint` block that rejects the request is left out), an empty body, and no controller, filter or action. The route still sits in the table, so the request still runs the valve's pipeline (a CORS pipe adds its headers or answers a preflight). A route drawn with `options` runs its own action, as before; drawn after a verb line on the same path it stays unreachable, as `RouteAudit` already reports.

## Why
Before this change the drawn `OPTIONS` route ran the action of the line that drew it. `OPTIONS` is a safe method (RFC 9110, section 9.2.1), so the CSRF pipe passes it without a token, and an `OPTIONS` request could do the work of a `POST` or `DELETE` action. RFC 9110, section 9.3.7 describes `OPTIONS` as a request for the communication options of the target resource, which the route table holds.

## Evidence
`spec/amber/dsl/options_route_spec.cr`: on the parent commit (77288c67) five examples fail with the action list `["before_action OPTIONS", "create_account OPTIONS"]` (and the DELETE and GET equivalents) where none should run; on this branch all pass.

## Rejected
- Stop drawing the `OPTIONS` companion: an `OPTIONS` request to such a path would then get `404`, and a CORS pipe's preflight answer would depend on a route existing for the path; apps rely on the companion being found.
- List every method drawn for the path, whatever the request: it would advertise, on a public host, methods of routes held to another host, subdomain or header, which RFC 9110, section 10.2.1 counts as another target resource.
- Answer `200 OK` with an empty body: `204` says there is no content without a `Content-Length` to keep in step, and RFC 9110, section 9.3.7 allows either.
- Let an `options` route drawn after a verb line replace that line's `OPTIONS` route: it changes route precedence for every verb, which is a larger change than this fix and is already reported by `RouteAudit`.

## What would change it
An app that needs a computed `OPTIONS` answer on many paths without drawing an `options` route for each, reported on an issue; that would ask for a hook on `AnswerOptionsFromRoutes` rather than a return to running the action.
