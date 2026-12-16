# 0045. A response body of exactly the buffer's size gets Content-Length, however it is written

Date: 2026-12-15. Pull request: #2099. Issue: #1978.

## What was chosen
An HTTP/1 response body that fits the response buffer (`buffer_bytesize` bytes or fewer, still buffered at close) gets `Content-Length`; one byte more gets `Transfer-Encoding: chunked` on HTTP/1.1, or no length and `Connection: close` on HTTP/1.0. The edge is `buffer_bytesize` whether the handler writes the body in one call or several. `Amber::Server::SlotOutput#write` buffers a write exactly as large as the buffer when the buffer is empty and the headers are not committed, instead of passing it straight through. This holds on Crystal 1.22 and later, where Amber's request loop writes through `SlotOutput`; on Crystal 1.20 and 1.21 the server uses stdlib's `HTTP::Server::Response::Output`, and a single write of exactly the buffer's size still gets chunks there. `buffer_bytesize` is the size the loop really buffers: with request slots on, the pool rounds `server.request_slots.buffer_bytesize` up to whole memory pages (`RequestSlotPool.round_to_pages`).

## Why
`IO::Buffered#write` hands any write of at least the buffer's size straight to `unbuffered_write`, which commits the headers with chunked framing (or a close-delimited body on HTTP/1.0). A body of exactly `buffer_bytesize` bytes therefore got chunks when printed in one call and `Content-Length` when printed in two, so the switch documented in `docs/rfc-map.md` ("Content-Length when the body fit in the buffer") sat one byte early for a single write. On HTTP/1.0 the early switch also closed a keep-alive connection that a fitting body would have kept (RFC 9112 §9.3). Both framings are valid HTTP; the defect is the edge depending on how the handler split its writes.

## Evidence
`spec/amber/server/slot_response_spec.cr` "body framing at the response buffer size (#1978)": on the parent commit the one-write examples at exactly `buffer_bytesize` fail on HTTP/1.1 (chunked instead of `Content-Length`) and on HTTP/1.0 (no length and `Connection: close` instead of `Content-Length` and keep-alive), with request slots on and off; the split writes pass on both. On this change every example passes. Results are in the pull request's Testing section (cluster runs on crystal-alpha and Crystal 1.22.1).

A side effect, consistent with smaller writes: a handler that declares a `Content-Length` shorter than one write of exactly the buffer's size no longer gets `ResponseLengthExceeded` from that write. The write is held like any smaller one, and the excess is refused when the server commits the response at close: the wire still carries only the declared bytes and the connection closes (`spec/amber/server/response_content_length_spec.cr`, "holds one write of exactly the buffer's size like a smaller write").

## Rejected
- Leaving the stdlib behavior and documenting a one-byte-early switch for single writes: the edge would still depend on the handler's write pattern.
- Making Crystal 1.20 and 1.21 match: those versions do not use Amber's response output at all; matching them would mean a second output class for compilers Amber V2 supports only for compatibility.
- Buffering every write up to the buffer's free space after the headers commit: chunk sizes after the commit do not change the framing, so the change would only move chunk boundaries.

## What would change it
A Crystal release whose `IO::Buffered#write` buffers a write equal to the free buffer space (then this override can go), or a buffer design in which the response buffer is not the framing edge.
