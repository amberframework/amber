# AC10: memory per TLS connection on the smallest droplet

Card AC10 of the week relay (plans/week-relay-2026-11-28/chunks/AC10.md). Target
`s-1vcpu-512mb-10gb` (512 MB, 1 vCPU, nyc1), Amber V2 `schema_contract_http_server` on
crystal-alpha D-new, TLS 1.3 on Beryl. "Before" is Beryl main at 7ae0e3b (what 0.2.7 would
have been without this card); "after" is Beryl 86afed0, the reviewed code of
amberframework/beryl#61, released in Beryl **0.2.7** (3565fd8).

## Results

| Measure (3 pairs, nyc1) | Before | After | Change |
|---|---:|---:|---:|
| Process memory per idle TLS connection, at 1,000 held | 67,001 B | 39,936 B | -40% |
| Same, plain HTTP (T0) for comparison | 44,575 B | | |
| TLS cost over plain HTTP per idle connection | +22,426 B | -4,639 B | |
| Fiber stack resident per idle connection | 40,321 B | 12,878 B | -68% |
| Largest count held for 5 minutes (3 of 3 pairs) | 3,750 | 6,000 | 1.6x |
| First count lost (3 of 3 pairs) | 4,000 | 6,500 | |
| Server TCP segments in a handshake's first flight | 3 to 7 | 1 | |
| Requests/s, P0 at 16 connections (median of 9 runs) | 26,131 | 26,396 | none measurable |
| p99 latency, same cell | 3.40 ms | 3.47 ms | none measurable |
| CPU per full TLS handshake | 556.8 µs | 548.0 µs | none measurable |

Process memory is the change in `smaps_rollup` Anonymous between level 0 and 1,000 held
connections, divided by 1,000, averaged over the three pairs (pair figures are within 0.5% of
each other: before 67,052 / 67,084 / 66,867; after 39,969 / 40,018 / 39,821; plain 44,462 /
44,675 / 44,589).

A TLS connection on 0.2.7 now costs less than a plain HTTP one: Beryl's socket holds no
`IO::Buffered` buffers, while each plain connection's socket keeps its touched buffer pages.

## Where every byte goes (the heap profile)

The census (`benchmarks/memory_census.cr`, built with `-Dbenchmark_memory_census`, taken on
SIGUSR2 after two full collections) enumerates every reachable object in the Boehm heap by
Crystal type, measures each live fiber's stack and each `IO::Buffered` buffer with `mincore`,
and reads `mallinfo2` and `smaps_rollup`. `harness/ac10_account.rb` turns the census at level 0
and at 1,000 held into per-connection rows that sum to the process's anonymous memory.
Pair 2, bytes per idle connection:

| Row | Plain | TLS before | TLS after | Before - plain | After - plain |
|---|---:|---:|---:|---:|---:|
| Fiber stacks, resident (connection fibers) | 10,473 | 40,321 | 12,878 | 29,848 | 2,404 |
| Fiber stacks, pooled | -25 | -29 | -4 | -4 | 20 |
| IO::Buffered buffers (sockets, responses), resident pages | 13,509 | 5,325 | 5,231 | -8,184 | -8,278 |
| Untyped blocks up to 16 KiB (byte buffers, arrays, closures) | 888 | 5,944 | 5,596 | 5,055 | 4,707 |
| Beryl objects | 0 | 1,011 | 1,148 | 1,011 | 1,148 |
| HTTP server objects | 687 | 910 | 910 | 223 | 223 |
| Socket objects | 315 | 315 | 315 | 0 | 0 |
| Fibers, channels, timers | 176 | 340 | 193 | 164 | 18 |
| Other typed objects | 3 | 179 | 151 | 177 | 148 |
| Untyped blocks over 16 KiB, other than IO buffers | 179 | 213 | 180 | 34 | 1 |
| Remainder: collector pages resident with no reachable object, less untouched pages of live blocks | 18,470 | 12,556 | 13,420 | -5,914 | -5,050 |
| **Process anonymous memory** | **44,675** | **67,084** | **40,018** | **22,409** | **-4,657** |

