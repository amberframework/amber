# 0056. server.listen_backlog and server.request_slots.count are UInt16

Date: 2026-12-16. Pull request: the one that closes #2137. Issue: #2137. Follows 0055-server-max-connections-is-a-uint32-up-to-int32-max.md.

## What was chosen
- `server.listen_backlog` is a `UInt16` from the setting (`ServerConfig#listen_backlog`, `DEFAULT_LISTEN_BACKLOG`) through every method that carries it: `Server.bind_tcp_listener`, `.bind_unix_socket`, `.describe_connection_settings`, `TCPListener#listen_backlog` and the `Amber::TLS` listener. It becomes an `Int32` only at the call into Crystal's `TCPServer.new` and `UNIXServer.new`.
- `server.request_slots.count` is a `UInt16?` (`RequestSlotsConfig#count`), and so are the slot pool's own counts: `RequestSlotPool.new(count)`, `#count`, `.count_for`, `MAX_COUNT` and `GUARDED_MAX_COUNT`.
- The accepted ranges do not change: backlog 1 to 65535, slot count 1 to `RequestSlotPool::MAX_COUNT` (16384). So the messages do not change either: `server.listen_backlog must be between 1 and 65535, got <value>` and `server.request_slots.count must be between 1 and 16384, got <value>`.
- As in 0055, one range method per setting decides it: `ServerConfig.listen_backlog_within_range(Int64) : UInt16` and `RequestSlotsConfig.count_within_range(Int64) : UInt16`. The YAML converters, the `AMBER_SERVER_LISTEN_BACKLOG` and `AMBER_SERVER_REQUEST_SLOTS_COUNT` overrides and the load-time checks all read through it. So YAML or env `-1`, `0` and one past the largest get the setting's own message.

## Why
- Neither value can be negative. Seth's typing standard (2026-12-12) asks for the smallest unsigned width that fits.
- Both ranges already fit `UInt16`:
  - The backlog's largest accepted value, 65535, is `UInt16::MAX`.
  - The slot count's largest, 16384, leaves room for `MAX_COUNT` to grow fourfold.
- The kernels hold the backlog in far less than `UInt32`:
  - `listen(2)` takes an `int`.
  - Linux caps it at `net.core.somaxconn` (`net/socket.c`, `__sys_listen_socket`, which `__sys_listen` calls: `if ((unsigned int)backlog > somaxconn) backlog = somaxconn;`).
  - macOS replaces anything at or below 0, or above `kern.ipc.somaxconn`, with `kern.ipc.somaxconn` (`bsd/kern/uipc_socket.c`, `solisten`). It then stores the queue limit in a `short so_qlimit` (`bsd/sys/socketvar.h`).
  - So a backlog past 65535 could never take effect, and `UInt32` would only widen a type past every value the server can use.
- The slot pool builds an `Array(RequestSlot)` of `count` slots and a region of `count` strides. Both take the count widened to `Int32` or `UInt64` at that one place.
- `UInt32`, to match `server.max_connections` (0055), was weighed. Matching types between settings is not a reason the standard recognizes, and `max_connections` is `UInt32` only because its own range needs it.

## Evidence
- `spec/amber/configuration/server_config_spec.cr`: `listen_backlog` 1 and 65535 load from YAML and validate. YAML `0`, `-1` and `65536` are refused with the exact message.
- `spec/amber/configuration/request_slots_config_spec.cr`: `count` 1 and 16384 accepted. YAML `0`, `-1` and `16385` are refused with the exact message.
- `spec/amber/configuration/env_override_spec.cr`: both overrides accept the edges and refuse `-1`, `0` and one past the largest with the exact message.
- `spec/amber/server/request_slot_pool_spec.cr`: `RequestSlotPool.new` refuses 0 and 16385 with its exact message, and `.count_for` returns a `UInt16`.

## Rejected
- `UInt32` for both: wider than any accepted value.
- Plain `UInt16` fields without converters: YAML `-1` would fail as `Can't read UInt16` with no setting name.
- Raising the backlog ceiling above 65535 (Linux keeps `sk_max_ack_backlog` as a `u32`): a range change, not a type change. It is not asked for, and on macOS it would not take effect.

## What would change it
- A slot count past 65535 (`MAX_COUNT` growing fourfold), or a need for a backlog above 65535 on Linux.

## Cost
- Code that sets either value from an `Int32` variable converts it (`value.to_u16`). Integer literals still work.
- A non-number in either override now raises `Invalid Int64: <value>` where it raised `Invalid Int32: <value>`.
