# 0076. Return 404 for a whole dot segment

Date: 2026-12-19. Pull request: #2318. Issue: #2284.

## What was chosen
Amber's request router answers 404 for a segment made of one or two dots, including percent-encoded dots in either case and mixed forms. A dot inside a longer segment remains data. Static file lookup follows a separate path.

## Why
[RFC 3986 §6.2.2.3](https://www.rfc-editor.org/rfc/rfc3986.html#section-6.2.2.3) recommends removing dot segments for comparison. Resolving them during dispatch would let several paths reach one protected route. A proxy, a route constraint and a file server could then disagree about which resource the request names. A 404 keeps the route and its filters tied to one spelling and avoids traversal aliases.

## Evidence
The pipeline example in `spec/amber/router/router_spec.cr` serves `/admin`, checks seven refusals and two embedded forms (`/v1.2/notes` and `/..notes`), then serves `/admin` again. The static example in `spec/amber/pipes/static_spec.cr` puts distinguishable files on both sides of the public directory. Both controls serve the inside file. None of the ten test responses contains the outside marker.

## Rejected
Normalizing on dispatch would give `/a/../admin` a second route to the action. Refusing every dot would also discard ordinary filenames and version numbers.

## What would change it
Revisit if one canonical path can be guaranteed across every upstream filter, route constraint and file lookup.
