# AC12: request slots on the $4 droplet, before and after

Card AC12 of the Amber capacity program (vault `plans/week-relay-2026-11-28/chunks/AC12.md`, `plans/amber-capacity-2026-12-03/PLAN.md`; design `DESIGN.md` in this folder). Measured 2026-12-05 on DigitalOcean nyc1, target `s-1vcpu-512mb-10gb`.

## Summary

- **Default: `request_slots.enabled` stays `false`.** DESIGN section 6 turns it on only if CPU per request is no more than 2% worse on every cell, idle memory per connection is lower, and peak memory at C256 is no higher.
  - Memory: both memory conditions are met, by a wide margin.
  - CPU: two HTTP/1.1 cells miss. **T1 P0 C256 reads 1.036** (on/off, median of the three pairs) and **T1 P1 C256 reads 1.029**.
  - HTTP/2: both HTTP/2 cells also read about 2.0, but that comes from a defect in the measured commit (below), not from the slot design. They are not used in the decision.
- **Memory with slots on (against slots off):**
  - Idle: an idle HTTP/1.1-over-TLS connection holds 59,662 B of RssAnon instead of 85,271 B, which is 25.0 KiB less. The three pairs agree within 400 B.
  - Peak at 256 connections: peak RssAnon is 33.0 MiB instead of 43.6 MiB (P0) and 35.1 MiB instead of 44.1 MiB (P1). That is 20-24% lower, about 35-41 KiB per connection.
- **Why CPU is worse at 256 connections: the collector runs more often.** With the 32 KiB output buffers out of the collector's heap, the heap stays smaller, and Boehm collects after allocating a fraction of the heap it has.
  - Collections per second rise from 6.1 to 15.8 (P0) and from 10.5 to 19.7 (P1).
  - The collector's share of the T1 P1 C256 profiles goes 14.5% (base), 18.9% (off), 25.7% (on).
  - At 16 connections the heap is small for every build. There, slots on collects less often and costs nothing: on/off is 0.993 (P0) and 1.004 (P1).
  - This is the pacing effect AC9 found. A fixed starting heap (`server.gc_initial_heap_mib`, AC6) should remove it, and is the follow-up to measure.
- **HTTP/2 with slots on is broken at 1f012a5f9.** Every stream ends with `ERROR amber.http2: HTTP/2 stream N: the response could not end ... Closed stream (IO::Error)`, raised from `RequestSlotCountedOutput#enter`.
  - Scale: journald kept about 110,000 of these lines per pair and suppressed 12-16 million.
  - Effect: the exception, its backtrace and the log line double CPU per request (on/off 2.04 and 2.01) and cut req/s from about 22,900 to 6,100.
  - Responses still reach the client as 200s, so no run was excluded.
  - The 66d1beea1 smoke logged none of these (on/off 1.105 there).
  - HTTP/1.1 cells logged no errors at all.
  - It has to be fixed, and T2 re-measured, before HTTP/2 slots can be judged (section "The HTTP/2 defect").
- **The safety fixes alone (`off`) cost HTTP/1.1 3.3-9.2% CPU per request against v2-dev, and save HTTP/2 3.3-6.6%.**
  - Allocation: `off` allocates 496-582 B more per HTTP/1.1 request than `base`. The design predicted 336 B.
  - Idle memory: unchanged (85.3 KB against 84.9 KB).
  - These fixes ship whatever the setting is.

## Builds and sessions

| Session | What | Builds | Runs kept | Cost |
|---|---|---|---:|---:|
| `ac12-202612050357` | T1 P0 at C16 and C256 | base `df7850f71`, off/on `1f012a5f9` | 90 / 90 | $0.39 |
| `ac12-202612050400` | T1 P1 at C16 and C256, profiles at C256 | same | 90 / 90 | $0.51 |
| `ac12-202612050356` | T2 P1 S10 at C16 and C256, profiles at C256; idle at 1,000 | same | 90 / 90, 9 idle readings | $0.60 |
| `ac12-202612050337` | **preliminary** smoke: one pair, one 10 s run per cell, T1 P1 C16, T2 P1 C16 S10, idle | base `df7850f71`, off/on `66d1beea1` | 6 / 6, 3 idle readings | $0.08 |

The three measured sessions ran at the same time (`--alongside`), each on its own three target-and-load pairs, with the harness at commit `66b30cc71`. Every measured session took under 1.1 hours of wall time.

## How it was measured

