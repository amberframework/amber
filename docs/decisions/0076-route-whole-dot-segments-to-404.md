# 0076. Return 404 for a whole dot segment

Date: 2026-12-19. Pull request: #2318. Issue: #2284.

## What was chosen
Amber's request router answers 404 for a segment made of one or two dots, including percent-encoded dots in either case and mixed forms. A dot inside a longer segment remains data. The static pipe independently confines file reads to its public directory.

## Why
[RFC 3986 §6.2.2.3](https://www.rfc-editor.org/rfc/rfc3986.html#section-6.2.2.3) recommends removing dot segments for comparison. Resolving them during dispatch would let several paths reach one protected route. A proxy, a route constraint and a file server could then disagree about which resource the request names. A 404 keeps the route and its filters tied to one spelling and avoids traversal aliases.

## Evidence
The pipeline example in `spec/amber/router/router_spec.cr` serves `/admin` before and after seven refusals, then checks embedded dots in `/v1.2/notes` and `/..notes`. The static example in `spec/amber/pipes/static_spec.cr` puts distinguishable files on both sides of the public directory.

## Rejected
Normalizing on dispatch would give `/a/../admin` a second route to the action. Refusing every dot would also discard ordinary filenames and version numbers.

## What would change it
Revisit if one canonical path can be guaranteed across every upstream filter, route constraint and file lookup.
