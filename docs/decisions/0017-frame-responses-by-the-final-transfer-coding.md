# 0017. Frame an HTTP/1.1 response by the final coding of its Transfer-Encoding list

Date: 2026-12-15. Pull request: #1974. Issue: #1963.

## What was chosen

When a handler sets `Transfer-Encoding` on an HTTP/1.1 response, Amber reads the field as a list and frames the body by its final coding. Codings are compared by name, before any `;` parameter, in any letter case, with SP and HTAB around elements ignored and empty elements skipped. A final `chunked` gets chunk framing and one last chunk, and the field is sent as written. Any other final coding is close-delimited: `Connection: close`, no `Content-Length`, the raw bytes, then the connection ends. `chunked` followed by another coding (which includes `chunked` twice), an empty coding name or a list with no coding is refused: the response is replaced, before any byte is sent, by `500 Internal Server Error` with `Connection: close` and `Content-Length: 0`.

## Why

[RFC 9112 §6.1](https://www.rfc-editor.org/rfc/rfc9112.html#section-6.1) requires a response whose content has a coding other than chunked to either apply chunked last or end by closing the connection, and §6.3 item 7 makes a close the only length a recipient can use otherwise. [RFC 9112 §7](https://www.rfc-editor.org/rfc/rfc9112.html#section-7) forbids applying chunked more than once, and a coding applied on top of chunked leaves no chunk framing the recipient can read, so such a field has no valid wire form. Crystal's output chunks only an exact `chunked` value and overwrites any other value with `chunked` when no length is set, which dropped the handler's codings from the field, and left the body unframed when a length was also set.

Amber does not apply or strip the handler's codings: the handler wrote the coded bytes, so Amber only frames them. The refusal reuses the 500 Amber already sends when a handler's final status is a 1xx.

## Evidence

`spec/amber/server/response_transfer_coding_spec.cr` drives the request loop with request slots on and off and connection deadlines on and off, with an empty, buffered and flushed body, and asserts the exact wire bytes and whether the next request on the connection is answered. On the parent commit the `gzip, chunked` cases lose the last chunk or the field value, the `gzip` cases keep the connection open, and the refused lists send the handler's bytes.

## Rejected

- Refusing every coding Amber did not apply: a handler that compresses its own body and sets `gzip, chunked` is valid HTTP, and the fix is to frame it.
- Refusing a non-chunked final coding: RFC 9112 §6.1 allows a close-delimited response, so a refusal would reject a valid response.
- Close-delimiting `chunked, gzip`: RFC 9112 §7 forbids the field itself, so sending it would put an invalid message on the wire.
- Rewriting the field to plain `chunked` (Crystal's behavior): it drops the codings the handler applied, so the client would not decode the body.

## What would change it

Amber applying transfer codings itself (for example a gzip transfer coding pipe), which would need it to build the list instead of reading a handler's.
