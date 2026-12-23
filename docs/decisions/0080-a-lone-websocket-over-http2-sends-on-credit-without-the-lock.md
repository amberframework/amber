# 0080. A lone WebSocket over HTTP/2 sends on up to 16,384 bytes of credit, without the connection's lock

Date: 2026-12-23. Pull request: #1616. Issue: None.

## What was chosen

- A direct send on a connection whose only stream is a WebSocket reserves up to 16,384 bytes of send window
  for that WebSocket. Its next messages spend that credit and take the right to write in one atomic step, with
  no lock (`SocketWriteRight`).
- The connection takes the unused credit back, under its lock, before anything else that depends on the
  windows, on the stream being alone or open, or on who writes: any client frame other than one plain DATA
  frame for the WebSocket, any send through the core, a stream's end, a drain, a close, a failed write.
- A message being sent at that moment goes out whole, ahead of what is queued next.

## Why

With many connections open, a small message costs mostly cache misses, one for each object it touches. The
credit lets a message touch the tunnel, one 32-byte object and the socket.

16,384 bytes is the smallest SETTINGS_MAX_FRAME_SIZE a client may set (RFC 9113 section 6.5.2), so a message
that fits the credit always fits one DATA frame, and a frame size change needs no second check. It fits a
`UInt16`, so no credit can reach the bits of the word that hold the stream's id.

## Evidence

Measured on 2026-12-23 with `benchmarks/compare_http2_websocket_user_time.rb` at commits de15a8f08 (before) and
0733c231a (after): Apple M2 Ultra, crystal-alpha 1.22.3, `--release`, 800 connections, 36-byte messages unless
named, 10 pairs of alternating runs, other work on the machine (load 20 to 35). User time of the server process
per message, in microseconds, with the 95% confidence interval of the difference:

| Setting | Before | After | Difference |
|---|---|---|---|
| h2c, echo | 1.114 | 0.964 | -0.150 ± 0.038 (-13.4%) |
| h2c, rooms of 4 | 0.812 | 0.713 | -0.100 ± 0.036 (-12.3%) |
| TLS, rooms of 4 | 1.391 | 1.273 | -0.118 ± 0.084 (-8.5%) |
| TLS, echo, 30 pairs | 1.577 | 1.543 | -0.034 ± 0.053 (-2.1%): not measurable |
| TLS, echo, 2,508 bytes | 4.264 | 4.396 | +0.132 ± 0.210 (+3.1%): not measurable |

The same build against itself (TLS echo, 30 pairs) differs by +0.012 ± 0.050 (+0.7%). The kernel's time, 4 to 9
microseconds per message, is several times the user time and shows no clear change, so the whole cost of a
message falls by much less than the user time does.

Removing any one of the six take-backs, or the rule that a draining connection lends nothing, fails at least
one example of `spec/amber/http2/tunnel_send_credit_spec.cr` (checked 2026-12-23, one run each).

## Rejected

- Two atomics, one for the right to write and one for the credit: a frame could be sent on credit between the
  two steps of taking it back.
- Credit for several WebSockets on one connection: the direct send is kept to a lone stream so that a sender
  serving many connections (a broadcast) never waits on a socket other streams share. Credit keeps that rule.
- A larger credit: it would need a check against the client's frame size at each message, and one take of the
  lock for every 16,384 bytes is already rare for small messages.

## What would change it

- `benchmarks/compare_http2_websocket_user_time.rb` shows no difference on a production Linux server, whose
  kernel and cache sizes differ from the Mac these figures come from.
- Clients that send a WINDOW_UPDATE after every message become common: each one takes the credit back.
