# 0025. Route comparisons keep reserved escapes distinct

Date: 2026-12-13. Issue: #1862.

Numbered 0015 until it was renumbered for #2020, since other records shared that number. Its old file name was `0015-route-escape-comparison.md`.

## What was chosen
Compare unreserved characters in decoded form. Keep reserved escapes and escaped percent signs encoded in captures, with uppercase hexadecimal digits. A malformed percent escape matches no route. Direct route-set lookups remove dot segments. HTTP requests still pass through the rejection rule in [decision 0012](0012-paths-with-empty-or-dot-segments-match-no-route.md).

## Why
[RFC 3986 sections 2.2 and 6.2.2](https://www.rfc-editor.org/rfc/rfc3986.html#section-6.2.2) distinguish delimiters from encoded data. Recognizing unreserved escapes before matching gives literal routes and constrained fields the same comparison rules. A percent sign must remain escaped so a second layer cannot mistake escaped text for another delimiter.

## Evidence
The route comparison examples in `spec/amber/router/engine/route_set/matching/best_match_spec.cr` exercise the reference, best and span lookups. The outer router examples in `spec/amber/router/empty_path_segments_spec.cr` exercise the HTTP guard separately.

## Rejected
- Decoding all escapes after matching loses the distinction between an encoded separator and a literal delimiter.
- Resolving dots before the HTTP guard would change which action receives a request rejected under decision 0012.

## What would change it
A routing API that separately preserves the original wire spelling and decoded data would permit another representation.
