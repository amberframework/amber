# 0005. An HTTP/1.1 body whose read raised stays failed, and its connection closes

Date: 2026-12-10. Pull request: #1635. Issue: None (stability work on the HTTP/1.1 body readers).

## What was chosen
Once a read of an HTTP/1.1 request body or client response body raises, every later read, peek or skip of that body raises the same error object again, and the connection closes after the response instead of serving another request or an upgrade. The server keeps the error in `Amber::Server::RetirableRequestBody` and `Amber::Server::RequestBodyWithDeadline` (both answer `#read_failed?`), and, on Crystal before 1.22 with connection deadlines off, in stdlib's `HTTP::ChunkedContent` itself (`src/amber/server/chunked_content_keeps_read_failure.cr`). The client keeps it in `Amber::HTTP2::Client::HTTP1Body`, which also closes the connection. When the app asks for an upgrade after a failed body read, the server closes the connection instead of running the upgrade handler, on every supported Crystal version and with connection deadlines on or off: `Amber::Server::RequestLoop` stops before the upgrade on Crystal 1.22 and later; `Amber::Server::RequestProcessorWithDeadlines` replaces the upgrade handler with one that closes the connection when deadlines are on; and on Crystal before 1.22 with deadlines off, where stdlib's processor runs the upgrade handler without checking the body, `Amber::Server::CloseUpgradeAfterFailedBody` wraps the app and does the same when the chunked body the server built failed to read. Crystal before 1.21.1 hands the app a decompressing reader for a `gzip` or `deflate` body, which hides whether the body under it failed, so with deadlines off on those versions an upgrade after a compressed body closes the connection too, whether or not its read failed.

## Why
A failed read can stop anywhere inside a body's framing. Raising the first error again gives the app one consistent answer for a body the reader already refused, and closing the connection after the response means the next request always starts on a clean connection.

## Evidence
- `spec/amber/server/request_body_read_failure_spec.cr` and `spec/amber/http2/client/http1_body_read_failure_spec.cr`: the 14 examples just past the boundary fail on the parent commit 9d9dc69c9 and pass on this branch (Crystal 1.22.3; unverified: ran locally until CI shows it). On the parent, the read after a failed one raised a different error ("Invalid HTTP chunked content", "Closed stream") or an equal error as a new object, and the client let an `ArgumentError` from an invalid trailer reach the caller.

## Rejected
- Closing the connection only, and letting later reads continue: the app could still read bytes after the failure as body.
- Raising a new generic error on later reads: the app loses the reason the body was refused; raising the first error keeps it.
- Patching `HTTP::ChunkedContent` on every Crystal version: on 1.22 and later Amber always hands the app a `RetirableRequestBody`, so the stdlib patch is limited to the versions where the app can read the unwrapped body.

## What would change it
A stdlib `HTTP::ChunkedContent` that keeps its own failure on every supported Crystal version; the patch file is then removed.
