# AC12 design: preallocated request slots, reused outside the collector

Card AC12 of the Amber capacity program (vault `plans/week-relay-2026-11-28/chunks/AC12.md`, `plans/amber-capacity-2026-12-03/PLAN.md`). Written 2026-12-04 before any code, as the card requires. Revision 8 passed design-review-8 (0 MAJOR, 3 MINOR; this text, revision 9, folds in those three minors, section 16). Revision 8 answered design-review-7 (1 MAJOR, 3 MINOR; section 15). Revision 7 answered design-review-6 (4 MAJOR, 5 MINOR; section 14). Revision 6 answered design-review-5, a fresh reviewer (4 MAJOR, 7 MINOR; section 13). Revision 5 answered design-review-4 (1 MAJOR, 3 MINOR; section 12). Revision 4 answered design-review-3 (3 MAJOR, 4 MINOR; section 11). Revision 3 answered design-review-2 (3 MAJOR, 6 MINOR; section 10). Revision 2 answered design-review-1 (8 MAJOR, 7 MINOR; vault `reports/amber-capacity-2026-12-03/AC12/reviews/design-review-1.md`); section 9 maps each finding to its change. Base: amber `v2-dev` at `df7850f71`.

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
1. In the request path itself the only buffer-sized memory is the output buffer (the socket and TLS layers below keep their own per-connection buffers, which this card leaves as they are), and it is tied to the connection, not to the request: an idle keep-alive connection keeps its 32 KiB. HTTP/2 does the same per stream in flight (`StreamResponse::StreamOutput`, pooled up to 1,024 idle outputs by `ResponsePool`, all in the collector's heap).
2. Most per-request bytes are small objects that application code can hold a reference to. Reusing those would let a handler (or a fiber it spawned) that kept a reference read the next request's data. That is exactly the bug class Seth named, so this design never reuses an object the app can reach (section 4, rule S1).
3. The server-internal per-request objects (188 B on P0, 3.6 KB on P1) are not buffers; they are allocations made by code that could avoid them (`Headers#cast`, `keep_alive?` lowercasing, the schema `Definition` built twice per request, `LegacyResult` per validator). They are fixed in place, not by slots; section 8 lists them as follow-ups with their bytes.

So "allocate close to nothing" is reached in two steps. AC12 builds the slot pool and moves the response output buffer onto it, held only while a response is being written (memory per idle connection, memory per stream in flight, and a heap the collector no longer has to grow for buffers). It also gives HTTP/1.1 a fresh response object per request, which closes a cross-request hazard stdlib has today (section 3.4, S1). The per-request allocation that remains is then the app-visible objects plus the server-internal follow-ups.

## 3. The design

### 3.1 The slot region: one mapping, outside the collector

`Amber::Server::RequestSlotPool` maps one anonymous region when the server starts (`Amber::Server#start`, in each process: cluster workers are separate processes started with `Process.new`, so each maps its own and nothing is shared across a fork). The mapping is `LibC.mmap` with `PROT_READ | PROT_WRITE` and `MAP_PRIVATE | MAP_ANONYMOUS` (`MAP_ANON` on macOS and the BSDs); Linux adds `MAP_NORESERVE` (`0x4000`), declared by Amber in its own `lib` binding because stdlib's `LibC` has no constant for it. The region holds `count` buffers of `buffer_bytesize`. Normally the region is one mapping with a `PROT_NONE` guard page at each end only, so it costs three entries against Linux's `vm.max_map_count` however many slots it holds; fiber stacks (two mappings each) keep the rest of that budget. Builds with `-Damber_slot_guards` (the specs pass it) put a `PROT_NONE` guard page after every slot and cap `count` at 1,024, so the extra mappings stay small (review 6, n3). `count` is capped at 16,384 (review 5, A4).

- **Outside the collector:** the region is not in Boehm's heap, holds no pointers and is never freed, so the collector never scans it and never grows its heap for it. A collector-managed `RequestSlot` object holding a raw pointer into the region is sound: Boehm ignores pointers outside its heap, and the region lives as long as the process.
- **Resident memory follows use (review M8):** free slots form a last-in-first-out stack, so the slots in steady use are the same few at the top and their pages stay warm, while slots at the bottom go cold. A trim fiber in the pool runs every `trim_interval` (10 s) and calls `madvise(MADV_DONTNEED)` (outside the lock, as described under Threads below) on every free slot that was not taken since the previous trim, over the slot's buffer only (page-aligned start, length `buffer_bytesize` rounded to whole pages, ending before the guard page), so a burst's pages go back to the kernel and RssAnon falls with load. Linux is the measured platform. macOS uses `MADV_FREE_REUSABLE` as best effort and is not measured. Trimming is off while `poison_on_release` is on (except in the trim spec), because it would wipe the markers.
- **Guard pages:** with `-Damber_slot_guards` a write or read that runs past a slot's buffer faults on the `PROT_NONE` page after it, so the specs prove the bound; otherwise only the region's ends are guarded and the bound is the software invariant of 3.3.
- **Platforms without `mmap`** (Windows, WebAssembly) get the same pool with one `GC.malloc_atomic` block per slot and no guard pages or trimming; the software rules below still hold. `{% if flag?(:unix) %}` chooses.

**Threads:** Crystal 1.22's default execution context runs one thread, but it can be resized, so the pool does not rely on that. The free list and the miss counter sit behind one `Mutex` in the pool. Each buffer's lease state is **one** `Atomic(UInt64)` word changed only by compare-and-set: a 48-bit generation, one released bit, and a 15-bit count of writes in flight (an entry that would pass 32,767 raises `IO::Error`). A 48-bit generation bound 100,000 times a second on one slot wraps after about 89 years, so no write window can span a wrap. Transitions, `(g, released, n)`:

| Event | From | To | Who returns the buffer |
|---|---|---|---|
| buffer is free | | `(g, 1, 0)` | |
| bind, by the entering call (counted) | `(g, 1, 0)` | `(g+1, 0, 1)`, one compare-and-set | |
| a bind that lost the install race | `(g+1, 0, 1)` | `(g+1, 1, 0)` | the loser, at once |
| writer enters (holding generation h) | `(h, 0, n)` | `(h, 0, n+1)`; any other word raises `IO::Error` (closed) | |
| writer leaves | `(h, r, n)` | `(h, r, n-1)` | the writer, when r = 1 and n-1 = 0 |
| release | `(h, 0, n)` | `(h, 1, n)` | release, when n = 0 |
| trim | free slots only, word untouched | | |

Each output also has its own `Atomic` retired flag, set before release and checked first on entry, so a writer of a finished request fails on its own output before it looks at the lease.

**Entry on an output with no lease yet (review 5, A2).** Every counted call (`write`, `write_byte`, `flush`, `close`) enters before it touches a buffer. If the output has no lease, the entering call binds one: it takes a free slot (or a fallback lease) and binds it with one compare-and-set from `(g, 1, 0)` to `(g+1, 0, 1)`, so the binder is counted from the first instant, then installs the lease in the output with a compare-and-set on the output's lease reference. If another call installed a lease first, the loser releases its own fresh lease (count 1 to 0 with the released bit, so it returns at once) and enters the winner's. The output's lease reference has three states: none, a lease, and `RETIRED`. Release swaps it to `RETIRED` in one atomic exchange and then releases whatever lease it held; an install is a compare-and-set from none, so a call that checked the retired flag just before the release cannot install afterward: its compare-and-set fails against `RETIRED`, it releases its fresh lease and raises `IO::Error` (closed). Every counted call enters a lease before it writes anything, including a write larger than the buffer that `IO::Buffered` sends straight to the connection, so such a write in flight is counted and S5a sees it (review 6, B1). Each call remembers the lease and generation it entered and leaves exactly that one. No byte is copied into a buffer by a call that is not counted on it. A writer enters by incrementing the count only if the generation matches and the released bit is clear (otherwise it raises `IO::Error`, closed); it leaves by decrementing, and if that leaves the count at zero with the released bit set, that writer returns the buffer. Release sets the released bit; if the count was zero at that moment, release returns the buffer. Exactly one party sees the transition to "released with no writers", so the buffer is returned exactly once and never while a write can still read it, on any number of threads (review 3, R3). Trim pops cold slots off the bottom of the free list under the lock, calls `madvise` outside it, and puts them back at the bottom, so binds never wait on trimming (review 3, m1). Amber's own `lib` binding declares `MAP_NORESERVE` and macOS's `MADV_FREE_REUSABLE`, which stdlib's `LibC` lacks.

Each `Amber::Server::RequestSlot` (allocated once, at start) has its index, its buffer pointer and size, its owning output (the object, not a fiber) with the generation it bound under, its lease word (below) and the time it was last taken.

### 3.2 The HTTP/1.1 request loop is Amber's own

Stdlib's `HTTP::Server::RequestProcessor#process` builds one `Response` per connection and calls `reset` on it for each request (request_processor.cr:30 and 43; response.cr:59-68 and 252-259). A handler that keeps request A's response, or a fiber it started, therefore writes into the response of request B on the same connection and can read B's headers: behind a proxy that pools connections, A and B are different users. Slots cannot be bound safely into that loop, so Amber runs its own.

`Amber::Server::RequestLoop` is the per-connection loop. It is stdlib 1.22's `process(io)` (Crystal is Apache-2.0; the file carries the notice) with one change: **every request gets a fresh `Amber::Server::SlotResponse`** (a `HTTP::Server::Response` subclass) and fresh `Context`, and at the end of each request the response is retired: its output is released and closed for good, so a kept reference raises `IO::Error` on any write and holds only A's own headers. Everything else is kept as stdlib has it, with the 1.22 source as the reference: `max_request_line_size` and `max_headers_size`, the `HTTP::Status` answers for a bad head, the 400 for a request with both `Content-Length` and `Transfer-Encoding` (request smuggling), `Connection: keep-alive`, remote and local addresses, `Log.with_context`, the 500 on an unhandled exception, `skip_request_body` before an upgrade, and the keep-alive and body-drain rules for the next request. `RequestProcessorWithDeadlines` (both entry points) and the plain `DualProtocolServer` HTTP/1.1 path run `RequestLoop` whether or not `request_slots` is enabled: the fresh response per request is a safety fix for today's code, not part of the optimization (review 5, m4), as the HTTP/2 output-pool fix in 3.5 is. With slots off each connection keeps one heap lease and rebinds it for each request (one 32 KiB buffer per connection, today's cost); this is safe because S5a closes any connection whose lease still has writers when its request ends (review 6, B4). `RequestLoop` and slots require Crystal 1.22 or later: a compile-time check of the stdlib internals the design relies on (a macro that, inside a method of `SlotOutput` and `SlotResponse`, asserts the instance variables `@out_buffer`, `@buffer_size`, `@out_count`, `@io` and `@original_output` and the private methods `out_buffer` and `unbuffered_write` exist with the expected types) fails the build with a message naming what changed. Where they are missing (Crystal 1.20 and 1.21) stdlib's processor stays and `validate!` refuses `request_slots.enabled`. CI runs the fuzz on 1.22 and on the newest Crystal (review 5, m7; review 6, n4). A spec runs stdlib's own `HTTP::Server::RequestProcessor` spec cases against `RequestLoop` to show the two agree.

