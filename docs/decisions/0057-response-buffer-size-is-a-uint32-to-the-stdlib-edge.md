# 0057. The response buffer size is a UInt32 up to the stdlib edge

Date: 2026-12-16. Pull request: the one that closes #2143. Issue: #2143. Follows 0055-server-max-connections-is-a-uint32-up-to-int32-max.md and 0056-listen-backlog-and-request-slot-count-are-uint16.md.

## What was chosen
- `server.request_slots.buffer_bytesize` is a `UInt32` (`RequestSlotsConfig#buffer_bytesize`, `MIN_BUFFER_BYTESIZE`, `MAX_BUFFER_BYTESIZE`). So is every Amber method that carries the response buffer size:
  - `RequestSlotPool#buffer_bytesize` and `.round_to_pages`;
  - `RequestSlotLease#bytesize`, `HeapRequestSlotLease.new` and `RequestSlot.new`;
  - `RequestSlotSource`;
  - `RequestLoop`, `RequestProcessorWithDeadlines`, `HTTPServerWithConnectionLimits` and `Amber::HTTP2::DualProtocolServer`;
  - `Amber::HTTP2::ResponsePool` and `StreamResponse::PooledStreamOutput`.
- It becomes an `Int32` once, where an output hands it to Crystal's `IO::Buffered` (`@buffer_size`, which the stdlib declares as `Int32`).
- The default for code that builds these without a setting is `RequestSlotPool::DEFAULT_BUFFER_BYTESIZE` (`IO::DEFAULT_BUFFER_SIZE` as a `UInt32`, 32768). The setting's default is that constant too.
- The accepted range does not change: 4096 to 1048576. Neither does the message: `server.request_slots.buffer_bytesize must be between 4096 and 1048576, got <value>`.
- As in 0055 and 0056, one range method decides it: `RequestSlotsConfig.buffer_bytesize_within_range(Int64) : UInt32`. The YAML converter, the `AMBER_SERVER_REQUEST_SLOTS_BUFFER_BYTESIZE` override and `validate!` all read through it. So YAML or env `-1`, `4095` and `1048577` get the setting's own message.
- `RequestSlotPool.new` checks the same range through `RequestSlotPool.buffer_bytesize_within_range(UInt32) : UInt32` before it rounds to pages. `.round_to_pages` refuses a size whose rounding would pass `UInt32::MAX` with `ArgumentError`. The two limits live on `RequestSlotPool` (`MIN_BUFFER_BYTESIZE`, `MAX_BUFFER_BYTESIZE`), and `RequestSlotsConfig`'s constants of the same names point at them.
- Two counts on the lines this edits also become unsigned:
  - the slot index, `RequestSlot#index`, is a `UInt16`, because it stays below `RequestSlotPool::MAX_COUNT`;
  - `ResponsePool`'s capacity is a `UInt16` (`DEFAULT_CAPACITY` 1024).
  - A heap lease has no index. Its poison marker reads `heap` where it read `-1`.

## Why
- A buffer size cannot be negative. Seth's typing standard (2026-12-12) asks for the smallest unsigned width that fits.
- The largest accepted value, 1048576, needs more than `UInt16`, so the type is `UInt32`.
- `UInt32` everywhere, the stdlib's own `Int32` fields included, is not possible:
  - `IO::Buffered` keeps `@buffer_size : Int32`, and Amber's outputs set it directly.
  - So one conversion at that field is the smallest number of edges.
  - Every constructor a size enters through checks it first with `RequestSlotPool.buffer_bytesize_within_range`, which raises `ArgumentError` "Response buffer size must be between 4096 and 1048576, got <value>" outside that range. The constructors are `RequestSlotPool.new`, `RequestSlotSource.new`, `RequestLoop.new`, `RequestProcessorWithDeadlines.new`, `DualProtocolServer.new` (and so `HTTPServerWithConnectionLimits.new`), `ResponsePool.new`, `PooledStreamOutput.new` and `HeapRequestSlotLease.new`, and each checks before it allocates. So a size from `Int32::MAX + 1` to `UInt32::MAX`, which the `UInt32` type admits, is refused by name, and `to_i32` only ever sees 4096..1048576.
- `GC.malloc_atomic`, `madvise` and `mincore` take `LibC::SizeT`, which an unsigned value widens into without a check.

## Evidence
- `spec/amber/configuration/request_slots_config_spec.cr`:
  - `buffer_bytesize` 4096 and 1048576 load from YAML and validate. YAML `4095`, `-1` and `1048577` are refused with the exact message.
  - `AMBER_SERVER_REQUEST_SLOTS_BUFFER_BYTESIZE` accepts 4096 and 1048576 and refuses `4095`, `-1` and `1048577` with the exact message.
  - `.buffer_bytesize_within_range` accepts both edges and refuses one step past each.
- `spec/amber/server/request_slot_pool_spec.cr`: a pool built at 1048576 bytes lends a slot of 1048576 bytes, every byte writable. 4095, 1048577 and `UInt32::MAX` raise `ArgumentError` with the whole message. `.round_to_pages` keeps the largest whole number of pages a `UInt32` holds and refuses one byte more. `.round_to_pages` returns a `UInt32`. A returned slot's poison marker names its index.
- `spec/amber/server/response_buffer_size_spec.cr`: `.buffer_bytesize_within_range` and every constructor above keep 1048576 and refuse 4095, 1048577, `Int32::MAX + 1` and `UInt32::MAX` with the whole message, never `OverflowError`; `PooledStreamOutput.new` refuses before it allocates.
- `spec/amber/server/request_slot_lease_spec.cr`: heap leases of 4096 and 1048576 bytes are writable end to end; 4095, 1048577, `Int32::MAX + 1` and `UInt32::MAX` are refused before allocating; the poison marker names `heap`.
- `spec/amber/server/slot_response_spec.cr`: with a 1048576-byte buffer, slots on and off, a 1048576-byte body gets `Content-Length` and one byte more gets chunked framing.

## Rejected
- `UInt32` up to and including `IO::Buffered`: the stdlib field is `Int32` and cannot change from Amber.
- Plain `UInt32` fields without a converter: YAML `-1` would fail as `Can't read UInt32` with no setting name.
- `UInt64`: wider than any accepted value.

## What would change it
- A stdlib `IO::Buffered` that takes an unsigned size, or a buffer above 1048576 bytes.

## Cost
- Code that passes an `Int32` variable or constant (for example `IO::DEFAULT_BUFFER_SIZE`) converts it (`value.to_u32`). Integer literals still work.
- A non-number in the override now raises `Invalid Int64: <value>` where it raised `Invalid Int32: <value>`.
- A heap lease's poison marker names `heap` instead of `-1`.
