# 0041. An HTTP/1 response body short of its Content-Length closes the connection

Date: 2026-12-15. Pull request: #2086. Issue: #2084. The logging paragraph is revised by decision 0049.

## What was chosen
Once an HTTP/1.1 or HTTP/1.0 response commits `Content-Length: n`, a body that ends with fewer than n bytes is the last response on its connection. `Amber::Server::SlotOutput#close` sends every byte the handler wrote, marks the response to close the connection after it, and raises `Amber::Server::ResponseLengthShort`, the `IO::Error` from decision 0035, with `missing` (`UInt64`) and the message "Response body ended N byte(s) short of its declared Content-Length; the connection closes after this response". The HTTP/2 message is unchanged: `ResponseLengthShort.new` takes `resets_stream:`, as `ResponseLengthExceeded` does. At exactly n bytes the connection stays open as before. A response to HEAD, a 1xx, 204 or 304, and a chunked or close-delimited body have no length limit, so none of them is ever short.

Whether a length was committed is kept in its own `Bool`, apart from the bytes it still allows, so the largest legal length, `18446744073709551615`, is a length like any other; this is what `StreamOutput` does for HTTP/2 (#2080). The flag lives on the response (`SlotResponse#has_declared_length?`, set by `SlotOutput` through `#record_declared_length` as the headers commit, cleared by `#reset`), in padding the response already had after its other flags, so the per-request allocation stays at ten 16-byte granules: `SlotOutput` is 160 bytes and `SlotResponse` 168, as before. `spec/amber/server/response_content_length_spec.cr` pins both sizes.

When the server closes the response after the handler returns, `RequestLoop#close_output` rescues the error, logs it at debug level ("Response output did not close cleanly", with the error attached), and ends the connection: the client sees the bytes the handler wrote and then EOF. The level is the one a refused long body at the server's close already gets on HTTP/1 (decision 0017); this change does not alter it.

## Why
RFC 9112 section 6.3 item 6 makes the declared length the whole frame of the body. On a persistent connection (section 9.3) a client still waiting for the missing bytes would read the next response's head into this body, and the next response would be lost or misread. RFC 9112 section 9.6 lets the server close the connection after a response, and section 8 tells a client that sees the connection close before the declared length that the message is incomplete. Closing is the only signal HTTP/1.1 has for "this response failed" once its head is on the wire, as decision 0017 found for a body that runs long.

## Evidence
`spec/amber/server/response_content_length_spec.cr`: on the parent commit a handler that commits `Content-Length: 10` and writes 5, 9 or 0 bytes keeps the connection, the queued next request is answered on it, and `close` raises nothing; on this change the wire ends after the written bytes, only one request is dispatched, and the handler's own `close` raises `ResponseLengthShort` with its exact message and `missing` (5, 1, 10, and 18446744073709551610 for 5 bytes of the largest length). Exactly 10 of 10, 0 of 0, HEAD, 304 and chunked bodies keep the connection (pull request Testing section).

## Rejected
- Keeping the connection and only logging: the client would wait for bytes that never come, then read the next response as body.
- Padding the body to n bytes: the client would get bytes the handler never wrote.
- Raising from the last write instead of `close`: a handler may write its body in many calls, and only `close` knows the body has ended.
- Marking "no declared length" with `UInt64::MAX` in the byte count, as before: a response that declares `Content-Length: 18446744073709551615` would never be counted, so it could never be found short.
- Keeping the flag on `SlotOutput`, as `StreamOutput` does: it took `SlotOutput` from 160 to 168 bytes, an eleventh 16-byte granule on every request, where the response had free padding.
- Logging the server's own close at error level: it would differ from the long-body case on the same path; changing both is a separate decision.

## What would change it
An RFC 9112 successor that defines server behavior for content short of the declared length, or a report of a client that handles a short body on a kept connection better than a close.
