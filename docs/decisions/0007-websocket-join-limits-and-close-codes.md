# 0007. A socket joins at most 100 channel topics, a topic holds at most 10,000 sockets, and an invalid close code ends the connection with 1002

Date: 2026-12-10. Pull request: #1855. Issue: none (internal review of the WebSocket server).

## What was chosen
Two new settings in `Amber::Configuration::WebSocketsConfig`: `max_channels_per_socket` (default 100, range 1 to 10,000) and `max_subscribers_per_channel` (default 10,000, range 1 to 1,000,000, counted per channel topic in each server process). A join past either is refused before the channel's `handle_joined` runs, with `{"event":"join_refused","topic":"...","reason":"too_many_channels"}` or `"reason":"channel_full"`, and the socket stays open. A close frame whose code is outside 1000 to 1003, 1007 to 1014 and 3000 to 4999, or whose body is one byte, is answered with close code 1002, and `on_close` (the socket's disconnect cleanup) is called at once; every other protocol error `Connection` detects calls `on_close` the same way.

## Why
Nothing bounded how many topics one socket could join: 100,000 joins on one connection grew the heap by about 103 MiB, and each join copied the socket's growing list of topics, so the work per join grew with the joins already held. A topic with no cap on its sockets makes every broadcast to it as large as the process allows. A close code of 5000 or more raised `ArgumentError` out of `Connection#run`, so the socket stayed registered, joined and present until the next heartbeat (30 seconds by default). RFC 6455 section 7.4 lists the codes a peer may send and section 7.1.7 says to fail the connection on a protocol error; 1002 is the code for it (section 7.4.1).

## Evidence
- `spec/amber/websockets/subscription_manager_spec.cr`: 10,000 refused joins on a socket at its limit allocated 26,067,760 to 26,101,648 bytes over 8 runs (crystal-alpha 1.22.3, Apple M-series, `GC.stats.total_bytes`); the ceiling is 32 MiB, decision 0004's margin. The same 10,000 joins on the parent commit, all accepted, allocated 462,011,408 bytes. Unverified on Linux until CI runs it.
- `spec/amber/websockets/close_code_spec.cr`: on the parent, codes 5000 and 65535 raise `ArgumentError: Invalid HTTP::WebSocket::CloseCode` out of `run`, and 0, 999, 1004, 1005, 1006, 1015, 1016 and 2999 are answered with an empty close instead of 1002.

## Rejected
- No default limit (off until set): a socket of any app with a wildcard channel could keep joining without bound until the app set a limit.
- A lower per-socket default (10 or 20): a dashboard or chat client that follows one topic per conversation can reasonably hold dozens; 100 leaves room and still bounds what one connection can hold.
- A topic count found by scanning every registered socket at each join: it is linear in the sockets of the process for every join; a count per topic under a mutex is constant time and its entry is deleted at zero, so the table holds only topics with a subscriber.
- Closing the socket on a join past a limit: a client that over-joins by mistake would lose every channel it holds; the refusal names the limit and leaves the socket as it was.
- Answering an invalid close code with an empty close, as before: RFC 6455 section 7.4 makes it a protocol error, and a client library that sent it learns nothing.
- A process-wide cap on sockets: it is a different limit (connections, not joins) with its own trade-offs; left for its own change.

The per-topic limit counts sockets, not people: one client that opens 10,000 sockets to a topic fills it for everyone else. Limiting sockets per client or per session is a separate setting, left for its own change.

## What would change it
An application reporting more than 100 topics per socket as normal use (for example a client that follows one topic per visible list row), or more than 10,000 sockets on one topic in a single process as normal load, reopens the defaults. A later WebSocket RFC that registers codes in 1016 to 2999 widens the accepted ranges.
