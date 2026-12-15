# 0037. Specs wait on an internal count of accepted connections, kept by `ConnectionLimit`

Date: 2026-12-15. Issue: #2061.

## What was chosen

`Amber::Server::ConnectionLimit` keeps `accepted_connection_count : UInt64`, a count of the connections its listeners have accepted since it was made. `ListenerWithConnectionLimit#accept?` adds one through `count_accepted_connection` after the accepted connection's slot stops counting as a waiting listener's. Both methods are `:nodoc:` and their doc comments say they are internal, for Amber's own specs. Specs that wait for a connection to have taken its slot wait for this count, which only grows, instead of polling `open_connection_count`, which can hold the value they look for for less than a second.

## Why

`open_connection_count` falls back as soon as the server closes a connection: in "closes idle connections at the limit after the timeouts" it is 2 for about 300 ms, and in the pipelining example 1 for about one second. A spec fiber held off longer than that misses the value and fails while the server is right (#2061). A count that only grows stays true once reached. Updating it after the waiting-listener count drops keeps the two counts in step: once the spec sees the connection counted, `open_connection_count` counts it too, until its slot comes back. It costs one atomic add per accepted connection, no allocation, and nothing per request.

## Evidence

`spec/amber/server/connection_limit_spec.cr`: the `ListenerWithConnectionLimit#accept?` examples check the count, `open_connection_count` and `waiting_listener_count` before the accept, while it waits, after it and after the slot is given back; with the count not updated, the pipelining, idle-at-limit and pressure examples fail at their 10 s deadlines with their messages.

## Rejected

- A counting listener in the spec, wrapped inside `ListenerWithConnectionLimit`: it counts inside the accept, before the slot stops counting as a waiting listener's, so on four threads a spec can see the connection accepted while `open_connection_count` still reads 0, and take that for the slot given back.
- A client-side event: a client that sends nothing (the silent client of the idle-at-limit example) has none.
- Keeping the polls of `open_connection_count` with longer deadlines: the value they wait for still lasts only as long as the server's timeouts.

## What would change it

A public, documented connection-metrics API for applications would replace this internal count.
