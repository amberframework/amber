# AC9: Amber's request path back to Round 27's cost, with every parameter limit kept

Card AC9 of the Amber capacity program (vault `plans/amber-capacity-2026-12-03/PLAN.md`; issue #1496). Written 2026-12-04. The raw files this page names (`summary.json`, `session.json`, every run folder) are in a release archive: `/usr/bin/ruby ../harness/fetch_raw_results.rb` puts them back ([where the results live](../harness/README.md#where-the-results-live)).

## Summary

- AC0 found that v2-dev costs 17-26% more server CPU per request than Round 27 (commit `36bbceac`), and allocates about 6.1 KB more per request. An allocation bisect named 8952255e ("Security: bound request parameter parsing", part of #1419).
- An allocation trace of one request on Round 27 and on v2-dev named every extra allocation. This card removes all of them. Every limit of #1419 stays in force: a new spec sends one request at and one past each limit.
- **Allocation:** AC9 allocates 527-529 B *less* per JSON request than Round 27, on every cell. The empty-body GET allocates 30-33 B more (the larger `HTTP::Request` object). Both are within the 512 B bar.
- **CPU, request processing in-process** (no network; release builds on m4-mini-01, 180,000 keep-alive requests per run, 9 alternating rounds):

  | Payload | ac9 / Round 27 | v2-dev before AC9 / Round 27 |
  |---|---:|---:|
  | P0 empty GET | 0.958 | 0.973 |
  | P1 JSON | 0.958 | 1.158 |
  | P2 CBOR | 0.966 | 1.210 |

- **CPU on the droplet** (same droplets, alternating runs, three pairs): 6 of 8 cells meet the 3% bar.
  - One cell, T0 P0 C256, read 1.036 here. It came from other commits (v2-dev before AC9 read 1.023 on the same droplets), and it read 1.016 on the recheck.
  - One cell misses: **T1 P1 C16**, at 1.065 on all three pairs and 1.075 on the recheck, against 1.158 for v2-dev before AC9.
    - Part of the miss is the collector's pacing. In that cell AC9's heap settles where the collector runs after every 2.6 MB allocated, while Round 27's runs after every 4.8-4.9 MB (`gc.tsv`, decimal MB). Giving both the same 32 MiB starting heap brings the cell to 1.050 (1.031 run by run).
    - The rest appears only on the droplet with TLS at 16 connections. On m4-mini-01 the same cell reads 1.018-1.034. Leaving HTTP/2 out of the build does not change it (1.042).
    - The follow-up is named at the end.

## The done-test

> On the same droplet pair, v2-dev with this card's change runs P0 and P1 at T0 and T1 (C16, C256) within 3% of Round 27's binary on server CPU per request and within 512 bytes on allocation per request, with every #1419 limit spec green and each limit still enforced. RESULTS.md names each removed allocation and its bytes.

| Part | Result |
|---|---|
| Allocation within 512 B on all 8 cells | Met: -529 to +33 B |
| CPU within 3% on all 8 cells | 7 of 8 after the recheck. T1 P1 C16 misses at 1.05-1.075 (see "The one miss") |
| Every #1419 limit spec green, and each limit enforced by a spec that sends one past it | Met: `spec/amber/router/parsers/parameter_limits_one_past_spec.cr` covers all 13 rejection limits plus `max_multipart_restore_bytes` (59 examples, 0 failures). The full suite passes too: 3,557 examples, 0 failures; the 8 errors are UNIX-socket specs that exceed macOS's 103-byte socket-path limit in the pool's job folder, and they fail the same way on v2-dev without this change. |
| Each removed allocation named with its bytes | Below |

## What was removed, and its bytes per request

From the allocation trace of one request (`allocation-trace/`, debug builds driven through `HTTP::Server::RequestProcessor#process`). `diff-base-to-ac9.txt` lists every row.

| Allocation | Where | P1 JSON | P2 CBOR | P0 GET |
|---|---|---:|---:|---:|
| 4 KiB block buffer of the query-string limit scan, made even when there is no query | `HTTP::Request#query_params` -> `FormScanner#each_pair` | 4,096 | 4,096 | 0 |
| The scanner object and its two key/value `IO::Memory` with their buffers | `FormScanner.new` | 352 | 352 | 0 |
| The `IO::Memory` that wrapped the raw query | `HTTP::Request#raw_query_io` | 88 | 88 | 0 |
| The growing `IO::Memory` (object, first buffer, one resize) that gathered a small body | `ParamBudget#read_bounded` | 664 | 0 | 0 |
| Splitting, lowercasing and listing the Accept header's media ranges, and building `"type/*"` per offered type | `ControllerIntegration#parse_accept_media_ranges`, `#accepted_quality` | 448 | 448 | 0 |
| `split(';')`, `strip` and `downcase` of the Content-Type, three times per schema request | `ParserRegistry.normalize_content_type` | 318 | 318 | 0 |
| `partition('@')` and a character iterator per email field | `TextFormats.loose_email?` | 134 | 134 | 0 |
| A new empty Array taken under a lock on every request | `Router::File.retry_leftover_deletions` | 24 | 24 | 24 |
| **Total** | | **6,124** | **5,460** | **24** |

How each is gone:
- **Query scan:** `query_params` skips the scan when the raw query is empty. Otherwise it scans the same bytes as before (the request target before the URI is parsed, `query` after, the fragment left out) through a read-only `IO::Memory` over them. `FormScanner` reads through a stack buffer of the same 4,096 bytes.
- **Small bodies:** `read_bounded` fills its 8,192-byte stack buffer first. A body shorter than the buffer becomes the result directly; a longer one is gathered as before. The limit check fires for exactly the same inputs: a differential probe over 17 body sizes, 16 limits and 20 short-read patterns found no difference (review-1).
- **Accept:** the header is scanned in place, ranges compared without regard to case. Only a `q` value allocates (its parse), and Unicode whitespace still strips as `String#strip` does.
- **Content-Type:** a value that is already a bare, lowercase, ASCII media type (what clients send) is returned as it is. Anything else goes through `strip` and `downcase` as before.
- **Email check:** `loose_email?` checks bytes in place. A probe of 500,000 strings, invalid UTF-8 included, gives the same answers as before.
- **Leftover deletions:** `retry_leftover_deletions` returns at once, with no lock and no Array, when an atomic flag says nothing waits. The flag is set and cleared under the same lock as the list.

What is still above Round 27: the `HTTP::Request` object is 32 bytes larger (new instance variables for the parameter budget, the body-rejection memory and the schema data cache). Against Round 27, P1 now allocates 351 B less in the trace and 527 B less on the droplet; P0 allocates 32 B more.

Kept on purpose: each schema parse gets a deep copy of the request's parsed data (`HTTP::Request#schema_request_data`, about 384 B for P1). It keeps one parse from changing what a later parse of the same request sees, and the bar is met without removing it.

## Measurements

### Same droplets: sessions `ac9-202612041337` (T0) and `ac9-202612041338` (T1)

Three target-and-load pairs in nyc1, target `s-1vcpu-512mb-10gb`, load `s-8vcpu-16gb-intel`, five 30-second runs per cell per pair after a 15-second warmup. Round 27 (`r27`), v2-dev before AC9 (`base`, 8ff6fd60) and v2-dev with AC9 (`ac9`, 1c420a838: the source change before review-1's non-ASCII fixes in 5fa7ee915, which change no ASCII request and so none of these payloads; the shard install then had no minecart hash check) take turns run by run on each pair. All three are built with stock Crystal 1.22.3 and the same flags (`--release --mcpu=x86-64-v2 -Dbenchmark_diagnostics -Dbenchmark_tls_openssl`), so T1 uses OpenSSL in all three and only Amber's request path differs. No run was excluded. `done_test.rb` computes the table (`done_test.md`, `done_test.json`).

| Cell | ac9/r27 CPU, per pair | median of pairs | run-by-run median | base/r27 | Alloc B/req r27 / base / ac9 | ac9 - r27 | Pass |
|---|---|---:|---:|---:|---|---:|---|
| T0 P0 C16 | 1.000, 0.977, 0.960 | 0.977 | 0.999 | 0.970 | 1,463 / 1,527 / 1,495 | +32 | yes |
| T0 P0 C256 | 1.024, 1.036, 1.039 | 1.036 | 1.025 | 1.023 | 1,488 / 1,553 / 1,521 | +33 | no (recheck 1.016) |
| T0 P1 C16 | 0.962, 0.951, 0.985 | 0.962 | 0.973 | 1.187 | 10,474 / 16,587 / 9,945 | -529 | yes |
| T0 P1 C256 | 1.024, 1.060, 0.983 | 1.024 | 1.022 | 1.231 | 10,517 / 16,640 / 9,990 | -527 | yes |
| T1 P0 C16 | 0.956, 1.074, 0.971 | 0.971 | 0.993 | 1.017 | 1,463 / 1,525 / 1,493 | +30 | yes |
| T1 P0 C256 | 0.996, 0.988, 0.985 | 0.988 | 0.991 | 1.008 | 1,503 / 1,567 / 1,535 | +32 | yes |
| T1 P1 C16 | 1.065, 1.062, 1.065 | 1.065 | 1.065 | 1.158 | 10,473 / 16,586 / 9,946 | -527 | **no** |
| T1 P1 C256 | 1.023, 1.067, 0.969 | 1.023 | 1.004 | 1.147 | 10,550 / 16,675 / 10,023 | -527 | yes |

CPU microseconds per request, median per pair (ac9 / base / r27):

| Cell | Pair 1 | Pair 2 | Pair 3 |
|---|---|---|---|
| T0 P1 C16 | 63.4 / 78.2 / 65.9 | 62.0 / 71.2 / 65.2 | 55.3 / 67.8 / 56.2 |
| T0 P1 C256 | 63.9 / 76.9 / 62.4 | 55.6 / 65.8 / 52.5 | 52.4 / 61.7 / 53.3 |
| T1 P1 C16 | 67.8 / 73.7 / 63.7 | 58.0 / 61.4 / 54.6 | 74.9 / 82.6 / 70.3 |
| T1 P1 C256 | 70.0 / 79.4 / 68.5 | 66.6 / 71.6 / 62.4 | 74.4 / 85.7 / 76.8 |

The 16-connection cells are partly capped by VPC round trips (target busy 39-84% at T0), as AC0 found; CPU per request is the measure of record.

### Recheck: session `ac9-202612041531`

One pair (the account had four free droplet slots), seven runs per cell, both cells profiled, `r27` against `ac9` at 2dd215f3b (the session's commit; its source is the final source, with review-1's fixes):
- T0 P0 C256: 1.016 (run by run 1.012). Passes.
- T1 P1 C16: 1.075 (run by run 1.054). Misses again.

### Collector check: session `ac9-202612041621`

One pair, seven runs, T1 P1 C16, `ac9` at 6e846f598 (the session's commit; same source as the final head). Each binary ran with the collector's default starting heap and with `GC_INITIAL_HEAP_SIZE=32 MiB` (what `server.gc_initial_heap_mib: 32` does in an Amber app). Each setting is a separate process.

| Setting | ac9/r27 CPU | run by run | Allocated between collections (`gc.tsv`, decimal MB), r27 / ac9 |
|---|---:|---:|---|
| Default heap | 1.062 | 1.066 | 4.83 MB / 2.63 MB |
| 32 MiB starting heap | 1.050 | 1.031 | 32.84 MB / 29.51 MB |

### Local A/B on the minis (loopback; compare ratios only)

`local-ab-m4-mini-02/` (plain HTTP and TLS, oha 1.14.0 by sha256, six or ten alternating 8-second rounds) and `in-process-cpu/`:

| Cell | ac9/r27 | base/r27 |
|---|---:|---:|
| T0 P0 C16 / C256 | 1.035 / 0.973 | 1.049 / 0.904 |
| T0 P1 C16 / C256 | 1.004 / 0.998 | 1.380 / 1.350 |
| T0 P2 C16 / C256 | 0.955 / 0.949 | 1.325 / 1.252 |
| T1 P0 C16 / C256 | 1.017 / 1.009 | 0.986 / 1.026 |
| T1 P1 C16 / C256 | 1.034 / 0.972 (second run 1.018 / 0.988) | 1.404 / 1.298 |
| T1 P1 C16 / C256, HTTP/2 left out of the build | 1.042 / 0.983 | |

## The one miss: T1 P1 C16

1. **The cost is not in request processing.**
   - In-process, with the network out of the picture, AC9's request processing is 4.2% cheaper than Round 27 for P1.
   - The T1 P1 C256 profile shows `Amber::Pipe::Pipeline#call` and everything Amber does under it within about 2 µs of Round 27 (1.8 µs, mostly the JSON body parse and the schema-data copy, inside run-to-run noise of the profile).
2. **Part of it is the collector's pacing.** Boehm collects after allocating a fraction of the heap it has. Where the heap settles depends on the binary and the load:
   - In this cell AC9 collects 1.59-1.76 times as often per request as Round 27 (sessions 1531, 1338, 1621; collections from `gc.tsv` over completed requests). In the session 1531 profiles (`perf.folded`, self time scaled to each binary's CPU per request), `GC_mark_from` is 2.3 µs per request higher for AC9.
   - In T0 P1 C16 the pacing goes the other way: AC9 runs after every 4.20 MB, Round 27 after every 2.46 MB, and AC9 reads 0.962.
   - An equal 32 MiB starting heap brings the cell from 1.062 to 1.050.
3. **The rest (about 3-5%) shows up only on the droplet with TLS at 16 connections.** On m4-mini-01 it reads 1.018-1.034. The packets, bytes on the wire and TLS records per response are the same for all three binaries. Leaving HTTP/2 out of the build does not help.

Follow-up: profile T1 P1 C16 on the droplet with collector statistics per collection (roots, marked bytes) for `r27` and `ac9` at an equal starting heap, and check whether the per-connection fiber stacks that the collector scans differ. `server.gc_initial_heap_mib` set by default in generated apps (AC6, #1506) removes the pacing part for real applications.

## Predictions

The card made none in advance. PLAN section 9's H1-H6 are not tested here.

## Cost

Droplet sizes, hours and estimated cost, from each `session/session.json`:

| Session | Purpose | Droplets | Droplet hours | Cost |
|---|---|---|---:|---:|
| ac9-202612041313 | first T0 attempt; failed while building (`attempts/README.md`) | 3 targets, 3 load, 1 calibration | about 1.5 | $0.13 |
| ac9-202612041337 | T0, three pairs | 3 x `s-1vcpu-512mb-10gb`, 3 x `s-8vcpu-16gb-intel`, 1 x `s-4vcpu-8gb-intel` | 9.16 | $0.79 |
| ac9-202612041338 | T1, three pairs | same | 8.71 | $0.75 |
| ac9-202612041531 | recheck, one pair | 1 + 1 + 1 | 1.84 | $0.16 |
| ac9-202612041621 | collector check, one pair | 1 + 1 + 1 | 1.76 | $0.15 |
| **Total** | | | | **$1.98** |

Every session's `cleanup/doctl-after.txt` shows none of its droplets or VPCs left.

## Harness changes (Round 28)

- `install_shards`:
  - v2-dev now depends on Mica and Beryl, so each binary's `shard.yml` and `shard.lock` at its commit are installed with `minecart install --frozen --without-development`. That checks each locked commit and its sha256-v2 checksum.
  - minecart itself is checked against `tools.lock.json` `local_tools` by sha256.
  - A commit with dependencies but no lock stops the session, and so does a locked dependency missing from `lib/`.
  - Each shard's version and checksum go into `session.json`.
  - AC0 and AC1 predate these dependencies. The first AC9 session failed for this reason.
- Per-cell `server_env`, named by `env_tag`, sets the server process's environment through `systemd-run --setenv`.
- `cells/make_ac9_cells.rb` writes `AC9-t0.json` and `AC9-t1.json`; `AC9-recheck.json` and `AC9-heap.json` are the follow-up sessions.
- Packet samples are archived to the vault (`reports/amber-capacity-2026-12-03/AC9/pcaps/`); `pcap_manifest.sha256` lists their original hashes.

## Reproduce

```sh
cd benchmarks/digitalocean/round28/harness
/usr/bin/ruby cells/make_ac9_cells.rb
/usr/bin/ruby round28.rb session cells/AC9-t0.json      # and cells/AC9-t1.json
/usr/bin/ruby analyze.rb ../AC9/<session id>
cd ../AC9 && /usr/bin/ruby done_test.rb <T0 session id> <T1 session id>
```

Allocation trace: `allocation-trace/build_probe.sh <tree> <label>` builds and runs a debug probe from `alloc_trace_tail.cr` appended to the benchmark server. `summarize.rb <trace A> <trace B> <P0|P1|P2>` diffs two traces.
