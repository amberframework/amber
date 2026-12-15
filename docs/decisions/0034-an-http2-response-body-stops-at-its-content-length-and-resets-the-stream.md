# 0034. An HTTP/2 response body stops at its committed content-length, and the stream is reset

Date: 2026-12-15. Pull request: #2033. Issues: #2003, #2004.

## What was chosen
Once an HTTP/2 response's HEADERS commit `content-length: n`, `Amber::HTTP2::StreamResponse::StreamOutput` sends at most n DATA bytes. At exactly n the stream ends with END_STREAM as before. The call that carries bytes past n (a write larger than the buffer, a flush, or the close at the end of the request) sends the bytes up to n without END_STREAM, drops the rest (buffered bytes included), resets the stream with RST_STREAM INTERNAL_ERROR, and raises `Amber::Server::ResponseLengthExceeded` with `excess` (`UInt32`) and the message "Response body passed its declared Content-Length by N byte(s); the excess was not sent and the HTTP/2 stream was reset". Every later call that carries body bytes is refused the same way. Only that stream is reset; the connection and its other streams carry on. The limit is the value committed with the HEADERS: a `content-length` changed afterward does not move it, and `StreamResponse#reset` raises `IO::Error` ("Headers already sent") once the HEADERS are sent, as HTTP/1.1's `SlotResponse#reset` does, so a reset cannot clear the limit either. A response to HEAD has no limit, since it sends no DATA at all (#2003).

## Why
RFC 9113 section 8.1.1 makes a response whose DATA does not add up to its `content-length` malformed, and a client must treat it as a stream error. Bytes past n cannot be sent. HTTP/1.1 already stops at n and raises the same error (decision 0017), so a handler gets one behavior on both protocols. HTTP/1.1 closes the connection after the n bytes because its framing ends at the connection; HTTP/2 frames each stream, so ending the one stream is enough. Ending it with RST_STREAM instead of END_STREAM tells the client the response failed: the handler meant to send more than it declared, so the n bytes are not the response it wanted, as when a handler calls `reset_stream_with_internal_error` after a failed upstream.

## Evidence
`spec/amber/http2/response_body_limits_spec.cr`: on the parent commit the client receives every byte the handler wrote after `content-length: 5` (6, 70,000, 11) with END_STREAM and the handler sees no error; on this change it receives exactly 5 (or 0, or 10) DATA bytes followed by RST_STREAM INTERNAL_ERROR, and the handler's rescue gets the error with its exact message and `excess` (pull request Testing section).

## Rejected
- Ending the stream with END_STREAM after n bytes: the client would take a response the handler did not finish as complete.
- Resetting before sending any of the crossing write: the client would get fewer bytes than the head promised even where they were available, and HTTP/1.1 sends them.
- Closing the connection (GOAWAY): every other stream on it would fail for one handler's mistake.

## What would change it
An RFC 9113 successor that defines server behavior for content beyond the declared length, or a report of a client that cannot handle RST_STREAM after a partial body where END_STREAM would serve it.