The fresh response costs its objects per request (`Response`, `Headers`, output: 336 B in the census). That is the price of S1 and is measured, not assumed.

### 3.3 Binding a slot: only while bytes are being written

`Amber::Server::SlotOutput < HTTP::Server::Response::Output` (and, for HTTP/2, `StreamOutput` gains the same behavior) holds no slot until its first counted call (`write`, `write_byte`, `flush` or `close`, see 3.1); an empty response therefore takes a slot at its `close` and returns it at once.

- **Lazy bind (review M5):** `IO::Buffered` reaches its buffer only through the private `out_buffer` method (buffered.cr:280). `SlotOutput` overrides it: with no slot bound it takes one from the pool (`try_take`), records itself (the output object) and the slot's new generation as the owner, and returns the slot's pointer. Any fiber that writes to the output may cause the bind; ownership does not depend on which one. `out_buffer` raises `IO::Error` when the output is closed or retired, so no slot can be bound to a finished output (review 2, N1). A request that is still reading its body, or a slow client trickling a body, holds no slot; nor does a request whose handler has not yet written, flushed or closed its response.
- **Retirement is permanent (review 2, N1):** once released, an output is retired for good. `SlotResponse#reset` raises on a retired response, `out_buffer` raises, and `close`/`flush` are no-ops on it. This matches `StreamResponse#release_output`, which already swaps in a permanently closed output.
- **Release:** `SlotOutput#close` calls `super` (which flushes `[0, @out_count)` into the connection IO, so those bytes now sit in the socket's or TLS layer's own buffer) and then, in an `ensure`, releases the slot. `RequestLoop` also releases on every error path, and it releases the request's original `SlotOutput`, which it holds itself, not whatever `response.output` points to: the compression pipe wraps the output, and `CompressedOutput#close` can raise before it closes the inner one (review 5, m1). HTTP/2's `StreamOutput` releases its slot in `Stream#serve`'s `ensure` on every path: a clean finish, a client RST_STREAM mid-response, an exception after headers, and a connection abort. With slots off, handing the output object back to `ResponsePool` stays a separate step, governed by 3.5 (review 2, N2).
- **No waiting, no starvation:** when the pool is empty, `out_buffer` falls back to a heap buffer and counts a `slot_miss`. The fallback is a heap-backed lease with exactly the same state word as a slot (S5, S6), so every rule below applies to it too. On HTTP/1.1 a fallback lease lives for one request and is left to the collector when it returns, so an idle connection never keeps a buffer, even after a miss (review 3, R2; review 5, m6). On HTTP/2 each stream's fallback is its own heap lease. Slots are an optimization, never an admission gate, so a client that holds slots cannot stall other requests, nothing waits without a deadline, and no lock order can deadlock. The card asked that exhaustion wait in the backlog as the connection limit does; that role stays with `server.max_connections` (which already queues in the listen backlog), because a wait at this layer was shown to let about 31 trickling HTTP/2 connections stall the server (review M5). The pool size in 3.6 is chosen so misses are rare, and every session reports them.
- **Invariants that keep writes inside the slot (review M6).** `IO::Buffered` indexes its buffer by raw pointer arithmetic bounded by `@buffer_size` (buffered.cr:161-186, 250). So `SlotOutput` enforces: `@buffer_size` is set to the slot's `buffer_bytesize` at construction and never changes (`buffer_size=` is overridden to raise in every build); `out_buffer` returns either the bound slot's pointer or this request's private heap buffer and never allocates silently in any other case; binding asserts `@out_count == 0`. With those, every pointer `IO::Buffered` forms lies in `[slot, slot + buffer_bytesize)`.

