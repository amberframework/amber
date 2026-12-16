# 0068. A connection still choosing its protocol is registered until it is handed off, and the listener's close ends it

Date: 2026-12-16. Pull request: #2245 (plaintext), and the TLS pull request that closes #1942. Issue: #1942 (split from #1883, which carried this as decision 0017 and took it out before merging).

## What was chosen
`Amber::HTTP2::DualProtocolServer` keeps a `PendingProtocolReads` registry. `#detect_protocol` registers the transport before the first protocol read (the HTTP/1 peek or the HTTP/2 preface) and releases it when that read returns or raises. `#close` stops admission, takes the registered transports under the registry's lock, and closes each one outside the lock (the TCP socket beneath TLS, through `Amber::Server::TCPSocketUnder`). A read that returns, even with buffered bytes, after `close` won the race is refused with `IO::Error` `HTTP protocol selection has stopped`; so is a detection started after `close`, before it reads a byte. A connection handed to the HTTP/1 processor or to a live HTTP/2 connection has left the registry and drains as before.

## Why
Between accept and the first protocol decision no request processor owns the socket. `#close` stops the deadline reaper, so a client that connects and sends nothing, or sends only `P` of the HTTP/2 preface, kept its fiber and its connection slot after shutdown, with deadlines on or off. Registering before the read makes that interval visible to `close` even when the server has no deadlines and no connection limit.

One lock decides who owns the transport: when the read returns first, detection hands it on; when `close` takes it first, the read's result is refused, as an interrupted socket read would be, and the listener's usual cleanup runs. A connection that is still choosing has no response to finish, so closing its transport loses nothing; one already handed to HTTP/1 can finish its handler.

## Evidence
`spec/amber/http2/protocol_shutdown_spec.cr` drives the public server over loopback with zero bytes and with `P`, deadlines on and off: before this change the slot stayed taken after `close`; a request whose handler already ran finishes with 200 beside a waiting client. `spec/amber/http2/pending_protocol_reads_spec.cr` checks the registry's count at 0, during the second preface read and after `close`, the refusal before reading after `close`, a buffered result refused across `close`, and two waits released with no limit and no reaper. Unverified on Linux until CI runs it.

Over TLS, `spec/amber/http2/tls_protocol_shutdown_spec.cr` runs `spec/fixtures/http2/tls_protocol_shutdown_app.cr` on Amber's TLS 1.3 listener: a client that sent no ClientHello (the first read waits inside the handshake), and one that finished the handshake choosing `http/1.1` or `h2` but sent nothing, are each released by `close`, deadlines on and off; the slot is freed, no handler runs and no descriptor is left. In every run the client that sent no ClientHello read end of stream and the clients that finished the handshake read a connection reset; the spec counts either as the server closing, as `spec/support/server_closed_transport.cr` does for plaintext. A GET already handed to HTTP/1.1 finishes with 200.

Bounded memory: 90 servers are closed in turn, each with a silent `h2` client. After the first 10, descriptors do not grow (counted from `/dev/fd`, leaving out the one the listing itself opens; 22 runs on crystal-alpha and Crystal 1.22.1 found no growth) and the live heap (heap size less free bytes after a full collection) grows by at most 1,422,336 bytes. That ceiling is the highest of 30 readings, plus 40 percent, rounded up to a KiB: 376,832 to 1,015,808 bytes on crystal-alpha 1.22.3-incremental-9 (m4-mini-01, m4-mini-02) and Crystal 1.22.1 (Mac Studio). Over 20 closes the readings were 270,336 to 909,312 bytes, so the growth comes from the collector, not from each close.

## Rejected
- Relying on a deadline to end the wait: `close` stops the reaper, and an application may turn the deadlines off.
- Keeping the transport registered after the handoff: `close` could then cut a response or an HTTP/2 drain in the middle.
- Closing transports while holding the registry's lock: the reads that must release their entries would block on it.

## What would change it
A common listener lifecycle in the standard library that proves the same transitions (accept concurrent with close, EOF during detection, handoff to either protocol), or the TLS handshake moving out of the connection's first read. A repeated-close reading above the ceiling on CI would mean a close that keeps memory, to be found before the ceiling is raised.
