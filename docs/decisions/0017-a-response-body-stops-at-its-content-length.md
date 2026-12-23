# 0017. A response body stops at its committed Content-Length and the excess is refused with a named error

Date: 2026-12-15. Pull request: #1973. Issue: #1962.

## What was chosen
Once an HTTP/1.1 response commits with `Content-Length: n`, `Amber::Server::SlotOutput` sends at most n body bytes. The call that carries bytes past n (a write larger than the buffer, a flush, or the close at the end of the request) sends and flushes the bytes up to n, drops the rest, marks the response as the last on the connection, and raises `Amber::Server::ResponseLengthExceeded`, an `IO::Error` whose `excess` (`UInt32`) counts the bytes past n that call was carrying to the connection (a write that only flushes an overfull buffer counts the buffered excess). Every later call that carries body bytes is refused the same way.

## Why
RFC 9112 §6.3 item 6 makes the declared length the whole frame of the body, and on a persistent connection (§9.3) the next octet is read as the start of the next response, so byte n + 1 can never be sent. RFC 9110 §8.6 forbids a `Content-Length` that differs from the content; once the head is on the wire Amber cannot correct it, so the response has failed, and RFC 9112 §9.6 lets the server close the connection after it. Sending the first n bytes completes the message the head announced, and closing keeps the client from waiting on a connection whose response no longer matches what the handler meant to send.

## Evidence
`spec/amber/server/response_content_length_spec.cr`: on the parent commit the excess byte is on the wire and the queued next request is answered on the same connection; on this change the wire ends at byte n and only one request is dispatched (pull request #1973, Testing section).

## Rejected
- Silent truncation with a close: the handler would believe content was delivered that was not, and a streaming handler would keep producing bytes nobody receives.
- Refusing the whole crossing write (sending none of its bytes before n): the client would get an incomplete message although the bytes it was promised were available.
- Checking each handler write against the length before the headers commit: until commit a handler may still change `Content-Length`, so only the committed value can bound the body.

## What would change it
An RFC erratum or a successor to RFC 9112 that defines server behavior for content beyond the declared length, or a report of an application that relies on writing past its declared length on a connection that closes anyway.