glibc malloc in use did not change with the connection count (0 B per connection). The
remainder is the one row computed as a difference rather than read directly; it is what the
collector keeps resident after a full collection (freed garbage on pages it has not returned),
less the untouched pages of reachable blocks. All three pairs' tables are in
`ac10-202612041503/account-pair{1,2,3}.md` and `.json`.

What the profile showed, and what each Beryl change answers:

1. **The handshake's stack stayed resident: +29,848 B of the +22,409 B TLS cost.** Key
   exchange and signing reach about 30 KB deep. A Crystal fiber's stack pages stay resident
   while the fiber lives, so every idle connection kept them; and `Fiber::StackPool` hands a
   finished fiber's stack, touched pages and all, to the next fiber. Beryl 0.2.7 runs the
   handshake in a fiber of its own and, before it ends, gives the stack pages below its frame
   back to the kernel (`madvise(MADV_DONTNEED)`, Linux). The connection's own stack fell to
   12,878 B, 2,404 B above a plain connection's.
2. **Handshake-sized buffers outlived the handshake.** After it, a connection now releases
   the gathered-flight and read-ahead buffers; the next record sizes them again. The Beryl
   rows moved little (1,011 to 1,148 B) and the small untyped blocks fell 348 B: at 1,000
   idle connections most of these buffers were already small.
3. **Shared state:** Beryl's own objects total about 1.1 KB per connection, so sharing
   more of them has little left to win; this card changed nothing there.

## One write per handshake flight (packet capture)

Crystal sockets are `sync = true`, so each `write` in Beryl's record layer was its own
syscall and, with TCP_NODELAY, its own segment: the 5-byte ServerHello record header went out
alone. Beryl 0.2.7 gathers records and sends a flight at `flush`. The spec
"writes each flight, and each flushed reply, to the socket in one write" counts server writes
for a full handshake and one exchange: 9 before, 3 after.

On the droplets, `harness/ac10_flight_segments.rb` counts the server's payload segments
between the ClientHello and the client's next data, per connection seen from its SYN, in the
handshake captures (`flight_segments.txt`):

| Capture | Before: segments (connections) | After: segments (connections) | Flight bytes |
|---|---|---|---:|
| `openssl s_time` full handshakes (X25519) | 7 (7), 6 (1), 5 (1), 4 (2), 0 (1) | 1 (61) | 745 |
| `oha` new connections (X25519MLKEM768) | 5 (14), 3 (6), 0 (1) | 1 (29), 2 (1) | 1,313 |

70 of 71 "after" flights left in one segment. The one 2-segment flight is in pair 2's oha
capture, consistent with the 1,313-byte flight crossing a send-buffer boundary; it is not
investigated further. The "0" rows are connections whose flight started before the capture.
The archived captures are listed in `pcap_manifest.sha256`; the samples are in the vault
evidence folder, gzipped.

## Holding connections for 5 minutes

Each hold cell opens connections in batches of 250 (handshake plus one GET, then idle) up to
the count, then keeps them for 300 s while `hold.tsv` records the server's pid, RSS,
MemAvailable and established count every 10 s. A count "survives" when the same server
process holds every connection for the full 300 s.

| Build | Count | Pair 1 | Pair 2 | Pair 3 |
|---|---:|---|---|---|
| Before | 3,750 | held 308 s | held 301 s | held 301 s |
| Before | 4,000 | lost (OOM kill) | lost (OOM kill) | lost (OOM kill) |
| Before | 4,250 | lost (OOM kill) | lost (OOM kill, 1 s) | lost (OOM kill) |
| After | 5,500 | held 307 s | held 311 s | held 310 s |
| After | 6,000 | held 308 s | held 301 s | held 310 s |
| After | 6,500 | lost (292 s) | lost (111 s) | lost (312 s) |

Every loss was the kernel's OOM killer ending the server (journal in each cell's
`hold-journal.txt`); two "before" cells lost the server between batches, so their snapshot
step failed instead of the hold (`ERROR.txt`). Lowest MemAvailable during a surviving hold:
about 41 MB before at 3,750, 50 to 57 MB after at 6,000.

## Throughput and latency

