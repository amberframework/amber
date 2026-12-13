# 0017. Track accepted connections until the server selects a protocol

Date: 2026-12-13. Pull request: #1883. Issue: #1696.

## What was chosen

The dual-protocol listener uses `PendingProtocolReads` to register a transport before the first protocol read and release it on completion or error. Closing the server snapshots unresolved transports under the connection lock, then closes them outside the lock. A selected HTTP/1 connection follows [0014](0014-http1-final-response-framing.md) and an HTTP/2 connection keeps its existing drain procedure.

## Why

The first plaintext peek, a partial HTTP/2 preface and the TLS handshake can all wait before a request processor owns the socket. The server stops its deadline reaper on close. An unresolved connection can then keep its fiber and a connection slot indefinitely. Registration before the read makes this interval visible to shutdown even when the server has neither deadlines nor a connection limit.

The read and shutdown paths use the same lock to decide which owns the transport. If shutdown wins, a buffered return is refused with `IO::Error` just like an interrupted socket read. The existing listener cleanup handles either result.

An unresolved connection has no application response to finish. The server closes the underlying transport, including the TCP socket beneath Beryl. After HTTP/1 takes over, an active handler can finish and a waiting request reader needs only its input interrupted.

## Evidence

`spec/amber/http2/protocol_shutdown_spec.cr` exercises the default listener with zero bytes, the first preface byte and a waiting peer beside an active request. Before the change the idle slot remained occupied in each case, with deadlines on and off. `spec/amber/server/http1_shutdown_spec.cr` checks EOF, transfer between registries, both outstanding reads and cleanup. `spec/amber/http2/tls_http2_spec.cr` completes TLS negotiation, sends no HTTP data and keeps the client open while the listener closes. The two-second waits bound these tests and leave the production timeout settings unchanged.

## Rejected

- Relying on a later deadline would leave shutdown dependent on a stopped reaper or on a timeout the application disabled.
- Keeping the transport in the detection set after selection could close it in the middle of a response or an HTTP/2 drain.
- Closing sockets while holding the connection lock could block the fibers that must unregister.

## What would change it

Use a common listener lifecycle if it can prove the same ownership transitions, including acceptance concurrent with shutdown, EOF during detection and a successful handoff to either protocol.
