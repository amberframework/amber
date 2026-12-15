# 0019. Read a response's Transfer-Encoding as an RFC 9110 list and refuse an element that is not a transfer coding

Date: 2026-12-15. Issues: #1992, #1993.

## What was chosen

Amber reads a handler's `Transfer-Encoding` through `Amber::Support::FieldList`, one parser for RFC 9110 §5.6 lists: a comma inside a quoted string (with its quoted pairs) does not end an element, empty elements and the SP and HTAB around elements are skipped. Each element must be a transfer coding as RFC 9112 §7 writes it: a token name, then parameters of the form `name BWS "=" BWS ( token / quoted-string )`. An element that is not one (`gzip chunked`, a non-token byte, an empty or malformed parameter, a quoted string that never closes) refuses the response the way decision 0018 refuses `chunked` before another coding: `500 Internal Server Error`, `Connection: close`, `Content-Length: 0`, before any handler byte.

## Why

[RFC 9110 §5.6.1](https://www.rfc-editor.org/rfc/rfc9110.html#section-5.6.1) splits a list only on commas outside quoted strings, so `chunked;x="a,b"` names one coding and must be chunked (#1992). A coding name is a token ([RFC 9110 §5.6.2](https://www.rfc-editor.org/rfc/rfc9110.html#section-5.6.2)), so `gzip chunked` names no coding Amber or the client can identify (#1993). Sending such a field puts a message on the wire whose framing a client cannot determine, which is the same harm 0018 refuses for `chunked, gzip`; one rule for every malformed field keeps the behavior predictable.

The parser yields views into the field value and allocates nothing, so it can run on every response that sets the field. The stricter RFC 9112 §7 parameter grammar (no empty parameter, whitespace allowed around `=`) is a named option of the parser, beside the shared RFC 9110 §5.6.6 grammar, so other fields read their parameters by their own rule.

## Evidence

`spec/amber/support/field_list_spec.cr` covers the parser's edges: quoted commas, escaped quotes, unterminated quotes, empty elements, OWS, every byte from 0x00 to 0xFF against the token set, case-insensitive names, each parameter grammar, and an allocation check. `spec/amber/server/response_transfer_coding_spec.cr` asserts the wire bytes for each new accepted and refused value through both request processors, with request slots and deadlines on and off.

## Rejected

- Sending an invalid element close-delimited, as the parent did for `gzip chunked`: the client cannot know the codings applied, and the field is not valid HTTP.
- Treating `chunked;` (an empty parameter) as valid because RFC 9110 §5.6.6 allows empty parameters: `Transfer-Encoding` uses RFC 9112 §7's `transfer-parameter`, which has none, and Amber is the sender.
- A parser private to `SlotResponse`: the inventory of list-valued fields (#1992 follow-ups) needs the same reader in other places.

## What would change it

An RFC update to the transfer-coding grammar, or Amber applying transfer codings itself (see decision 0018).