### 3.4 Safety argument: no byte of request A reaches request B, in either direction

What a request can observe: its request line, headers, body, params and parsed body (what its handler reads), and its response as sent on the wire. Each way bytes could cross:

- **S1. Nothing the app can reach is reused.** `HTTP::Request`, its `Headers`, `Context`, the route result, the controller, params, parsed bodies, and now also the response object, its `Headers` and its output, are created fresh for each request on both transports (on HTTP/2 the output's lifetime is its stream's: a `StreamOutput` of about 150 B per stream when slots are on). Strings are immutable. A handler that keeps a reference after its request holds only its own request's objects.
- **S2. Slot memory is write-only from request code.** `Response` and `StreamResponse` raise on `read`; no API returns the buffer or a view of it. The buffer is reached only by `IO::Buffered#write` (copies the app's bytes in) and `flush` (copies `[0, @out_count)` out).
- **S3. Length reset.** `flush` emits exactly `@out_count` bytes from the start of the buffer. On release the output sets `@out_count = 0`, unbinds the slot and is closed, so bytes A wrote but never flushed are dropped, never sent, and B's first flush can emit only bytes B wrote after binding.
- **S4. A kept output cannot write into another request's slot.** After release the output is retired: a new write raises `IO::Error` ("closed"), `reset` raises, and `out_buffer` raises, so not even a write that passed its open check before the release can bind a slot. A write already running when the release happens is covered by S5. This holds on HTTP/1.1 too, because the response is fresh per request (3.2).
- **S5. Writes in flight hold the slot (review M3).** A write can keep a slice of the slot across a fiber switch: a blocked socket write inside `flush`/`unbuffered_write`, or HTTP/2's `send_response` holding `remaining` while it waits for window or queue room. Each output overrides its public `write`, `write_byte` and `flush` (and `close`) to raise its own writes-in-flight count for the whole call, so that a copy into the buffer after an inner flush that suspended is covered, as are `StreamOutput`'s flush into `send_response` and its waits (review 2, N1). Release with a count above zero does not free the slot: it marks it quarantined, and the output's last write to finish returns it, through the single state word above. A write that entered before the release and has not finished copying ends with `IO::Error` (closed) at its next `out_buffer` call, which raises on a retired output (S4), so it copies nothing more; bytes it copied before the release are never flushed, because release set the output's `@out_count` to 0. `close` leaves its own writer count before it releases, so an ordinary close never quarantines its own slot. A slot is therefore never handed to B while any of A's writes can still read it.
- **S4a. A kept response cannot write to the connection directly (review 6, B2).** Some `Response` methods write to the connection without the output: `upgrade` calls `write_headers`, which has no closed check. On retirement, which happens only after the original output's `close` has finished and after the `RETIRED` exchange (so a chunked close and keep-alive work as usual, review 7, n3), `SlotResponse` (and `StreamResponse`) replaces its own `@io`, and the output's `@io`, with a `RetiredIO` that raises `IO::Error` on every write, and overrides `upgrade` and `respond_with_status` to raise when retired. So no method of a kept response can put a status line, header or cookie onto the connection after its request.
- **S4b. A kept request body cannot write to the connection (review 7, C1).** Stdlib's request body answers `Expect: 100-continue` by writing `HTTP/1.1 100 Continue` to the connection on its first read, and a `Content-Length: 0` body counts as fully read, so the connection stays open; a later read from a fiber the handler spawned would put those bytes into the next response. `RequestLoop` therefore gives the handler a `RetirableRequestBody` wrapping stdlib's body (before the connection-deadline wrapper, which then wraps it), and retires it in an `ensure` around each request, so retirement also happens on the upgrade handoff and on every early return (the 500, a bad request head, the smuggling check): later reads raise `IO::Error` and never reach stdlib's body. Only a non-nil body is wrapped. The wrapper forwards `read`, `peek`, `skip`, `skip_to_end`, `close` and `closed?`, and exposes the wrapped body (`#wrapped_body`), so the deadline handler's "WebSocket upgrade with a body" check and the compression pipe's `body_inflated_by_server?` look through it and judge the stdlib body type as today (review 8, n1). The loop drains nothing: as in stdlib, an unread body ends the connection rather than being read with no body deadline (review 8, n2). HTTP/2 bodies do not write to the connection and are not affected.
- **S5a. A late write cannot reach the next response on the wire (review 5, A1).** On HTTP/1.1 every request of a connection writes to the same socket, so a write of A still in flight after A's response ended would land in B's place. When releasing A's output leaves its lease with writers in flight, `RequestLoop` closes the connection after A's response instead of reading another request; the late writer then fails on a closed connection. The same rule holds with slots off, since the heap lease has the same word. It also covers the WebSocket upgrade: a quarantined release ends the connection instead of handing it to the upgrade handler, and any request whose output did not close cleanly (an exception from `close`) ends the connection too (review 6, n2).
- **S6. One owner.** Between bind and return a slot belongs to exactly one output object, under one generation. Every return goes through that output and presents the generation. A return with a different output or a stale generation raises `RequestSlot::WrongOwnerError`, and a second return raises `RequestSlot::AlreadyReturnedError`, in every build. Whichever fiber runs the output's code is irrelevant (review 2, N3).
- **S7. Poisoning as a tripwire (review M7).** When the pool is built with `poison_on_release` (default `false`; the specs turn it on), a slot is filled at the moment it returns to the free list (the last writer has left), not at release while writers are still in flight, with a marker pattern carrying the slot's index and generation, so a stale-tail bug surfaces as a recognizable marker in another request's bytes rather than as zeros or as plausible data. Release builds skip the fill (about 1-2 µs per 32 KiB) and rely on S3-S5.
- **S8. Guard pages** catch a bounds bug in unsafe code at the slot edge with `-Damber_slot_guards`, and at the region's ends in every build.

Assumed, and checked in the code for `ConnectionWithDeadlines`, the socket's buffered write, Beryl's `Socket#write` and Mica's `send_data`: the layers below copy or send the slice they are given before returning and keep no reference to it (review 2, n6). Outside the argument: memory the app manages itself (its own caches and globals) and the socket's and TLS layer's per-connection buffers, which this card does not change.

### 3.5 HTTP/2

Nothing about stream admission changes: there is no new refusal, and `SETTINGS_MAX_CONCURRENT_STREAMS` stays as configured. With slots on, every stream gets a **fresh** `StreamOutput` and `ResponsePool` is not used: the buffer it existed to save now comes from the slot, so pooling the small output object no longer pays for its risk. The output binds a slot lazily when it first needs a buffer and releases it in `Stream#serve`'s `ensure` on every path (3.3), with S5's count covering `send_response` and its flow-control waits. **A hazard in today's code, fixed in this change for slots off as well:** `ResponsePool` hands a finished stream's output to a new stream and `attach` reopens it, so a fiber of A's handler still waiting in `send_response` resumes and writes A's bytes into B's stream (review 3, R1; stream.cr:37-39, response_pool.cr:31-38, stream_response.cr:107-127). `Stream#serve` holds the stream's output in its own scope from the moment `run_handler` takes it, so its `ensure` releases the lease even when `run_handler` raises after taking it; as a backstop, `ServeConnection` releases the leases of every stream it still knows when the connection ends (review 5, m2). With slots off, each pooled `StreamOutput` owns a heap-backed lease with the same lease word. `ResponsePool#take` binds it (new generation) and the new `OutputHandle` records that generation; every write through a handle enters with one compare-and-set on (its generation, not released, count + 1), `OutputHandle#close` enters the same way as write and flush; `give_back` releases the lease and pools the output only when the release returns it at once (no writers); an output whose lease is quarantined is dropped to the collector, never pooled. If `take`'s bind fails because the lease is not free, it drops that output and makes a new one (review 5, m3). A writer of A's stream that passed `OutputHandle`'s own check and was preempted holds A's generation, so after B's bind its entry fails; the window between a zero check and reuse no longer exists, because no check-then-act remains (review 4, Q1). **Every waiter wakes on reset or abort (review 5, A3).** Today a stream has one wakeup channel of capacity 1, and reset or abort wakes it once, so with two fibers waiting on one stream (a handler and a writer it spawned) the second would wait forever and its lease would stay quarantined. Reset and abort now close the stream's wakeup channel; a closed channel releases every current and later receiver, each of which raises `StreamClosedError`, leaves its count, and the lease returns. Normal wakeups still send a token. `Stream#serve`'s `ensure` also closes the channel when the stream finishes normally, since `release_stream` and `forget_stream` drop a finished stream without a reset and a second waiter would otherwise never wake (review 6, B3). `wait_for_wakeup` turns `Channel::ClosedError` into `StreamClosedError`; sending a wakeup to a closed channel returns without raising, and no channel is shared between streams. A stream that is reset before `serve` runs (HEADERS and RST_STREAM in one read, or `abort_streams`) never binds, so it cannot leak a slot (review M4).  The server-wide limit on streams in flight that AC3 asked for is a separate change (section 8).

### 3.6 The setting

`server.request_slots` in `Amber::Configuration::ServerConfig`, YAML key `request_slots`, a typed `RequestSlotsConfig` following `HTTP2Config`:
- `property? enabled : Bool` (YAML key `enabled`), default chosen in section 6; starts `false`.
- `count : Int32?`: `nil` sizes the pool from the server's own limits when it starts: `max_connections` after the open file limit is applied (an HTTP/1.1 connection writes at most one response at a time) plus 1,024 for HTTP/2 streams writing at once, capped at 16,384; 2,048 when `max_connections` is 0. HTTP/2 streams share the pool and fall back to heap buffers past it; the measured sessions report misses so the sizing can be revisited. Untouched slots cost address space only.
- `buffer_bytesize : Int32`, default 32,768, 4,096 to 1,048,576, rounded up to the page size.
- `trim_interval_seconds : Float64`, default 10.0, read with `HTTP2Config::SecondsConverter` as the HTTP/2 timeouts are.
- `poison_on_release? : Bool`, default `false`; the specs turn it on.
- `validate!` checks each; `env_override.cr` adds `AMBER_SERVER_REQUEST_SLOTS_ENABLED`, `_COUNT`, `_BUFFER_BYTESIZE`, `_TRIM_INTERVAL_SECONDS`, `_POISON_ON_RELEASE`.

The server logs one line at start: slot count, buffer size, address space reserved.

## 4. Specs (built with the code)

- `request_slot_pool_spec.cr`: bind and release; last-in-first-out order; `try_take` returns nil when empty and the output falls back to a heap buffer with `slot_miss` counted; double release and wrong-owner release raise; quarantine (release with a write in flight returns the slot only when the write ends); trim releases pages of slots idle for an interval (checked through `mincore` on Linux, skipped elsewhere); sizing from settings; a guard-page probe run as a separate helper binary (`spec/support/slot_guard_probe.cr`, built by the spec) that writes one byte past a slot and must die with SIGSEGV or SIGBUS.
- `request_loop_spec.cr`: stdlib's `RequestProcessor` cases, copied from `spec/std/http/server/request_processor_spec.cr` at crystal's `1.22.3` tag (commit recorded in the file header, with the Apache-2.0 notice), since the installed toolchain ships no specs (review 2, n3) (keep-alive, `HTTP/1.0`, bad request line, oversized headers, `Content-Length` with `Transfer-Encoding`, chunked bodies, unread bodies, upgrade) against `RequestLoop`.
- `request_slot_leak_fuzz_spec.cr`, run against both a debug build and a `--release` build of the spec binary, with poisoning off in the release run:
  - Pools of 1 and 2 slots, so every request reuses a slot.
  - Request A carries a random 32-byte secret in its target, query, a header and its body; its handler echoes the secret into a response of random length (1 byte to 3 x the buffer), sometimes raising mid-write so bytes stay unflushed. Request B, shorter, follows, carrying its own secret.
  - Pairs run on the same connection and on separate concurrent connections, in random order, over HTTP/1.1 and over HTTP/2 (streams of one connection and of separate connections).
  - Assert both directions: no 8-byte window of A's secret appears in anything B's handler saw or in B's response bytes on the wire, and none of B's in A's; no poison marker appears in any response.
  - Kept response: A's handler keeps its response; a fiber writes to it after B has bound the slot; the write raises and B's bytes are unchanged.
  - Suspended writer: the connection IO blocks a write of A, made by a fiber A's handler spawned, mid-flush (a gate channel) while A's handler returns. The server closes the connection after A's response (S5a); the resumed write fails; B, on a new connection, sees none of A's bytes.
  - From review 7 (C1): a `Content-Length: 0` request with `Expect: 100-continue` whose body a spawned fiber reads after the request ends; the read raises and the next response's bytes on the wire are unchanged.
  - From review 6: a call racing release on an output with no lease, on 4 threads, including a write larger than the buffer (B1); a kept response's `upgrade` and `respond_with_status` after retirement raise and put nothing on the wire (B2); a second fiber waiting on an HTTP/2 stream that finishes normally wakes and its lease returns (B3); with slots off, allocation per request stays within 512 B of v2-dev in an in-process check (B4).
  - From review 5: a pause injected between a lease's bind and the binder's first copy, with a release racing it on 4 threads (A2); two fibers waiting on one HTTP/2 stream when it is reset, both wake and the lease returns (A3); a compression-wrapped response whose `close` raises still returns its slot (m1); `run_handler` raising after `take` (m2).
  - The HTTP/1.1 fuzz reads every response by its framing (Content-Length or chunked) and counts any framing error as a failure (review 5, m7). CI also runs the fuzz on the lowest Crystal version that has `RequestLoop` (1.22).
  - Leak paths from review 2 (n4): RST_STREAM mid-response, an exception after headers, a connection abort with streams writing, a writer whose inner flush suspends and then copies, a spawned fiber that writes first and so binds the slot, and `reset` called on a kept response.
  - From review 4 (Q1): slots off, 4 threads, a pause injected between `OutputHandle`'s check and the writer's entry while the stream finishes and a new stream takes the pooled output; the late write raises and the new stream's bytes are unchanged.
  - From review 3 (m4): an HTTP/2 writer held by a zero flow-control window while a new stream starts on the same connection; an HTTP/1.1 pair with the pool exhausted (fallback leases) and A's writer suspended, where the connection closes after A (S5a) and B arrives on a new connection; the whole fuzz once more with the default execution context resized to 4 threads.
  - After every run all slots are back in the pool and none is quarantined; every fallback lease and every output has a writer count of zero.
  - 1,000,000 pairs over HTTP/1.1 and 100,000 over HTTP/2 when `AMBER_SLOT_FUZZ_PAIRS` is set (the evidence run, on a mini through `cluster-pool`); CI runs 10,000. The seed is printed and replayable.
- The full suite passes with `request_slots.enabled` on and off.

## 5. What is measured (card step 4)

Round 28 harness, `$4` droplet (`s-1vcpu-512mb-10gb`), three pairs, same droplets, three D-new builds taking turns run by run: v2-dev before this change, this change with slots off (the safety fixes alone), and this change with slots on (the setting by environment override). Cells: T1 P0 and P1 at C16 and C256; T2 P1 S10 at C16 and C256; idle memory per connection at 1,000 held, read after one trim interval. Columns: CPU per request, allocation per request, collections per second, p99, peak and steady RssAnon, slot misses.

Expected, from the code: allocation per request about 336 B higher on HTTP/1.1 (the fresh response) and up to 32 KiB lower per connection in the collector's heap; every response, empty ones included, takes and returns a slot once (a lock and two compare-and-sets, measured as part of CPU per request); on HTTP/2 about 150 B higher per request (a fresh `StreamOutput` per stream instead of a pooled one) and no 32 KiB buffer per stream in the collector's heap. Idle memory: about 32 KiB less RssAnon per idle HTTP/1.1 connection once the trim has run, since the idle connection holds no output buffer. CPU per request: within a few percent either way; the collector's heap no longer grows for buffers, which moves its pacing (AC9 found pacing matters), so this is measured, not assumed. The census's P1 figure (8,728 B) sits 1,217 B under the droplet's 9,945 B; the measurement uses the droplet's own `GC.stats`, not the census.

## 6. Choosing the default

`enabled` defaults to `true` if, on the same droplets, CPU per request is no more than 2% worse on every cell, idle memory per connection is lower, and peak memory at C256 is no higher; otherwise it stays `false` and RESULTS.md names the cell that kept it off. Generated apps (amber_cli) follow the default.

## 7. Paper trail (PLAN section 10)

environment.json per run, raw outputs, the harness at a commit, RESULTS.md with predictions against results, an independent review of this design (0 MAJOR before the build merges) and of the PR, droplet create/destroy log lines, a decision_log line.

## 8. Follow-ups, not in AC12

A server-wide limit on HTTP/2 streams in flight with `REFUSED_STREAM` (AC3 collapse), as its own change with its own accounting for streams reset before they are served. Server-internal per-request allocations, fixed where they are: `Headers#cast` arrays and `keep_alive?` lowercasing (188 B on every request), the schema `Definition` built twice per request (368 B), `LegacyResult` and `Validator::Context` per validator (1,440 B), MIME parsing in the charset check (141 B), JSON lexer scratch (1,183 B; a per-slot lexer would need a stdlib lexer that can restart on a new string). The socket's and TLS layer's own per-connection buffers. The HTTP/2 connection's 64 KiB read buffer (AC3).
## 9. Design review 1 and what changed

| Finding | Change |
|---|---|
| M1 stdlib reuses one Response per connection | 3.2: Amber's own `RequestLoop` gives every request a fresh response, retired at its end; S1 and S4 now hold on HTTP/1.1 |
| M2 Amber does not own the HTTP/1.1 loop | 3.2: the loop is vendored from stdlib 1.22 with every rule listed and stdlib's cases run against it; used with slots on and off (revision 6) |
| M3 a write in flight keeps a slice across a fiber switch | S5: writes-in-flight count and quarantine |
| M4 HTTP/2 slots leak for streams reset before `serve` | 3.5: binding is lazy, in the stream fiber; no slot is taken at `RequestReceived`; no `reset_stream` from `apply` |
| M5 starvation and unbounded waits | 3.3: lazy bind at first write, no waiting, heap fallback with `slot_miss` counted |
| M6 raw pointer arithmetic and silent lazy allocation | 3.3 invariants: fixed `@buffer_size`, `buffer_size=` raises, `out_buffer` never allocates silently, bind asserts `@out_count == 0` |
| M7 specs would not catch a leak | 4: poison markers instead of zeros, release-build run, both directions, separate connections, kept response, suspended writer, slot accounting |
| M8 memory gain would not reach RssAnon | 3.1: last-in-first-out free stack and a trim fiber with `MADV_DONTNEED`/`MADV_FREE`; idle cell read after a trim |
| m1 owner check against HTTP/2 flow | S6: owner is the binding fiber, checks in every build |
| m2 refusal rate and waiting in the stream fiber | no refusal in this card; the stream limit moves to section 8 |
| m3 HTTP/2 allocation drop overstated; census against droplet gap | 5 states both |
| m4 which deadline covers the slot wait | no wait remains |
| m5 config details | 3.6: `property? enabled`, effective stream limit no longer used in sizing, env overrides, `validate!`, cap under `vm.max_map_count` |
| m6 platform details | 3.1: Amber's own `MAP_NORESERVE` binding, `MAP_ANON`, pool built in `start` per process; 4: guard probe as a helper binary |
| m7 socket buffers | 2: stated |

## 10. Design review 2 and what changed

| Finding | Change |
|---|---|
| N1 a slot can bind to a closed output (write past its open check; `reset` reopens) | 3.3 retirement is permanent; `out_buffer` raises on a closed or retired output; S4; S5 counts whole `write`, `write_byte`, `flush`, `close` |
| N2 HTTP/2 reset streams never release | 3.3 and 3.5: the slot is released in `Stream#serve`'s `ensure` on every path, separately from returning the output to `ResponsePool` |
| N3 ownership by fiber breaks lazy binding and quarantine | S6: owner is the output object plus generation, checked in every build |
| n1 threads | 3.1: pool `Mutex`, `Atomic` slot state, trim under the lock |
| n2 heap fallback per request; sizing ignores HTTP/2 | 3.3: per-connection fallback on HTTP/1.1, `ResponsePool` buffer on HTTP/2; 3.6 adds 1,024 slots for HTTP/2 |
| n3 stdlib spec cases not installed | 4: copied from the 1.22.3 tag with the notice and commit |
| n4 fuzz misses the N1-N3 paths | 4: each path added |
| n5 trim details | 3.1: range, macOS best effort, trim off while poisoning |
| n6 layers below keep no slice | 3.4: stated as an assumption, with the places checked |

## 11. Design review 3 and what changed

| Finding | Change |
|---|---|
| R1 a pooled HTTP/2 output is reopened while A's writer waits | 3.5: fresh `StreamOutput` per stream with slots on; with slots off, pooled outputs carry a lease (revision 5) |
| R2 the fallback buffer has no quarantine | 3.3: the fallback is a lease with the same state word, one per request with slots on (revision 6) |
| R3 count and flag race across threads | 3.1: one `Atomic(UInt64)` lease word by compare-and-set; fuzz under 4 threads |
| m1 trim holds the lock across `madvise` | 3.1: pop, advise outside the lock, push to the bottom; `MADV_FREE_REUSABLE` declared |
| m2 S4/S5 wording and `close` ordering | S5 rewritten |
| m3 per-stream output lifetime and cost | S1 and section 5 |
| m4 three fuzz cases and end-of-run checks | section 4 |

## 12. Design review 4 and what changed

| Finding | Change |
|---|---|
| Q1 slots-off `ResponsePool`: check-then-enter window on more than one thread | 3.5: pooled outputs own a lease; `take` binds a new generation recorded by the handle; entry is one compare-and-set; spec on 4 threads with an injected pause |
| q1 lease word transitions and wraparound | 3.1: table, 48-bit generation, 15-bit count, per-output retired flag checked first |
| q2 stale sentences | 3.1 slot fields, 3.2 setting-off claim, 3.3 and 3.5 `ResponsePool` text |
| q3 S4 against S5 | S5: a write in progress ends with `IO::Error` at its next `out_buffer` |

## 13. Design review 5 (fresh reviewer) and what changed

| Finding | Change |
|---|---|
| A1 an HTTP/1.1 late write lands in the next response on the wire | S5a: a quarantined release closes the connection; the spec now expects that |
| A2 a write that starts before any lease is bound is uncounted | 3.1: entry binds with the binder counted, lease installed by compare-and-set, each call leaves the lease it entered; spec with an injected pause |
| A3 a second waiter on a reset HTTP/2 stream never wakes | 3.5: reset and abort close the wakeup channel, waking every waiter; spec |
| A4 per-slot guard pages exhaust `vm.max_map_count` with fiber stacks | 3.1: release builds guard only the region's ends; per-slot guards in debug and spec builds |
| m1 compression wraps the output | 3.3: `RequestLoop` releases the original output it holds |
| m2 `serve` loses the output if `run_handler` raises | 3.5: output held in `serve`'s scope; connection-end backstop |
| m3 pooled-output close, quarantined give-back, failed bind | 3.5 |
| m4 HTTP/1.1 safety fix tied to the setting | 3.2: `RequestLoop` runs either way; three builds measured |
| m5 poison timing, default, seconds converter | S7 and 3.6 |
| m6 fallback kept per connection | 3.3: per request on HTTP/1.1 |
| m7 Crystal 1.20-1.21; fuzz framing | 3.2 version check; section 4 framing and CI version |

## 14. Design review 6 and what changed

| Finding | Change |
|---|---|
| B1 a counted bind races release; large writes bypass the buffer | 3.1: `RETIRED` marker by atomic exchange; install by compare-and-set from none; every counted call enters first |
| B2 a kept response's `upgrade` writes headers to the connection | S4a: `RetiredIO` replaces the response's and output's `@io`; `upgrade` and `respond_with_status` raise when retired |
| B3 a second waiter on a normally finished HTTP/2 stream | 3.5: `serve` closes the wakeup channel on every finish |
| B4 slots off allocates 32 KiB per request | 3.2: one heap lease per connection, rebound per request |
| n1 table rows | 3.1 table |
| n2 upgrade handoff and unclean close | S5a |
| n3 guards in every non-release build | `-Damber_slot_guards`, count capped at 1,024 there |
| n4 version check | compile-time check of the internals, CI on 1.22 and newest |
| n5 stale text | sections 3.1, 9, 11 |

## 15. Design review 7 and what changed

| Finding | Change |
|---|---|
| C1 a kept request body writes `100 Continue` to the connection | S4b: `RetirableRequestBody` retired at the end of every request; fuzz case |
| n1 stale keep-alive pair expectation | section 4 |
| n2 every response takes a slot | 3.3 wording; section 5 cost |
| n3 when `RetiredIO` goes in | S4a: after the original close and the `RETIRED` exchange |

## 16. Design review 8: 0 MAJOR; the minors folded in

| Finding | Change |
|---|---|
| n1 the wrapper hides the body type from two checks | S4b: wrap only non-nil bodies, forwarded methods listed, `#wrapped_body` for both checks |
| n2 no drain exists in stdlib | S4b: the loop drains nothing |
| n3 retire on every path | S4b: `ensure` around each request |