- **Machines.** Round 28 harness, DigitalOcean nyc1. Each session has three target-and-load pairs in a private VPC:
  - target: `s-1vcpu-512mb-10gb` ($4 a month);
  - load generator: `s-8vcpu-16gb-intel`;
  - calibration: one 4-vCPU droplet, destroyed before the measured runs.
- **Builds.** Three builds take turns run by run on each pair.
  - All three are D-new: crystal-alpha 1.22.3-incremental-8_2, built with `--release --mcpu=x86-64-v2 -Dbenchmark_diagnostics -Dbenchmark_tls_beryl`.
  - All three use Beryl main 7ae0e3b: TLS 1.3, X25519MLKEM768 offered first (`tools.lock.json` `benchmark_shards.dnew-beryl-7ae0e3b`, installed with `minecart install --frozen`, so every sha256-v2 checksum is checked).
  - Every server runs with `--http2`, so HTTP/1.1 goes through `Amber::HTTP2::DualProtocolServer` as an app's does.
  - `base`: amberframework/amber v2-dev at `df7850f71`, before AC12, with its own benchmark server.
  - `off`: `perf/ac12-request-slots` at `1f012a5f9`, run with `AMBER_SERVER_REQUEST_SLOTS_ENABLED=false`. These are the safety fixes alone: Amber's own HTTP/1.1 request loop with a fresh, retired response per request, the HTTP/2 output lease, and the per-output call lock.
  - `on`: the same binary with `AMBER_SERVER_REQUEST_SLOTS_ENABLED=true`. That gives 2,048 slots of 32 KiB, the default when `max_connections` is 0: 64 MiB of address space reserved.
  - Each build's cells carry its name (`env_tag`). Each server start logs the setting it runs (`Request slots: off ...` or `Request slots: 2048 slots of 32768 bytes ...`, in `pairs/pair<k>/target-service-journal.txt[.gz]`).
- **Runs.**
  - Every server start gets a 15-second warmup.
  - Then five 30-second measured runs per cell and pair. The three builds of a cell sit side by side in the cell list, and the list rotates one place per run, so each build goes first in turn.
  - Each T1 run is followed by a 5-second keep-alive-off run (`handshake/`). The full-handshake runs are off for this card (`full_handshake_runs: false`).
  - Profiles run after the measured runs, on the C256 P1 cells: `perf record -g` for 20 s, on frame-pointer builds.
- **Columns.**
  - CPU per request: from `/proc/<pid>/stat`, over completed requests.
  - Allocation per request: from `GC.stats` total_bytes.
  - Collections per second: `GC.prof_stats` gc_no over the measured window.
  - p99: from oha (T1) or h2load (T2).
  - Peak and steady RssAnon: from `smaps_rollup` each second. Steady is the median after the first 5 s.
  - Slot misses: the server's own counter, the 8th column of its collector line. `base` has none.
- **Idle cell.**
  - Start: a fresh server, warmed with 15 s of P0 at 16 connections, then left alone for 25 s. That is past two trim intervals, so the slots the warmup touched are trimmed before the level-0 reading.
  - Load: the holder opens 1,000 keep-alive HTTP/1.1-over-TLS connections in batches of 250. Each completes its handshake and one GET, then idles.
  - Reading: the target is read 35 s after the level is reached. The trim runs every 10 s and releases a slot not taken since the previous trim, so 20 s is the longest a free slot can stay resident.
  - Per-connection bytes are (value at 1,000 - value at 0) / 1,000.
- **Statistics.** For each cell and build: the median over all 15 kept runs.
  - CPU ratios: per pair, the median of each build's five runs, then the ratio. They are summarized by the median of the three pairs, and also by the median of run n against run n on the same pair ("run by run"), since the builds alternate.
  - `table.rb` computes everything below from the sessions' `summary.json` (`table.md`, `table.json`).

## The before/after table

### Ratios of CPU per request (median of the three pairs' medians; run-by-run median in parentheses)

