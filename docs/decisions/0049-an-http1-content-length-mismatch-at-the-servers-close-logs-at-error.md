# 0049. An HTTP/1 Content-Length mismatch at the server's close logs at error

Date: 2026-12-15. Issues: #2092, #2093. Revises the logging paragraph of decision 0041.

## What was chosen
When `RequestLoop#close_output`, the server's own close of an HTTP/1.1 or HTTP/1.0 response after its handler returns, raises `Amber::Server::ResponseLengthExceeded` (a body past its committed `Content-Length`, decision 0017) or `Amber::Server::ResponseLengthShort` (a body short of it, decision 0041), the loop logs one entry at error level on the `http.server` source: "Response output did not close cleanly: " followed by the error's message, which names the byte count, with the error attached. Every other `IO::Error` and `HTTP::Server::ClientError` from that close, such as a client that disconnected mid-response, still logs "Response output did not close cleanly" at debug level. What goes on the wire is unchanged by the level.

## Why
A body that does not match the length its handler declared is a bug in the application, and HTTP/2 already logs the same bug at error level (`Amber::HTTP2::Stream#finish_response`). At debug level it is invisible in a production log at the default info level, so the application author never learns that clients are receiving truncated or cut-off responses. A client that disconnects is routine traffic and stays at debug, so the error level is kept for faults the application can fix.

## Evidence
`spec/amber/server/response_content_length_spec.cr`, "the server's own close of a body that misses its Content-Length", with request slots on and off: one entry at error with the exact message for 9, 5, 11 and 15 buffered bytes of 10 and for a flushed head followed by 5 or 11 bytes of 10; no entry for exactly 10 of 10; one entry at debug, and none at error, for a client that leaves after the head and 5 bytes. On the parent commit the length cases log at debug, so those examples fail (pull request Testing section).

## Rejected
- Warn level: the issue allowed warn or error; error matches HTTP/2, so one application bug has one level on both protocols.
- Raising the level of every `IO::Error` at this close: client disconnects would fill production logs with entries nobody can act on.
- Logging only the error's message without the exception attached: the attached error keeps its class and `missing` or `excess` for structured log backends.

## What would change it
Reports that these entries are noise in production (for example, a common middleware that sets `Content-Length` before compressing a body), which would argue for warn, or a log-level policy for the server that covers both protocols.
