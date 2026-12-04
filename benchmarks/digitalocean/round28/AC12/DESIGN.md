# AC12 design: preallocated request slots, reused outside the collector

Card AC12 of the Amber capacity program (vault `plans/week-relay-2026-11-28/chunks/AC12.md`, `plans/amber-capacity-2026-12-03/PLAN.md`). Written 2026-12-04 before any code, as the card requires. Base: amber `v2-dev` at `df7850f71`.

## 1. The ask

Seth, 2026-12-04: the collector is the largest cost (AC3: allocation and GC 25-44% of CPU; AC5: collector pauses set the game relay's tail). The server knows its maximum concurrent requests at boot, so it can allocate that many request slots once and recycle them. His first requirement: a reused slot must never let one request's bytes reach another (the Heartbleed class of bug, where a reply copied bytes past the current request's data from a reused buffer).

## 2. What the census says (`census/census.md`)

Every allocation of one request, from AC9's trace of `HTTP::Server::RequestProcessor#process` on the final AC9 tree (`AC9/allocation-trace/trace-ac9.txt.gz`; `census/census.rb` regenerates the table). The probe calls `process` once per request, so the rows marked "connection" are made once per connection in a real server.

| Group | P0 empty GET | P1 schema JSON | P2 schema CBOR |
|---|---:|---:|---:|
| Once per connection: the 32 KiB response output buffer | 32,768 B | 32,768 B | 32,768 B |
| Once per connection: Response, its Headers and Output objects | 336 B | 336 B | 336 B |
| Per request, objects the app can hold a reference to (request, headers, context, URI, route result, controller, params, parsed body, the action's objects, the encoded response) | 1,185 B in 14 | 5,156 B in 58 | 4,463 B in 62 |
| Per request, server-internal objects no app code sees (header lookups that build arrays, lowercase copies, MIME parse, JSON lexer scratch, the schema `Definition` built per request, validation results) | 188 B in 11 | 3,572 B in 81 | 2,389 B in 54 |

On the droplet AC9 measured 1,495 B (P0) and 9,945 B (P1) per request, which matches the per-request rows plus allocator rounding.

What this means for the design:
1. The only buffer-sized memory on the request path is the output buffer, and it is tied to the connection, not to the request: an idle keep-alive connection keeps its 32 KiB. HTTP/2 does the same per stream in flight (`StreamResponse::StreamOutput`, pooled up to 1,024 idle outputs by `ResponsePool`, all in the collector's heap).
2. Most per-request bytes are small objects that application code can hold a reference to. Reusing those would let a handler (or a fiber it spawned) that kept a reference read the next request's data. That is exactly the bug class Seth named, so this design never reuses an object the app can reach (section 4, rule S1).
3. The server-internal per-request objects (188 B on P0, 3.6 KB on P1) are not buffers; they are allocations made by code that could avoid them (`Headers#cast`, `keep_alive?` lowercasing, the schema `Definition` built twice per request, `LegacyResult` per validator). They are fixed in place, not by slots; section 8 lists them as follow-ups with their bytes.

So "allocate close to nothing" is reached in two steps. AC12 builds the slot pool and moves every buffer onto it (memory per connection, memory per stream in flight, bounded peak, and a server-wide limit on requests in flight, which also closes AC3's 256 x 100 out-of-memory collapse). The per-request allocation that remains is then the app-visible objects plus the server-internal follow-ups.

## 3. The design

### 3.1 The slot region: one mapping at boot, outside the collector

`Amber::Server::RequestSlotPool` maps one anonymous region at boot (`LibC.mmap`, `PROT_READ | PROT_WRITE`, `MAP_PRIVATE | MAP_ANONYMOUS`, plus `MAP_NORESERVE` on Linux), sized `count x (buffer_bytesize + page)`. Each slot is `buffer_bytesize` bytes (32,768 by default, Crystal's `IO::DEFAULT_BUFFER_SIZE`) followed by one page set to `PROT_NONE` with `mprotect`.

- **Outside the collector:** the region is not in Boehm's heap, holds no pointers, and is never freed, so the collector never scans it, never counts it toward its heap growth, and never pauses for it. Untouched pages cost no resident memory, so preallocating 1,024 slots costs about 36 MiB of address space and only as much RSS as slots that have actually been used.
- **Guard pages:** a read or write that runs past a slot's buffer hits a `PROT_NONE` page and faults; it cannot reach the neighboring slot's bytes. This is a hardware backstop under the software bounds in 3.4.
- Platforms without `mmap` (Windows, WebAssembly) take the pool's fallback: one `GC.malloc_atomic` block per slot, no guard pages; the software rules still hold. `{% if flag?(:unix) %}` selects the mapping.

Each `Amber::Server::RequestSlot` (a plain Crystal object, allocated once at boot) holds its index, its buffer as a `Bytes` of exactly `buffer_bytesize` (a bounded `Slice`, so every access is bounds-checked), its owner fiber, and a generation counter.

### 3.2 Taking and giving back

`RequestSlotPool#take : RequestSlot` waits while every slot is taken (a `Channel(RequestSlot)` buffered to `count` and filled at boot), records `Fiber.current` as the owner and bumps the generation. `#give_back(slot)` resets the slot (3.4) and sends it back. `#try_take : RequestSlot?` returns `nil` instead of waiting, for HTTP/2 (3.3).

- **One owner at a time:** `give_back` raises `RequestSlot::AlreadyReturnedError` when the slot is not taken (a double give-back), in every build. In builds without `-Drelease`, `take`, buffer binding and `give_back` also check `Fiber.current == owner` and raise `RequestSlot::WrongOwnerError` otherwise.
- **Exhaustion waits** the way the connection limit does: an HTTP/1.1 connection whose request has arrived waits in `take` with its bytes in the socket, as a connection over `max_connections` waits in the listen backlog. HTTP/2 refuses instead (3.3).

### 3.3 Who uses a slot

**HTTP/1.1.** `Amber::Server::SlotResponse < HTTP::Server::Response` installs `Amber::Server::SlotOutput < HTTP::Server::Response::Output` as its output. The per-connection request loop (`RequestProcessorWithDeadlines`, and the plain `DualProtocolServer` path when slots are on) takes a slot after `HTTP::Request.from_io` returns a request and before the handler runs, binds the slot's buffer to `SlotOutput` as its write buffer, and gives the slot back after the response is closed and flushed to the socket (`response.output.close`, `io.flush`), before any upgrade handler runs and in an `ensure` on every error path. Between requests the connection holds no output buffer: an idle keep-alive connection drops 32 KiB of process memory.
- With `count >= max_connections` and HTTP/1.1 only, every connection gets a slot without waiting, because an HTTP/1.1 connection has at most one request in flight. The default sizing in 3.5 keeps this true.
- Subclassing is used instead of reopening stdlib classes: `SlotOutput` reaches the `IO::Buffered` instance variables it inherits (`@out_buffer`, `@buffer_size`, `@out_count`) to bind and release the buffer, and changes no stdlib file.

**HTTP/2.** The pool is server-wide, shared by every connection. When `ServeConnection` receives a new stream (`RequestReceived`) it calls `try_take`. With no slot free it resets the stream with `REFUSED_STREAM` (RFC 9113 section 8.7: the client may retry it; no part of the request was processed), and the server advertises `SETTINGS_MAX_CONCURRENT_STREAMS` no higher than the slot count. Waiting is not used here on purpose: the connection's reader fiber also delivers DATA and WINDOW_UPDATE for streams already holding slots, so blocking it while every slot is held by streams waiting for their own body bytes would deadlock. The stream's `StreamOutput` writes through the slot's buffer instead of a buffer from `ResponsePool`; the slot goes back in `Stream#serve`'s `ensure`, after the response's last DATA has been copied to the connection's outbound queue. This is the server-wide limit on streams in flight that AC3's 256 x 100 collapse called for.

### 3.4 Safety argument: no byte of request A can reach request B

The bytes a request can observe are: its request line, headers, body, params and parsed body (what the handler reads), and its response as sent on the wire. The argument covers each way bytes could cross.

- **S1. Nothing the app can reach is reused.** `HTTP::Request`, its `Headers`, `HTTP::Server::Context`, the route result, the controller, params, parsed bodies and the `Response`/`StreamResponse` object are created fresh for each request, as today. Strings are immutable in Crystal, so a string handed to A's handler can never later hold B's bytes. A handler that keeps a reference after its request ends holds only A's own objects.
- **S2. Slot memory is never readable by request code.** The only slot memory is the response output buffer. `HTTP::Server::Response` and `StreamResponse` raise on `read`; no API returns the buffer or a view of it. The buffer is reached only by `IO::Buffered#write` (copies the app's bytes in) and `flush` (copies `[0, @out_count)` to the socket).
- **S3. Length reset, so reads past the current data are impossible by construction.** `flush` emits exactly `Slice.new(@out_buffer, @out_count)`. On give-back the slot sets `@out_count = 0` (bytes A wrote but never flushed are discarded, never sent) and unbinds the buffer from A's output. B's first flush can therefore emit only bytes B wrote after binding. Every view of the slot is a `Slice` bounded to `buffer_bytesize`; there is no raw pointer arithmetic outside `SlotOutput#bind` and the pool's mapping.
- **S4. A kept response cannot write into another request's slot.** On give-back `SlotOutput` (and `StreamOutput`) is left closed with its buffer pointer null. A handler or fiber that kept A's response and writes after A ended gets `IO::Error` ("closed"); it never touches the slot B now holds. `ResponsePool` already uses this rule for HTTP/2 outputs; slots keep it.
- **S5. One owner.** A slot is held by exactly one fiber between `take` and `give_back` (double give-back always raises; wrong-owner raises in debug builds), so two requests never share a buffer at the same time.
- **S6. Zeroing as a tripwire.** Debug builds (without `-Drelease`) zero the whole buffer on give-back, so a broken S3 shows up as zero bytes in specs rather than as another request's data. Release builds rely on S3 and skip the 32 KiB clear, which would cost about 1-2 µs per request.
- **S7. Guard pages.** A slice bug that passed the bounds check (unsafe code) would fault on the guard page instead of reading or writing a neighbor slot.

What the argument does not cover: memory the app manages itself (its own caches, a global it writes request data into), and the socket's and TLS layer's own buffers, which are per connection and unchanged here.

### 3.5 The setting

`server.request_slots` in Amber's server config (`Amber::Configuration::ServerConfig`, YAML `server: request_slots:`, environment override `AMBER_SERVER_REQUEST_SLOTS_*` like `server.http2`), a typed `RequestSlotsConfig`:
- `enabled : Bool` (default chosen from the measurements, section 6; starts `false`).
- `count : Int32?`: `nil` sizes the pool at boot from the server's own limits: `max_connections` (after the open file limit is applied) plus `http2.max_concurrent_streams` (default 100) when `max_connections > 0`; 1,024 when `max_connections` is 0. A value is validated `>= 1`.
- `buffer_bytesize : Int32` (default 32,768; validated 4,096 to 1,048,576 and rounded up to the page size).

Boot logs one line: slot count, buffer size, address space reserved.

## 4. Specs (built with the code)

- `spec/amber/server/request_slot_pool_spec.cr`: take and give back; exhaustion waits and resumes in order; `try_take` returns nil when empty; double give-back raises; wrong owner raises in debug builds; guard page sits after each slot (a probe in a child process that writes one byte past a slot dies with SIGSEGV/SIGBUS); count and buffer sizing from settings.
- `spec/amber/server/request_slot_leak_fuzz_spec.cr`: one slot, so every request reuses it. Request A carries a random 32-byte secret in its target, query, a header and its body, and its response echoes the secret into a body that fills a random part of the buffer, sometimes left unflushed by raising mid-handler; request B, shorter, arrives next on the same slot. B's handler records its path, query, every header, body, params and parsed body; the test reads B's full response bytes off the wire. Asserts: no 8-byte window of A's secret appears in anything B's handler saw or in B's response bytes. Runs 1,000,000 random pairs over HTTP/1.1 (and 100,000 over HTTP/2, A and B as streams on one connection with one slot) when `AMBER_SLOT_FUZZ_PAIRS=1000000`; CI runs 10,000. A seed is printed and replayable.
- A kept-response spec: A's handler keeps its response and writes to it after B has taken the slot; the write raises and B's bytes are unchanged.
- HTTP/2: exhaustion resets the new stream with `REFUSED_STREAM` and serves it on retry; `SETTINGS_MAX_CONCURRENT_STREAMS` never exceeds the slot count.
- The full suite passes with `request_slots.enabled` on and off.

## 5. What is measured (card step 4)

Round 28 harness, `$4` droplet (`s-1vcpu-512mb-10gb`), three pairs, same droplets, one binary run with slots off and on alternately (the setting by environment override), D-new chain. Cells: T1 P0 and P1 at C16 and C256; T2 P1 S10 at C16 and C256; plus idle memory per connection at 1,000 held. Columns: CPU per request, allocation per request, collections per second, p99, peak and steady RssAnon. Expected: allocation per request unchanged on HTTP/1.1 (the buffer was per connection) and lower on HTTP/2 (no output per stream from the heap); memory per idle HTTP/1.1 connection about 32 KiB lower; peak memory bounded at C256 x S100 instead of the out-of-memory kill; CPU per request within noise or lower (fewer bytes in the collector's heap moves its pacing, which AC9 found matters, so this is measured, not assumed).

## 6. Choosing the default

`enabled` defaults to `true` if, on the same droplets, CPU per request is no worse than 2% on every cell and memory is lower on the idle and C256 cells; otherwise it stays `false` and RESULTS.md names the cell that kept it off. Generated apps (amber_cli) follow the default.

## 7. Paper trail (PLAN section 10)

environment.json per run, raw outputs, the harness at a commit, RESULTS.md with predictions against results, an independent review of this design (0 MAJOR before the build merges) and of the PR, droplet create/destroy log lines, a decision_log line.

## 8. Follow-ups, not in AC12

Server-internal per-request allocations, fixed where they are: `Headers#cast` arrays and `keep_alive?` lowercasing (188 B on every request), the schema `Definition` built twice per request (368 B), `LegacyResult` and `Validator::Context` per validator (1,440 B), MIME parsing in the charset check (141 B), JSON lexer scratch (1,183 B; a per-slot lexer would need a stdlib lexer that can restart on a new string). The socket's and TLS layer's own per-connection buffers. The HTTP/2 connection's 64 KiB read buffer (AC3).
