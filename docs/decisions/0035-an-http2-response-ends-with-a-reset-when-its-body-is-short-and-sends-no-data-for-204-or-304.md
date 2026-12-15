# 0035. An HTTP/2 response ends with a reset when its body is short, and sends no DATA for a 204 or 304

Date: 2026-12-15. Pull request: #2080. Issues: #2036, #2037.

## What was chosen
Once an HTTP/2 response's HEADERS commit `content-length: n`, a body that ends with fewer than n DATA bytes gets no END_STREAM. `Amber::HTTP2::StreamResponse::StreamOutput#close` sends every byte the handler wrote (the closing write carries no END_STREAM when bytes are still owed; with no body at all the HEADERS go alone), resets the stream with RST_STREAM INTERNAL_ERROR, and raises `Amber::Server::ResponseLengthShort`, an `IO::Error` with `missing` (`UInt64`) and the message "Response body ended N byte(s) short of its declared Content-Length; the HTTP/2 stream was reset". When the server closes the response after the handler returns, the error is logged at error level, as a refused long body is (decision 0034). At exactly n bytes the stream ends with END_STREAM as before. Only that stream is reset; the connection and its other streams carry on. The largest legal length, `18446744073709551615`, is a length like any other: whether a length was committed is kept apart from the bytes it still allows. When the stream was already reset (the handler called `StreamResponse#reset_stream_with_internal_error`), `close` raises nothing for the bytes still owed: the client already learned the response failed.

A response with status 204 or 304 sends no DATA, whatever the handler writes: its body is dropped after the HEADERS are staged, the way a response to HEAD is (#2003), and the HEADERS leave with END_STREAM. A 204 carries no `content-length`: a field the handler set is removed when the HEADERS are staged, as HTTP/1.1's `SlotResponse#remove_prohibited_framing` does. That removal comes before decision 0036's 1*DIGIT check, which then reads only the fields that will be sent, so a 204 whose handler set an invalid `content-length` is sent without it, as on HTTP/1.1, where `SlotResponse#prepare_connection_header` removes the field before `#write_headers` checks it. A 304 keeps its `content-length`. A 204, a 304 and a response to HEAD have no length limit, so none of them is ever short. One private check, `StreamOutput#drops_its_body?`, decides the drop for HEAD, 204 and 304.

## Why
RFC 9113 section 8.1.1 makes a response whose DATA does not add up to its `content-length` malformed. Ending a short body with END_STREAM hands the client a response it must treat as a stream error, or, for a lenient client, a truncated body it takes as complete. A reset says plainly that the response failed, as decision 0034 does for a body that runs long. HTTP/1.1's short body is out of this decision; it is checked separately and filed as its own issue. RFC 9110 sections 15.3.5 and 15.4.5 say a 204 and a 304 end after their header section; section 8.6 forbids `content-length` on a 204 and lets a 304 carry the length the full response would have. HTTP/1.1 in Amber already drops these bodies (`SlotResponse#commits_only_headers?`), so a handler gets one behavior on both protocols.

## Evidence
`spec/amber/http2/response_body_limits_spec.cr`: on the parent commit a handler that commits `content-length: 10` and writes 5, 9 or 0 bytes gets END_STREAM and no error, and a 204 or 304 that prints `x` sends a DATA frame; on this change the client receives exactly the written bytes followed by RST_STREAM INTERNAL_ERROR, the handler's own `close` raises `ResponseLengthShort` with its exact message and `missing` (5, 1, 10), and the 204 and 304 responses end with one HEADERS frame carrying END_STREAM and no DATA (pull request Testing section).

## Rejected
- Ending a short body with END_STREAM and only logging: the client would take a body the handler did not finish as complete.
- Padding the body to n bytes: the client would get bytes the handler never wrote.
- Raising from the last write instead of `close`: a handler may write its body in many calls, and only `close` knows the body has ended.
- Sending a 204 or 304 body and leaving the client to discard it: the DATA would make the response malformed (RFC 9113 section 8.1.1).
- Removing a 304's `content-length`: RFC 9110 section 8.6 lets it carry the length of the representation the 304 stands for.

## What would change it
An RFC 9113 successor that defines server behavior for content short of the declared length, or a report of a client that handles a short body ended with END_STREAM better than a reset.