| Cell | off/base, per pair | off/base | on/base, per pair | on/base | on/off, per pair | on/off |
|---|---|---:|---|---:|---|---:|
| T1 P0 C16 | 1.073, 1.081, 1.064 | 1.073 (1.065) | 1.02, 1.073, 1.065 | 1.065 (1.049) | 0.95, 0.993, 1.002 | **0.993** (0.988) |
| T1 P0 C256 | 1.062, 1.056, 1.03 | 1.056 (1.051) | 1.1, 1.077, 1.074 | 1.077 (1.085) | 1.036, 1.02, 1.043 | **1.036** (1.036) |
| T1 P1 C16 | 1.032, 1.045, 1.033 | 1.033 (1.035) | 1.053, 1.042, 1.037 | 1.042 (1.038) | 1.021, 0.997, 1.004 | **1.004** (1.005) |
| T1 P1 C256 | 1.109, 1.092, 0.99 | 1.092 (1.05) | 1.141, 1.097, 1.063 | 1.097 (1.1) | 1.029, 1.004, 1.074 | **1.029** (1.031) |
| T2 P1 C16 S10 | 0.934, 0.912, 0.973 | 0.934 (0.947) | 1.97, 1.742, 1.989 | 1.97 (1.872) | 2.11, 1.91, 2.044 | **2.044** (1.997), defect |
| T2 P1 C256 S10 | 0.967, 0.926, 0.974 | 0.967 (0.959) | 1.997, 1.708, 1.953 | 1.953 (1.943) | 2.065, 1.844, 2.005 | **2.005** (1.985), defect |

### Medians over every kept run, base / off / on

| Cell | Kept runs | req/s | CPU µs/req | Alloc B/req | Collections/s | p99 ms | Peak RssAnon KiB | Steady RssAnon KiB | Slot misses per run |
|---|---|---|---|---|---|---|---|---|---|
| T1 P0 C16 | 15 / 15 / 15 | 40,009 / 37,529 / 37,888 | 23.01 / 24.48 / 24.51 | 1,491 / 1,987 / 1,986 | 20.06 / 25.97 / 19.29 | 1.54 / 2.06 / 1.55 | 10,288 / 10,516 / 10,888 | 9,808 / 10,136 / 10,588 | n/a / 0 / 0 |
| T1 P0 C256 | 15 / 15 / 15 | 36,099 / 36,705 / 35,500 | 24.85 / 25.85 / 26.66 | 1,516 / 2,012 / 2,005 | 3.29 / 6.06 / 15.83 | 15.3 / 15.29 / 15.37 | 46,436 / 43,636 / 33,024 | 43,700 / 36,498 / 26,464 | n/a / 0 / 0 |
| T1 P1 C16 | 15 / 15 / 15 | 16,222 / 16,033 / 15,349 | 55.78 / 58.31 / 58.12 | 9,942 / 10,518 / 10,518 | 45.84 / 48.19 / 37.45 | 3.36 / 3.41 / 3.58 | 10,520 / 10,196 / 10,880 | 10,392 / 9,816 / 10,588 | n/a / 0 / 0 |
| T1 P1 C256 | 15 / 15 / 15 | 15,137 / 13,872 / 13,884 | 62.75 / 68.53 / 69.07 | 10,003 / 10,585 / 10,566 | 8.22 / 10.53 / 19.66 | 35.11 / 41.33 / 42.59 | 48,740 / 44,104 / 35,092 | 44,060 / 37,396 / 31,440 | n/a / 0 / 0 |
| T2 P1 C16 S10 | 15 / 15 / 15 | 22,247 / 22,910 / 6,109 | 43.56 / 42.38 / 86.63 | 14,092 / 14,153 / 15,155 | 86.77 / 47.24 / 13.6 | 15.89 / 14.17 / 51.53 | 19,636 / 23,372 / 23,952 | 19,046 / 23,036 / 23,724 | n/a / 0 / 0 |
| T2 P1 C256 S10 | 15 / 15 / 15 | 18,669 / 19,065 / 5,363 | 47.73 / 46.51 / 93.23 | 14,377 / 14,297 / 15,620 | 8.97 / 6.59 / 2.53 | 263.62 / 255.16 / 782.16 | 127,588 / 135,760 / 119,824 | 126,282 / 134,818 / 118,242 | n/a / 0 / 0 |

The T2 `on` figures measure the defect described below, not the slot design.

### CPU µs per request, median per pair (base / off / on)

| Cell | Pair 1 | Pair 2 | Pair 3 |
|---|---|---|---|
| T1 P0 C16 | 20.05 / 21.52 / 20.45 | 24.02 / 25.95 / 25.78 | 23.01 / 24.48 / 24.51 |
| T1 P0 C256 | 24.23 / 25.73 / 26.66 | 30.35 / 32.06 / 32.69 | 24.02 / 24.75 / 25.80 |
| T1 P1 C16 | 50.13 / 51.71 / 52.79 | 55.78 / 58.31 / 58.12 | 88.52 / 91.48 / 91.81 |
| T1 P1 C256 | 53.78 / 59.64 / 61.36 | 62.75 / 68.53 / 68.82 | 74.69 / 73.96 / 79.40 |
| T2 P1 C16 S10 | 46.92 / 43.81 / 92.44 | 40.51 / 36.94 / 70.55 | 43.56 / 42.38 / 86.63 |
| T2 P1 C256 S10 | 49.08 / 47.47 / 98.00 | 42.86 / 39.68 / 73.18 | 47.73 / 46.51 / 93.23 |

