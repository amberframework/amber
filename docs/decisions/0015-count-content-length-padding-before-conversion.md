# 0015. Count Content-Length padding on the wire and exclude it from the decimal value

Date: 2026-12-13. Pull request: #1883. Issues: #1696 and #1887.

Extended by [0039](0039-normalize-field-values-before-evaluation.md): since #1904, `RequestHeadIO#normalized_line` moves the trailing padding of every field line, not only `Content-Length`, so a padded Host also reaches the parser without its trailing padding. The paragraphs below describe the choice as #1883 made it.

## What was chosen
Accept outer spaces and horizontal tabs on a decimal `Content-Length`. Keep their original byte count for the header limit. Before Crystal converts the length, `RequestHeadIO` moves any trailing padding to the front of the value in a private copy of that field line. Crystal then discards the leading optional whitespace normally.

The parser leaves a Host field as a string. Amber can wait until it has checked the field count and authority to replace a padded value. The exact host route, `HTTP::Request#hostname` and `HTTP::Request#port` then see the same authority. An unpadded field needs no replacement.

## Why
The historical [#1643 table](https://github.com/amberframework/amber/issues/1643) groups a trailing space with invalid decimal syntax. [RFC 9112 §5.1](https://www.rfc-editor.org/rfc/rfc9112.html#section-5.1) and [RFC 9110 §5.5](https://www.rfc-editor.org/rfc/rfc9110.html#section-5.5) exclude that space before interpreting the field value. The RFC governs this case. A sign, a space inside the number, an empty value, a conflicting length or an out-of-range number still fails. The separate [#1731](https://github.com/amberframework/amber/issues/1731) covers normalization of other fields.

## Evidence
The examples in `spec/amber/server/rfc_9112_spec.cr` exercise complete and split lines, a transport without peek, mixed-case names, repeated lengths with different padding, the following body and the next request. A zero length with enough padding to reach 16,384 field bytes passes. An extra tab yields 431. The malformed cases check 400 and closure. The two supported Crystal 1.22 parser families run in the [CI matrix](../../.github/workflows/ci.yml).

Host examples cover the exact route on HTTP/1.0, a following IPv6 address with port 65535 on HTTP/1.1, port zero across a split read, unchanged body bytes and the 16,384-byte field limit with and without one more byte.

## Rejected
Trimming after `HTTP::Request.from_io` would be too late on a parser that has already rejected the field. Shortening the line before conversion would undercount the wire bytes. Rewriting the transport buffer could change bytes observed by other readers. A copy is needed only for a padded length line.

## What would change it
Remove this adjustment once the oldest supported Crystal parser excludes trailing optional whitespace while preserving the raw field size. Retain the wire and header-limit tests.
