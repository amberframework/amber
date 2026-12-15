# 0026. Normalize request fields before Crystal evaluates them

Date: 2026-12-14. Pull request: #1904. Issue: #1731.

Numbered 0015 until it was renumbered for #2020, since other records shared that number. Its old file name was `0015-normalize-field-values-before-evaluation.md`.

## What was chosen

On Crystal 1.22 and later, Amber gives the HTTP/1 parser a field line of its original size. When a value has trailing spaces or horizontal tabs, Amber places that padding before the value in a copy of the current line. Crystal skips the leading padding and counts the original bytes toward its header limit. The request line, body and other buffered requests retain their original bytes. This extends [the Content-Length padding record](0015-count-content-length-padding-before-conversion.md) from #1883 to every field line, in the same request-head reader (`src/amber/server/request_head_io.cr`).

## Why

[RFC 9110 section 5.5](https://www.rfc-editor.org/rfc/rfc9110.html#section-5.5) excludes outer whitespace before field evaluation. Crystal interprets some fields while building the request. Handling each field at that point also keeps the order of repeated fields and avoids walking the header collection afterward.

## Evidence

The [wire examples](../../spec/amber/server/head_response_spec.cr) send a one-byte body through both the buffered and line-based reads. The limit example counts nine bytes for Host and twenty for the padded Content-Length, including line endings. It accepts the resulting 29 bytes and rejects the next space with HTTP 431. A second request follows a body containing field-like text on the same connection.

The [allocation examples](../../spec/amber/server/request_slot_leak_fuzz_spec.cr) compare Amber with Crystal's processor over 2,000 completed requests per trial. They apply the existing 512-byte overhead budget to a padded field and to sixteen additional ordinary fields.

## Rejected

- Trimming returned headers lets Crystal convert a padded decimal length first. The wire example on the prior code raised an argument error before dispatch.
- Shortening a field line changes how many bytes the parser charges against the header limit.

## What would change it

Use the standard parser directly when all supported versions pass the buffered, line-based, byte-limit and connection-reuse examples with the adapter removed.
