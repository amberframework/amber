# 0080. A lone WebSocket over HTTP/2 sends on up to 16,384 bytes of credit, without the connection's lock

Date: 2026-12-24. Pull request: #1616. Issue: None.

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

Server user time per message in microseconds, v2-dev (de15a8f08) against this change (`src/` as in 5ea8f87c,
but for comments in the first series), with `benchmarks/compare_http2_websocket_user_time.rb` on 2026-12-23
and 2026-12-24. Unverified: ran locally, on an Apple M2 Ultra with crystal-alpha 1.22.3, `--release`, and
other work on the machine (load 6 to 38 around the series that have it recorded, about 50 at the end of the
midday one). 800 connections, 36-byte messages and rooms of 4 unless named; alternating pairs; the difference
with its 95% confidence interval. "Not measurable" means the interval includes zero. Every completed series is
listed.

| Setting | Before | After | Difference |
|---|---|---|---|
| h2c rooms, Dec 23 morning, 10 pairs | 0.812 | 0.713 | -0.100 ± 0.036 (-12.3%) |
| h2c rooms, Dec 23 afternoon, 20 pairs | 0.511 | 0.458 | -0.053 ± 0.012 (-10.3%) |
| h2c echo, Dec 23 morning, 10 pairs | 1.114 | 0.964 | -0.150 ± 0.038 (-13.4%) |
| h2c echo, Dec 23 afternoon, 20 pairs | 1.024 | 0.932 | -0.092 ± 0.038 (-9.0%) |
| TLS rooms, Dec 23 morning, 10 pairs | 1.391 | 1.273 | -0.118 ± 0.084 (-8.5%) |
| TLS rooms, Dec 23 afternoon, 30 pairs | 0.871 | 0.806 | -0.064 ± 0.031 (-7.4%) |
| TLS echo, Dec 23 morning, 10 pairs | 1.790 | 1.709 | -0.081 ± 0.121 (-4.5%): not measurable |
| TLS echo, Dec 23 morning, 30 pairs | 1.577 | 1.543 | -0.034 ± 0.053 (-2.1%): not measurable |
| TLS echo, Dec 23 midday, 30 pairs | 2.200 | 1.995 | -0.205 ± 0.104 (-9.3%) |
| TLS echo, Dec 23 afternoon, 30 pairs | 1.606 | 1.517 | -0.089 ± 0.069 (-5.5%) |
| TLS echo, Dec 24, 30 pairs | 1.810 | 1.722 | -0.089 ± 0.112 (-4.9%): not measurable |
| TLS echo, one connection, Dec 23 morning, 10 pairs | 2.165 | 1.941 | -0.224 ± 0.237 (-10.3%): not measurable |
| TLS echo, 2,508 bytes, Dec 23 morning, 10 pairs | 4.264 | 4.396 | +0.132 ± 0.210 (+3.1%): not measurable |
| TLS echo, 2,508 bytes, Dec 23 afternoon, 20 pairs | 3.719 | 3.814 | +0.095 ± 0.063 (+2.6%) |
| TLS echo, 2,508 bytes, Dec 24, 30 pairs | 4.583 | 4.605 | +0.023 ± 0.170 (+0.5%): not measurable |

The same build (before) against itself, which shows what the machine alone makes of it:

| Setting | First | Second | Difference |
|---|---|---|---|
| h2c echo, Dec 23 afternoon, 20 pairs | 0.855 | 0.894 | +0.038 ± 0.042 (+4.5%): not measurable |
| h2c echo, Dec 24, 30 pairs | 1.131 | 1.131 | -0.001 ± 0.046 (-0.0%): not measurable |
| TLS echo, Dec 23 morning, 30 pairs | 1.748 | 1.761 | +0.012 ± 0.050 (+0.7%): not measurable |
| TLS echo, Dec 23 afternoon, 30 pairs | 1.475 | 1.470 | -0.004 ± 0.050 (-0.3%): not measurable |
| TLS echo, Dec 24, 30 pairs | 1.844 | 1.831 | -0.013 ± 0.082 (-0.7%): not measurable |
| TLS echo, 2,508 bytes, Dec 24, 30 pairs | 3.891 | 3.835 | -0.056 ± 0.107 (-1.4%): not measurable |

No same-build series was run for the rooms or for one connection. Each same-build difference includes zero,
but one mean is 4.5% off, so a single series of this method can be a few percent wrong.

**Small messages over h2c, and rooms over TLS, gain.** Both series of each are measurable: 9 to 13% less user
time over h2c, 7 to 9% in rooms over TLS.

**Small messages echoed over TLS probably gain a little.** All five series with 800 connections point down, by
2 to 9%, but only two of the five are measurable.

**Messages of 2,508 bytes over TLS show no gain.** One of three series is measurably slower (+2.6%). The
30-pair repeat, run beside its same-build control, does not confirm it: the difference lies within the
method's error. The repeat's interval is wide, so it does not rule out a cost of up to about 4%.

**Which path the messages take.** In counted runs (TLS echo, 800 connections, 120 messages each way on each),
95,200 of 96,000 messages of 36 bytes left on credit: all but the first of each connection. Of the 2,508-byte
messages, 75,200 did. 16,384 bytes of credit cover six of them, so 7,200 attempts found too little credit left
and 7,200 found none lent; those 14,400 went out as direct sends, under the lock. The other 6,400 met the
writer fiber sending a WINDOW_UPDATE and went through the queue. A failed attempt costs a read of one atomic
word. In both sizes 96,000 of 96,800 reads took the lone read.

**Which half of the change matters at 2,508 bytes.** Two more builds ran against v2-dev on Dec 24, 30 pairs
each. With the lone read and no credit: -0.137 ± 0.095 (-3.3%). With credit and no lone read: +0.187 ± 0.211
(+4.6%): not measurable. This hints that credit does not pay at this size. The full change was not run
directly against either build, so it is not proof.

The kernel's time, 1.4 to 9.3 microseconds per message, is several times the user time in most series, and
this change makes no claim about it: one same-build series differs there by +0.111 ± 0.097, outside its own
interval. So the whole cost of a message falls by a much smaller share than its user time.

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

- A series run directly between this change and a build that lends no credit shows that messages of a few
  thousand bytes cost more with credit. Then a direct send lends credit only after a small message.
- `benchmarks/compare_http2_websocket_user_time.rb` shows no difference on a production Linux server, whose
  kernel and cache sizes differ from the Mac these figures come from.
- Clients that send a WINDOW_UPDATE after every message become common: each one takes the credit back.