Pair 3 of the T1 P1 session runs about 60% above the other pairs for all three builds (a slower host); the per-pair ratios keep it comparable.

### Idle: process bytes per held HTTP/1.1-over-TLS connection at 1,000 (median of three pairs; range)

| Build | RssAnon per connection | range | Rss per connection | range |
|---|---:|---|---:|---|
| base | 84,943 | 84,939 to 84,984 | 84,697 | 84,365 to 88,048 |
| off | 85,271 | 85,008 to 85,479 | 85,258 | 85,008 to 85,479 |
| on | **59,662** | 59,281 to 59,675 | 59,662 | 59,257 to 59,675 |

### Collector share of CPU in the C256 profiles (leaf frames in Boehm, all three pairs)

| Cell | base | off | on |
|---|---:|---:|---:|
| T1 P1 C256 | 14.5% | 18.9% | 25.7% |
| T2 P1 C256 S10 | 32.8% | 26.0% | 18.6% (with the defect's exception unwinding at about 30%) |

## The default (DESIGN section 6)

| Condition | Result | Deciding cells |
|---|---|---|
| CPU per request with slots on no more than 2% above slots off, every cell | **Not met** | **T1 P0 C256: 1.036** (pairs 1.036, 1.020, 1.043); **T1 P1 C256: 1.029** (pairs 1.029, 1.004, 1.074). T1 C16 cells pass (0.993, 1.004). T2 cells (2.0) are set aside as the defect, and would fail too. |
| Idle memory per connection lower | Met: 59,662 B against 85,271 B | idle cell, three pairs |
| Peak memory at C256 no higher | Met: 33,024 against 43,636 KiB (T1 P0), 35,092 against 44,104 KiB (T1 P1), 119,824 against 135,760 KiB (T2) | all C256 cells |

**`request_slots.enabled` defaults to `false`.** The deciding cells are T1 P0 C256 and T1 P1 C256: the collector's pacing makes slots cost 2.9-3.6% CPU per request at 256 connections.

Generated apps follow the default (amber_cli).

The memory gain is real and large, so the setting stays available. An app that is limited by memory rather than CPU can turn it on: idle connections hold 25 KiB less each, and peak memory under load is 20-24% lower.

Re-measure the CPU condition with a fixed starting heap (`server.gc_initial_heap_mib`, which AC6 proposes for generated apps). That should take the pacing difference out, and could turn the default on.

## The HTTP/2 defect at 1f012a5f9

- **Symptom.** With slots on, every HTTP/2 stream logs the following, raised from `src/amber/server/request_slot_counted_output.cr` (`#enter`, inlined into `Stream#serve`):

  ```
  ERROR - amber.http2: HTTP/2 stream N: the response could not end
  Closed stream (IO::Error)
  ```

  Journald kept 105,988-110,991 such lines per pair and suppressed 12-16 million more (`pairs/pair<k>/target-service-journal.txt.gz` of `ac12-202612050356`).
- **What it costs.**
  - About 30% of the profile is exception unwinding: `libgcc_s` 19.8% self, `__crystal_personality`, `_Unwind_Find_FDE`, and `__crystal_raise` under `Stream#serve`.
  - On top of that comes the error log with its backtrace, per stream.
  - h2load still counts every response as a 200, so the harness excluded nothing.
- **Where it comes from.** The likely path: `Stream#finish_response` calls `response.close_unless_busy` after the handler has already closed the response.
  - `close_unless_busy` returns early only when the response is retired. The output's `close` then enters the output, which a clean close has already released, and raises `IO::Error` ("Closed stream").
  - DESIGN section 3.3 says `close` is a no-op on a finished output.
  - It did not happen at 66d1beea1 (the smoke run). The review fixes merged in 1f012a5f9 (a per-output call lock, the counted upgrade write) changed this path.
- **What it needs.**
  - A fix in Amber, with a spec that ends a stream normally with slots on and asserts no error is logged.
  - Then one T2 session again: `cells/AC12-t2.json` at the fixed commit, about $0.60.
- **HTTP/1.1 is unaffected:** the T1 sessions' journals hold no ERROR lines.

## Done-test (card AC12)

| Requirement | Status |
|---|---|
| The census table | Met: `census/census.md`, regenerated by `census/census.rb` |
| The design with its safety argument reviewed independently, 0 MAJOR, before the build merges | Met for the design: design-review-8, 0 MAJOR (vault `reports/amber-capacity-2026-12-03/AC12/reviews/`). Code reviews 1-3 are there as well. |
| The leak fuzz spec green | Reported by the build's own evidence, not re-run by this measurement: vault `AC12/fuzz/` (1,000,000 HTTP/1.1 pairs, 100,000 HTTP/2 pairs, debug and release). Those runs did not catch the HTTP/2 end-of-stream error above, which is a crash path, not a leak. |
| The before/after table | Met: above, three pairs, same droplets, three builds alternating run by run. T2 `on` must be re-measured after the defect is fixed. |
| The setting's default chosen from the numbers | Met: `false`, deciding cells T1 P0 C256 (1.036) and T1 P1 C256 (1.029) |
| PLAN section 10 paper trail | Met for the measurement: `environment.json` per run, raw tool outputs, the harness at `66b30cc71`, droplet create and destroy lines in each `session/session.json` timeline, and `cleanup/doctl-after.txt` per session. Still to come: the independent review of the PR and the decision_log line. |

## Exclusions

None.
- All 270 measured runs were kept.
- Load generator CPU: at most 45.4% mean and 49.2% peak, against a 70% line.
- Target steal: at most 2.5% mean, against a 10% line.
- Responses: every run returned only 2xx.
- TLS: every TLS cell's captured handshakes negotiated X25519MLKEM768 (`group_check.valid` in each `summary.json`).
- The T2 `on` cells are kept in the table but set aside from the decision, for the defect above. That is a defect in the measured build, not a harness exclusion.

## Predictions (DESIGN section 5) against results

| Prediction | Result |
|---|---|
| HTTP/1.1 allocation about 336 B higher per request (the fresh response) | Higher than predicted. `off` and `on` allocate +489 to +496 B (P0) and +563 to +582 B (P1) more than `base`. The extra 153-246 B is not itemized here; candidates are the lease object, the call lock and, for P1 (a request with a body), the `RetirableRequestBody` wrapper. |
| Up to 32 KiB less per connection in the collector's heap | Met. At C256, peak RssAnon falls by 10.4 MiB (P0) and 8.8 MiB (P1), which is 41 and 35 KiB per connection. Steady falls by 9.8 and 5.8 MiB. |
| Every response takes and returns a slot (a lock and two compare-and-sets) inside CPU per request | Not visible. At C16, where the collector's pacing does not move against slots, on/off is 0.993 and 1.004. |
| HTTP/2 about 150 B more per request (a fresh `StreamOutput`) and no 32 KiB buffer per stream in the heap | Not measurable at this commit. `on` allocates +1,002 and +1,323 B over `off`, which includes each stream's exception and backtrace. Peak at C256 is 15.6 MiB lower. |
| Idle: about 32 KiB less RssAnon per idle HTTP/1.1 connection once the trim has run | Partly met. It is 25.0 KiB less (85,271 to 59,662 B), three pairs within 400 B. The remaining 7 KiB per connection is not explained here. |
| CPU per request within a few percent either way; collector pacing moves | Met in direction, and it decides the default. On/off is 0.99-1.00 at C16 and 1.03-1.04 at C256, where collections per second rise 1.9-2.6 times. |
| (Not predicted) the safety fixes alone (`off`) against `base` | HTTP/1.1 +3.3% to +9.2% CPU per request; req/s from -8.4% (P1 C256) to +1.7% (P0 C256). HTTP/2 -3.3% to -6.6% CPU. These fixes ship with either setting. |

## Preliminary run on 66d1beea1 (smoke, `ac12-202612050337`)

**Preliminary**, superseded by the sessions above. It used one pair, one 10-second run per cell, and `off`/`on` built from 66d1beea1, before the review fixes.

| Cell | on/off CPU | off/base CPU | Idle RssAnon per connection, base / off / on |
|---|---:|---:|---|
| T1 P1 C16 | 0.899 | 1.113 | |
| T2 P1 C16 S10 | 1.105 | 0.993 | |
| idle at 1,000 | | | 84,586 / 85,135 / 62,960 B |

At 66d1beea1, HTTP/2 with slots on logged no errors: 0 "could not end" lines.

## Attempts that measured nothing

| Session | What happened | Cost |
|---|---|---:|
| `ac12-202612050303` (T2) and `ac12-202612050305` (T1 P0) | Both on 66d1beea1. The build failed after both servers built: `build_server.sh` also builds the AC4 codec benchmark whenever the file exists, and `benchmarks/codec/cbor_json_codec_bench.cr` no longer compiles on v2-dev (`HTTP::Server::ClientError` undefined where `src/amber/schema/cbor.cr:33` rescues it outside a server). The build log stayed on the builder, which the cleanup destroyed. | $0.11 + $0.08 |
| `ac12-202612050317` (smoke) | Same failure, now with its logs: the harness now brings back a failed build's logs and the builder's out-of-memory lines (`build-failed/base/codec-build.log`). After that, the codec benchmark is built only for sessions with `codec_runs`. | $0.08 |

## Cost

From each `session/session.json`. Prices: target $0.00595/h, load generator $0.16667/h, calibration $0.08333/h.

| Session | Droplets | Droplet hours | Cost |
|---|---|---:|---:|
| ac12-202612050303 (failed build) | 3 + 3 + 1 | 1.25 | $0.11 |
| ac12-202612050305 (failed build) | 3 + 3 + 1 | 0.93 | $0.08 |
| ac12-202612050317 (smoke, failed build) | 1 + 1 + 1 | 0.89 | $0.08 |
| ac12-202612050337 (smoke, preliminary) | 1 x `s-1vcpu-512mb-10gb`, 1 x `s-8vcpu-16gb-intel`, 1 x `s-4vcpu-8gb-intel` | 0.92 | $0.08 |
| ac12-202612050357 (T1 P0) | 3 x `s-1vcpu-512mb-10gb`, 3 x `s-8vcpu-16gb-intel`, 1 x `s-4vcpu-8gb-intel` | 4.55 | $0.39 |
| ac12-202612050400 (T1 P1) | same | 5.92 | $0.51 |
| ac12-202612050356 (T2, idle) | same | 6.96 | $0.60 |
| **Total** | | | **$1.85** |

Every session's `cleanup/doctl-after.txt` shows none of its droplets or its VPC left. `doctl compute droplet list --tag-name amber-capacity` was empty after the last session.

## Harness changes (Round 28)

- `remote/run_cells.rb` reads the AC12 server's 8th collector column (`slot_miss`; servers before AC12 write 7) and records its delta per run (`alloc.json` `slot_miss_delta`).
- `analyze.rb` adds `collections`, `collections_per_second` (over `measured_window_utc`) and `slot_miss` to each run record.
- A cells file can set three more things:
  - `full_handshake_runs: false`, which skips the full-handshake runs;
  - `idle_settle_seconds`, how long a fresh server settles before the level-0 reading;
  - `idle_read_delay_seconds`, how long after a level is reached the target is read.
- `round28.rb`: a failed server build brings back `results/build/<label>/` and the builder's out-of-memory lines to `<session>/build-failed/<label>/`, and puts the logs' last lines in the error.
- `remote/build_server.sh`: the AC4 codec benchmark is built only when the cells file sets `codec_runs`.
- `cells/make_ac12_cells.rb [commit]` writes `AC12-t1-p0.json`, `AC12-t1-p1.json` and `AC12-t2.json`. `cells/AC12-smoke.json` is the one-pair check.
- Packet samples and the large connection-setup captures are archived to the vault (`reports/amber-capacity-2026-12-03/AC12/pcaps/`). `pcap_manifest.sha256` lists their original hashes. The T2 session's journals are gzipped in place.

## Reproduce

```sh
cd benchmarks/digitalocean/round28/harness
/usr/bin/ruby cells/make_ac12_cells.rb 1f012a5f97a7ced9e006e92b8c91976c6fc70e3f
/usr/bin/ruby round28.rb session cells/AC12-t1-p0.json
/usr/bin/ruby round28.rb session cells/AC12-t1-p1.json --alongside <id of the first>
/usr/bin/ruby round28.rb session cells/AC12-t2.json --alongside <ids of the first two>
/usr/bin/ruby analyze.rb ../AC12/<session id>          # each session
cd ../AC12 && /usr/bin/ruby table.rb <T1 P0 id> <T1 P1 id> <T2 id>   # writes table.md and table.json
```

`analyze.rb` needs the vault's `pcaps/` restored into the session folders to repeat the TLS group check from the captures.
