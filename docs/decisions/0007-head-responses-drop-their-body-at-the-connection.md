# 0007. A response to HEAD drops its body where it meets the connection

Date: 2026-12-10. Pull request: #1844. Issue: none.

## What was chosen
Amber's HTTP/1.1 request loop (`Amber::Server::RequestLoop`, Crystal 1.22 and later) makes the response for a HEAD request with `discards_its_body: true`. That response's output writes its body to `Amber::Server::DiscardedResponseBody`, which drops the bytes and passes a flush to the connection. The response writes its status line and headers as before, and its output still counts the body, so a HEAD response reports the same `Content-Length` (or `Transfer-Encoding: chunked`) a GET would. Controller renders now print their content for such a response, so a HEAD to an action reports the action's real `Content-Length` instead of 0. Amber's 404 page and the development exception page name a HEAD request's method as GET, so their content, and the `Content-Length` sent for it, equal GET's (RFC 9110 section 8.6).

## Why
RFC 9110 section 9.3.2: the server must not send content in a response to HEAD. Amber's error pages (`Amber::Pipe::Error`), the pipeline's 415 and refusal pages, CORS refusals, `respond_with_status` and any handler that prints without checking the method sent a body after a HEAD response. On a kept-alive connection the client reads those bytes as the start of the next response. Dropping the bytes at the one place every HTTP/1.1 response writes through covers all of these at once, including handlers written later.

## Evidence
`spec/amber/server/head_response_spec.cr`: on the parent commit the HEAD examples fail (the body follows the headers, the controller's HEAD reports `Content-Length: 0`); on this branch they pass, and the GET sent next on the same connection gets its own response.

## Rejected
- Checking for HEAD at every place that prints a body (error pipe, pipeline refusals, CORS, static files): each new handler would need the same check, and stdlib's `respond_with_status` cannot be changed that way.
- Wrapping `response.output` in a handler: `respond_with_status` and `reset` put the original output back and drop the wrapper.

## What would change it
On Crystal 1.20 and 1.21 Amber runs stdlib's own request processor, which this does not reach; there the controller still skips its body for HEAD, and error pages still send one. Dropping support for Crystal before 1.22 closes that gap; a stdlib fix for HEAD bodies would let this file go. The HTTP/2 server (`src/amber/http2/stream_response.cr`) is not reached either: a HEAD over HTTP/2 still gets DATA frames from error pages (RFC 9113 section 8.1.1), a follow-up of its own.
