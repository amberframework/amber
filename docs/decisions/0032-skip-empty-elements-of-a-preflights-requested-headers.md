# 0032. Skip empty elements of a preflight's Access-Control-Request-Headers

Date: 2026-12-15. Issue: #1997.

## What was chosen

`Amber::Pipe::CORS::Preflight.valid_headers?` reads `Access-Control-Request-Headers` through `Amber::Support::FieldList`. Empty list elements and the SP and HTAB around each name are skipped; every remaining element must be a token (a field name) on the pipe's allowlist, compared in any letter case. A field that is present but names no header (empty, or only commas and whitespace) is refused, as before.

## Why

The Fetch standard defines the field as `1#field-name`, and [RFC 9110 §5.6.1](https://www.rfc-editor.org/rfc/rfc9110.html#section-5.6.1) requires a recipient of a `#` list to accept and ignore empty elements. The pipe refused `Content-Type,,` although every name in it was allowed. Skipping an empty element lets nothing more through: each named header is still checked against the allowlist, so the refusal of unlisted headers (the point of the Fetch protocol rules added in 5096730b) is unchanged. Requiring a token also refuses elements such as `X Token` or `"Accept"` that no browser sends, even if an allowlist entry were spelled that way.

## Evidence

`spec/amber/pipes/cors_fetch_protocol_spec.cr` "at the boundary: empty list elements beside allowed names" and "just past the boundary: a list that names no header, or an element that is not a field name"; 7 of the file's 57 examples fail against the parent's `cors.cr`.

## Rejected

- Keeping the refusal of any empty element: it refuses valid lists, against RFC 9110 §5.6.1, and protects nothing, since every name is still checked.
- Accepting a field of only empty elements: `1#` needs at least one name, and a browser that has no header to ask about leaves the field out.

## What would change it

A Fetch revision that defines the field without the RFC 9110 list rule.