`summary_table.md`: P0 at 16 connections, 9 runs per build kept of 9. Median 26,131 req/s
before and 26,396 after (ranges overlap widely: 20,359-46,694 and 15,359-45,423), p50 0.458 /
0.445 ms, p99 3.40 / 3.47 ms, CPU 27.2 / 26.4 µs per request, full-handshake CPU 556.8 /
548.0 µs, peak RSS 17.9 / 17.1 MiB. The handshake fiber and the gathering cost no measurable
throughput.

## Sessions, droplets and cost

| Session | Droplets (all nyc1) | Hours | Cost | Outcome |
|---|---|---|---:|---|
| ac10-202612041316 | 1 target s-1vcpu-512mb-10gb, 1 loadgen s-8vcpu-16gb-intel, calibration s-4vcpu-8gb-intel | short (see cost) | $0.0991 | T1 cells failed: the holder's default group list was refused by Ubuntu's OpenSSL 3.0; fixed with `holder_groups` |
| ac10-202612041345 | none created | 0 | $0.0006 | account droplet limit (25) reached by other cards |
| ac10-202612041347 | same as 1316 | short (see cost) | $0.0788 | profile (census) |
| ac10-202612041411 | same as 1316 | short (see cost) | $0.0712 | profile with Beryl 8361806 |
| ac10-202612041503 (final) | 3 targets s-1vcpu-512mb-10gb, 3 loadgens s-8vcpu-16gb-intel (15:04 to 16:24, 1.3 h each), calibration s-4vcpu-8gb-intel (0.2 h) | 8.2 droplet-hours | $0.7078 | this page |
| **Total** | | | **$0.9575** | |

Each session destroyed its droplets and checked with doctl; the final session's proof is
`ac10-202612041503/cleanup/doctl-after.txt` (no droplets tagged
`amber-capacity-ac10-202612041503`, no owned VPCs, 16:24:13 UTC).

## What shipped

- amberframework/beryl#61, merged at 63c0e46; independent review in four rounds, last MAJOR
  0, MINOR 4; CI run 47361413144 green (specs, Crystal 1.19 floor, AArch64, constant-time,
  differentials, certificates, TLS fuzzer, interop, BoGo, tlsfuzzer).
- Beryl **0.2.7** (#63): commit 3565fd846813207c88eeab875100689f99dc8b03, tag object
  a3e3ce617d0ae0ccc497823b8081a1f4d8f152c6, tarball sha256
  c0e55c5235f3ac48be256eb362d46cd7f4704aa9a02b5c082aff6427e09966c0 (built twice, downloaded
  copy matched). CI run 47366010596: the constant-time job's first attempt failed one dudect
  example (P-256 generator multiplication) on a CHANGELOG-only commit; the same code had
  passed in run 47361413144, and the rerun passed.
- Version moves: amberframework/amber#1512, amberframework/asset_pipeline#104,
  crimson-knight/grant#179, and crimson-knight/crystal-mysql#9 (merged; Grant's development
  MySQL driver pinned Beryl 0.2.6).

## Open items

- Idle buffers can grow back: a connection that receives one more record after the
  handshake sizes its buffers again and keeps them until the next handshake-free idle point
  (Beryl review, round 4).
- Callbacks run in the handshake fiber (SNI, certificate verification) see an empty
  `Log.context`.
- No spec yet for the handshake-deadline race (a handshake finishing as its deadline fires)
  or for `update_keys` refusing after a failure.
- `FiberStackPages` is Linux only; macOS keeps the touched stack pages.
- crystal-mysql's CI installs with stock shards, which ignores lock checksums.

## Files

- `ac10-202612041503/`: the final session (cells, census lines, hold logs, summary, account
  tables, flight counts, cleanup proof); the four earlier sessions beside it.
- `harness/memory_census` hooks: `benchmarks/memory_census.cr`,
  `benchmarks/schema_contract_http_server.cr` (`--memory-census=PATH`).
- `harness/ac10_account.rb`, `harness/ac10_flight_segments.rb`,
  `harness/ac10_census_diff.rb`, `harness/ac10_local_profile.rb`,
  `harness/ac10_local_holder.cr`, `harness/cells/make_ac10_cells.rb`.
- Vault evidence: `agent_resources/reports/amber-capacity-2026-12-03/AC10/` (this page,
  the sessions, the reviews, the gzipped packet samples).
