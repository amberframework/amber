# Round 28, card AC3: HTTP/2 over TLS 1.3 on the $4 droplet, with post-quantum key exchange

Plan: vault `agent_resources/plans/amber-capacity-2026-12-03/PLAN.md`, section 7, "AC3", and the card `plans/week-relay-2026-11-28/chunks/AC3.md` with both addenda (2026-12-04). Run on 2026-12-04 on DigitalOcean nyc1, target `s-1vcpu-512mb-10gb` ($4 a month). Every session ran the harness and workload server at commit `da981acfecf320dbb026579f99ade1a922479328`. The raw files this page names (`summary.json`, `session.json`, every run folder) are in a release archive: `/usr/bin/ruby ../harness/fetch_raw_results.rb` puts them back ([where the results live](../harness/README.md#where-the-results-live)).

## Result

1. **With post-quantum key exchange on, the $4 droplet serves 14,200 schema-JSON req/s over HTTP/1.1 with TLS and 18,021 over HTTP/2 with TLS (10 streams per connection), at 16 connections; the empty-body health check runs at 25,115 and 107,342 req/s (HTTP/2 at 100 streams). Seth's estimate for HTTP/1.1 was 5,000-6,000 req/s; AC0's plain HTTP/1.1 schema-JSON figure on today's code is 17,084 req/s.** (D-new, X25519MLKEM768; `ac3-202612041506` and `ac3-202612041401`/`ac3-202612041605` summaries. At 256 connections the same cells give 12,887 and 12,584 req/s for schema JSON; on one droplet measured back to back, `ac3-202612041831`, 16,627 and 22,296.)
2. **Post-quantum key exchange costs nothing per request once a connection is open.** CPU per request with X25519MLKEM768 is within 3.5% of X25519 in 15 of the 18 cell pairs that ran both, and the profiles charge 0.0% of steady-state CPU to ML-KEM. The three exceptions are the two collapsed 256-connection, 100-stream cells (3-7 runs kept) and T2/P1/C256/S10, where the post-quantum cell was 13% *cheaper*. In the two collapsed cells the post-quantum cell used 7-11% more CPU per request, on 3-7 surviving runs of servers that were running out of memory, which this card does not count as a post-quantum cost; every other pair shows none.
3. **Post-quantum adds 104-157 µs of server CPU (16-27%) and 1,088 bytes from the server to every full handshake.** On HTTP/1.1, a full handshake costs 652.6 µs with X25519 and 792.4 µs with X25519MLKEM768 (16 clients, 16-connection cell); the server's handshake records grow from 743 to 1,831 bytes, 2,465 bytes on the wire. The client's ClientHello is about 1,500 bytes in both settings, because every client offered both key shares.
4. **D-new keeps its lead over D-old, with or without post-quantum.** On the same droplets, Beryl's chain uses 18-23% less CPU per request than stock Crystal with OpenSSL (AC1: 5-21%), and a full handshake costs 0.57-0.62 times as much CPU with X25519 (1.6-1.7 times the handshakes per vCPU, as in AC1) and 0.73-0.76 times as much with X25519MLKEM768 (1.3-1.4 times). Peak memory at 256 connections is 0.49-0.59 times D-old's.
5. **HTTP/2 with 10 to 100 streams per connection lowers CPU per request and raises throughput; with one stream per connection it costs more than HTTP/1.1.** Schema JSON at 16 connections: 52.6 µs per request at 10 streams and 46.1 µs at 100, against HTTP/1.1's 62.9 µs. The empty-body reply drops from 27.6 µs to 8.5 µs at 100 streams. At one stream per connection HTTP/2 costs 88.9-104.5 µs per schema-JSON request, 39-46% above HTTP/1.1 (different sessions).
6. **256 connections with 100 streams each runs the 512 MB droplet out of memory.** The benchmark server admits up to 256 streams per connection (the harness's `max_concurrent_streams` setting; Amber's default is 100), so it takes on 25,600 requests at once; at Amber's default of 100 the same 25,600 would be admitted, because nothing limits streams across connections; anonymous memory reaches about 268 MiB, the kernel's out-of-memory killer ends the server in most runs (P1 kept 3 and 5 runs of 15), and the runs that survive serve about 2,500 req/s at 10-15 s latency. Amber's HTTP/2 server needs a limit on requests in flight (section "The 256 x 100 collapse").
7. **An idle HTTP/2 connection holds about 162-166 KB of process memory, twice an idle HTTP/1.1-over-TLS connection (81 KB) on the same server, so the droplet holds about 1,500 idle HTTP/2 connections against 3,500 for HTTP/1.1.** Each HTTP/2 connection allocates a 64 KiB read buffer and runs two more fibers (writer and watchdog) than HTTP/1.1 (`src/amber/http2/serve_connection.cr` lines 40, 147-148, 325).
8. **The largest remaining costs are the garbage collector and allocation (25-44% of CPU), JSON and schema validation (14-22%) and the kernel's network path (9-28%).** TLS record work is 1.8-5.9% of CPU on HTTP/2 and 9-11% on HTTP/1.1 (16% on OpenSSL); HPACK is under 1%. The ranked list with the change for each ends this report.
9. **Three Basic 2-vCPU droplets drive the target as hard as the 8-vCPU Premium load generator for 64% of its hourly price.** In the comparison cell the target was 100% busy during load with three `s-2vcpu-4gb` generators, at 16,821 against 16,627 req/s (HTTP/1.1) and 21,949 against 22,296 req/s (HTTP/2); no generator passed 47% CPU. The card cost $6.25 in droplet time.

**Done-test** (PLAN section 7 "AC3", the card's two addenda, and PLAN section 10):

| Requirement | Status |
|---|---|
| PLAN 7: T2 (and T2c) x D-new x P0, P1, P2 x 1, 10 and 100 streams x C16 and C256 | Partly met. The full sweep is about 64 cells; `cells/make_ac3_cells.rb` states the trim, made so the card fit about four parallel one-hour sessions: P1 runs every stream level; P0 and P2 run 1 and 100 streams (P0's 10-stream cells are the HPACK cells, X25519MLKEM768 only); T2c runs 1 and 100 streams for P0 and P1. 54 throughput cells ran. The C256 x S100 cells for P1, P2 and T2c-P1 kept 3-7 runs of 15 because the server was killed for running out of memory (finding 6). |
| PLAN 7: idle memory at 1,000, 10,000 and 50,000 connections | Partly met. 1,000 is measured for T2 with each group and for T1, three droplets each. The 512 MB target holds about 1,500 idle HTTP/2 connections and 3,500 HTTP/1.1 ones, so 10,000 and 50,000 cannot be reached on this size. |
| PLAN 7: HPACK table size 4,096 against 0 for health checks | Met (section "HPACK"). |
| PLAN 7: default response headers trimmed, each removal justified | Partly met. The benchmark server's trimmed reply is in `HEADERS.md`, and Amber's own default headers are left to AC6: the trimmed health check drops the body and `content-type`; `content-length: 0` stays, and removing it on HTTP/2 is proposed as an Amber follow-up. |
| PLAN 7 done-test: T2 against T1 with AC1's columns | Met for req/s (median and range), p50, p99, CPU per request, allocation per request, bytes on the wire each way and memory. AC1's "new-connection" column has no HTTP/2 counterpart (h2load has no keep-alive-off mode); full handshakes stand in for it. "Encryption cost as % of T0" becomes T2 against T2c (HTTP/2 cleartext, same session) in the per-cell tables. |
| PLAN 7 done-test: bytes on the wire for the smallest reply against section 6 | Met (section "The smallest reply"): 139 bytes per reply one per packet for the untrimmed health check (section 6: 122 for its smallest reply; the 17-byte difference is the 6-byte body's DATA frame and two indexed header bytes), 14.1 bytes per reply with 100 trimmed replies sharing packets. The trimmed reply one per packet was not run; it works out to 123 bytes. |
| Addendum 1: D-new on Beryl main 7ae0e3b, pinned by commit and checksum; X25519MLKEM768 and X25519 on the same binary and droplets | Met. `harness/tools.lock.json` `benchmark_shards.dnew-beryl-7ae0e3b` (sha256-v2 checksum, `minecart install --frozen`); one D-new binary (sha256 `0b2f05e8...d018468`) in every session, the setting chosen by `--tls-groups`. |
| Addendum 1: T1 and T2, P0 and P1, C16 and C256, plus full-handshake runs | Met (`ac3-202612041506`, `ac3-202612041401`, `ac3-202612041605`). |
| Addendum 1: load tools negotiate X25519MLKEM768, pinned by version and sha256; the negotiated group from a capture for every cell | Met. h2load (nghttp2 1.69.0) and `openssl s_time` run on OpenSSL 3.5.10 built from tarballs pinned by sha256; oha 1.14.0 is the pinned release binary. Every one of the 50 TLS throughput cells passed the group check (`group_check.valid` in each `summary.json`): 49 from their captures, and T2-P1-C256-S100-KXmlkem, whose captured runs were lost to out-of-memory kills, from h2load's own report, confirmed afterward by decoding its three archived captures (495 handshakes, all X25519MLKEM768; review 1). Cells whose captures were moved to the vault need the vault's `pcaps/` restored before `analyze.rb` can repeat the check; h2load also reports the group and ALPN `h2` per run. |
| Addendum 1: per cell req/s (median and range), CPU per request, full-handshake CPU, peak and steady RssAnon at C16 and C256, idle memory per connection at 1,000, handshake bytes each way, p50 and p99 | Met (tables below). Full-handshake CPU is measured in the P0 cells. |
| Addendum 1: the D-old against D-new comparison table | Met (section "The comparison Seth asked for"). |
| Addendum 1: ranked list of remaining costs from perf profiles | Met (last section), with the bucket script `harness/profile_buckets.rb`. Profiles exist for every P1 C256 cell except S100 (the target was out of memory) and two of three pairs of T2/S1/X25519 (h2load's log file was missing). |
| Addendum 1: a page for Seth and a push notification | Not met here: it follows review of this report. |
| Addendum 2: load-generator cost comparison, slugs, hours and cost for every session | Met (section "Load-generator cost"). |
| Addendum 2: the page opens with one plain line of HTTP/1.1 and HTTP/2 req/s | Met: Result item 1. |
| PLAN 10: environment.json, raw outputs, commit and one-command rerun, droplet log lines, doctl listing | Met (section "Paper trail"). The independent review file and the decision_log line come with review. |

## Sessions

| Session | What ran | Pairs x runs | Runs kept | Droplet cost |
|---|---|---|---:|---:|
| `ac3-202612041506` | T1: D-new (X25519MLKEM768, X25519) and D-old (X25519) x P0, P1 x C16, C256; full handshakes at P0; profiles at P1 C256 | 3 x 5 | 180/180 | $1.0035 |
| `ac3-202612041401` | T2 P1: S1, S10, S100 x C16, C256 x both groups; profiles at C256 | 3 x 5 | 158/180 | $1.0854 |
| `ac3-202612041605` | T2 P0: S1, S100 x C16, C256 x both groups; S10 with HPACK 4,096 and 0 (X25519MLKEM768); full handshakes (ALPN h2) | 3 x 5 | 179/180 | $1.2916 |
| `ac3-202612041631` | T2 P2: S1, S100 x C16, C256 x both groups | 3 x 5 | 103/120 | $0.7178 |
| `ac3-202612041700` | T2c P0 and P1: S1, S100 x C16, C256; trimmed health check at S100, HPACK 4,096 and 0; full handshakes | 3 x 5 | 142/150 | $0.9145 |
| `ac3-202612041753` | idle connections: T2 with each group, T1 with X25519MLKEM768 | 3 x 1 | 9 idle runs, 4 ended by the out-of-memory killer | $0.6916 |
| `ac3-202612041831` | load-generator cost: T1 P1 C256 and T2 P1 C256 S10 (X25519MLKEM768), Premium generator against three Basic ones | 1 x 3 | 12/12 | $0.1423 |
| `ac3-202612041503` | a launch that failed at droplet creation (the account's droplet limit, `session/session.json` `error`); measured nothing; kept as the record of the attempt | none | none | $0.0014 |

Smoke sessions before the card (`smoke/`, summaries committed, full folders in the vault): `ac3-202612041306` ($0.1095), `ac3-202612041307` ($0.1209) and `ac3-202612041332` ($0.1027); and `../attempts/AC3-smoke1-202612041246` ($0.0717, stopped at the build step, see its `NOTE.md`).

Cell names follow PLAN section 3, plus:
- T1 is HTTP/1.1 over TLS 1.3 (oha); T2 is HTTP/2 over TLS 1.3 with ALPN h2 (h2load); T2c is HTTP/2 cleartext with prior knowledge (h2load, diagnostic).
- `S1`, `S10`, `S100` are streams per connection (h2load `-m`); C16 and C256 are connections.
- `KXmlkem` serves `--tls-groups=X25519MLKEM768,X25519` and negotiates X25519MLKEM768; `KXx25519` serves X25519 only. Every client offers both key shares (h2load `--groups=*X25519MLKEM768:*X25519:P-256`), so the server's setting decides the group.
- D-new is crystal-alpha 1.22.3-incremental-8_2 with Beryl main 7ae0e3b, serving both T1 and T2 through `Amber::HTTP2::DualProtocolServer` (AC1's D-new served T1 through the standard library's `HTTP::Server`, so AC3's T1 D-new numbers are not AC1's). D-old is AC1's binary: stock Crystal 1.22.3, OpenSSL through `HTTP::Server#bind_tls`, HTTP/1.1 only.
- HPACK0/HPACK4096 set the HPACK dynamic table size on both sides; `trim` serves the trimmed health check (`HEADERS.md`).
- The benchmark server advertises `SETTINGS_MAX_CONCURRENT_STREAMS` 256 (the harness's `max_concurrent_streams`; Amber's default is 100) and `SETTINGS_MAX_HEADER_LIST_SIZE` 16,384 (`http2_probe` in each `summary.json`).

Sessions ran up to three at once on separate droplets, so a comparison across sessions mixes host differences (up to about 1.5 times between droplets, as AC1 found); the D-old against D-new comparison alternates both chains on the same droplets, and `ac3-202612041831` compares T1 with T2 on one droplet.

## The comparison Seth asked for

Medians over three droplets x five runs. D-old and the T1 rows ran on the same droplets (`ac3-202612041506`); the T2 rows ran in `ac3-202612041401` (P1) and `ac3-202612041605` (P0). Each value is followed by its multiple of the D-old row (below 1 is less CPU or memory). Stream levels: P1 uses 10 streams per connection, the level that runs both groups at both connection counts without running out of memory; P0 uses 100 streams, the only level besides S1 measured with both groups. Memory is the server's anonymous memory (RssAnon); "peak" is the highest one-second reading, "steady" the median over the run. Full-handshake CPU is measured in the P0 cells (16 clients, a new connection per request).

{{COMPARISON}}

What the table says:
- **HTTP/1.1 over TLS, D-new against D-old:** 0.77-0.82 times the CPU per request in every row, with either group. Memory at 256 connections is 0.49-0.59 times D-old's. At 16 connections D-new's P1 memory is higher (29.8-30.7 MiB against 23.5): AC3's D-new runs the HTTP/2-capable `DualProtocolServer` for HTTP/1.1, where AC1's D-new (16.0 MiB in AC1) used the standard library's server.
- **HTTP/2:** at 16 connections, 0.64-0.65 times D-old's CPU per schema-JSON request and 0.25-0.26 times per health check, at 3.3-4.4 times the memory. At 256 connections and 10 streams, schema JSON costs 0.77-0.88 times D-old's CPU per request.
- **The two groups** differ by under 3.5% per request except T2/P1/C256/S10, where X25519 ran at 80.3 µs against 70.2 µs on all three droplets (79.6-87.4 against 67.6-74.0 per pair). Its peak memory is also lower (93.9 against 104.1 MiB). The other P1 C256 cells show no difference (T1: 73.4 against 73.5; T2/S1: 101.8 against 104.5), so this is not a post-quantum effect; the cause is not resolved.

On one droplet, back to back (`ac3-202612041831`, one pair, three runs each, X25519MLKEM768, P1, C256): HTTP/1.1 over TLS 16,627 req/s at 56.3 µs per request, HTTP/2 at 10 streams 22,296 req/s at 40.5 µs; that is 1.34 times the throughput at 0.72 times the CPU per request. (One server process served both, so the HTTP/1.1 cell's memory includes what the HTTP/2 runs left in the heap: 136 MiB peak, not comparable with `ac3-202612041506`'s 46 MiB.)

## Handshakes

Full TLS 1.3 handshakes: 16 clients, each opening a new connection for every request. T1 uses `openssl s_time -new` (OpenSSL 3.5.10) plus one GET; T2 uses `run_full_handshakes` (16 processes, a full handshake with ALPN h2, the connection preface, SETTINGS and one GET). CPU is the server's CPU over the run divided by connections. Bytes come from the connection-setup captures of each cell's first run on every pair, decoded by `analyze.rb` (median of runs): "TLS bytes" are the handshake records, "wire bytes" the same flights as frames on the wire.

| Transport, chain, group | Full-handshake server CPU µs (C16 cell / C256 cell) | Handshakes per vCPU from CPU (1,000,000 / CPU) | Handshakes/s, client clock, median of runs (C16 / C256) | Server -> client: TLS bytes / wire bytes / frames | Client -> server: ClientHello / TLS bytes / wire bytes / frames |
|---|---:|---:|---:|---:|---:|
| T1 D-old (OpenSSL), X25519 | 1,048.2 / 1,009.6 | 954 / 990 | 915 / 944 | 743 / 949 / 3 | 1,524 / 1,588 / 1,926 / 5 |
| T1 D-new (Beryl), X25519 | 652.6 / 579.8 | 1,532 / 1,725 | 1,424 / 1,611 | 743 / 1,291 / 8 | 1,524 / 1,588 / 2,190 / 9 |
| T1 D-new (Beryl), X25519MLKEM768 | 792.4 / 736.8 | 1,262 / 1,357 | 1,165 / 1,221 | 1,831 / 2,465 / 9.5 | 1,524 / 1,588 / 2,289 / 10.5 |
| T2 D-new, X25519 (S1 cells) | 759.9 / 646.6 | 1,316 / 1,547 | 655 / 615 (1,371 / 1,628 in runs above 1,000/s) | 754 / 1,356 / 9 | 1,455 / 1,519 / 2,179 / 10 |
| T2 D-new, X25519MLKEM768 (S1 cells) | 898.0 / 761.8 | 1,114 / 1,313 | 1,020 / 1,274 (1,136 / 1,321 in runs above 1,000/s) | 1,842 / 2,444 / 9 | 1,455 / 1,519 / 2,191 / 10 |

Sources: `ac3-202612041506/summary.json` (T1 P0 cells), `ac3-202612041605/summary.json` (T2 P0 S1 cells), keys `full_handshake_cpu_us_per_connection`, `full_handshakes_per_second` and `tls_server_hellos` (`openssl s_time -new` and `run_full_handshakes (ALPN h2)` rows).

- **What post-quantum adds per full handshake**, in pairs measured on the same droplets: +139.8 µs (T1, C16), +157.0 µs (T1, C256), +138.1 µs and +115.2 µs (T2/S1, C16 and C256), +103.6 µs and +154.1 µs (T2/S100); that is +16-27%. In bytes, +1,088 TLS bytes from the server (the ML-KEM-768 ciphertext) and +1,088-1,174 bytes on the wire. The client's bytes do not change, because the clients offered both key shares in both settings.
- **D-new against D-old:** with X25519, 0.62 and 0.57 times D-old's CPU per full handshake (1.6 and 1.7 times the handshakes per vCPU, AC1: about 1.7); with X25519MLKEM768, 0.76 and 0.73 times (1.3 and 1.4 times). Beryl still writes its server flight as 8-9.5 TCP segments where OpenSSL uses 3 (AC1 finding 2), about 340 bytes more framing per handshake.
- **The T2 handshake runs are bimodal.** In 4-8 of 15 runs per T2 cell, the 16 handshake processes completed only about 450-750 handshakes per second, with either group; the other runs reached 1,000-1,760. The low runs are mostly the first three or four runs on pairs 1 and 2, with both groups, so the group does not cause them; the cause is not resolved. The client-clock medians therefore understate T2's handshake rate, and the CPU per handshake, which moves by about 10% between the two modes, is the figure to compare. `ac3-202612041605/summary.json` has every run.
- T2's full handshake costs 25-107 µs more than T1's on the same group (S1 cells against T1 cells, different sessions), consistent with the HTTP/2 connection preface, SETTINGS exchange and per-connection setup (three fibers, the 64 KiB read buffer).

## Memory per idle connection (`ac3-202612041753`)

Each cell holds keep-alive connections that each completed a full handshake and one request (an HTTP/2 GET for T2), opened in batches of 250 while the target keeps more than 32 MiB available; bytes per connection are (reading at the level - reading at level 0) / connections held; three droplets per cell, medians.

{{IDLE}}

| Cell | Level each droplet reached | How it stopped |
|---|---|---|
| T2 X25519MLKEM768 | 1,000 on all three; 1,500 opened, then killed | The batch to 1,500 left the target above the floor, the next batch pushed it below; the out-of-memory killer ended the server on all three droplets at 18:12:23-18:12:55 UTC (`pairs/pair*/target-service-journal.txt`, 276 MB peak). The holder's last line shows 1,669 connections held. No 1,500 reading. |
| T2 X25519 | stopped at 1,500 on pairs 1 and 2 (MemAvailable 31.7-32.4 MB); pair 3 killed after 1,500 (18:41:18 UTC) | |
| T1 X25519MLKEM768 | stopped at 3,500 on all three (MemAvailable 18.0-19.8 MB) | |

- **HTTP/2 doubles the idle cost of a connection:** 161,792-165,794 bytes of process memory against 80,912 for HTTP/1.1 over TLS on the same server, and 179,532-184,742 against 88,785 for the whole machine. That puts the 512 MB droplet's room at about 1,500 idle HTTP/2 connections (where the holder stopped) against 3,500 for HTTP/1.1.
- **Where the extra 81-85 KB goes (from the code, not measured):** `Amber::HTTP2::ServeConnection` allocates a 65,536-byte read buffer per connection (`READ_BUFFER_BYTESIZE`, `serve_connection.cr` line 40, allocated at line 325) and spawns a writer and a watchdog fiber beside the reader (lines 147-148). The buffer alone would account for about three quarters of the difference (65,536 of 84,882 bytes).
- **X25519MLKEM768 costs about 4 KB more per idle HTTP/2 connection** than X25519 (165,794 against 161,792 bytes).
- **HTTP/1.1 on `DualProtocolServer` costs 80,912 bytes per idle TLS connection;** AC1 measured 62,296 bytes with the standard library's server and X25519. The two differ in server and group, so this card cannot split the 18.6 KB between them.
- Kernel memory is unchanged by the protocol: 0 bytes of TCP buffer and about 4.1-5.5 KB of slab per idle connection.

## The 256 x 100 collapse

| Cell | Runs kept | Median req/s | p50 | p99 | CPU µs/req | Peak RssAnon |
|---|---:|---:|---:|---:|---:|---:|
| T2 P1 C256 S10 X25519MLKEM768 (`ac3-202612041401`) | 15/15 | 12,584 | 177 ms | 366 ms | 70.2 | 104.1 MiB |
| T2 P1 C256 S100 X25519MLKEM768 | 3/15 | 2,489 | 9.7 s | 14.7 s | 153.4 | 268.8 MiB |
| T2 P1 C256 S100 X25519 | 5/15 | 2,605 | 9.8 s | 15.2 s | 138.7 | 267.4 MiB |
| T2 P2 C256 S100, each group (`ac3-202612041631`) | 6/15, 7/15 | 2,881, 2,849 | 5.5-5.6 s | 14.9-16.7 s | 100.9-107.9 | 268.7-268.9 MiB |
| T2c P1 C256 S100 (cleartext, `ac3-202612041700`) | 7/15 | 3,133 | 6.4 s | 19.4 s | 112.2 | 267.2 MiB |
| T2 P0 C256 S100, each group (`ac3-202612041605`) | 15/15, 14/15 | 63,612, 62,702 | 355-363 ms | 806-814 ms | 11.4-11.8 | 249.4-249.8 MiB |

What the raw files show:
- **Every lost run is the server killed for running out of memory.** 47 of the 48 failed runs' `ERROR.txt` show the post-run reading found no server process (`@pid 0`); the 48th lost its ssh connection at 15:15:38 UTC, while the kernel killed the server (15:15:37 in `ac3-202612041401/pairs/pair2/target-service-journal.txt`). The target's journal records `A process of this unit has been killed by the OOM killer` at those times (for example `ac3-202612041401/pairs/pair1/target-service-journal.txt`, 14:22:07 UTC, the first S100 run). The harness restarts the server for the next cell, so the remaining runs on that droplet measured a server that had survived.
- **Why it runs out:** the benchmark server advertises `SETTINGS_MAX_CONCURRENT_STREAMS` 256 per connection (the harness sets it; Amber's default, 100, would admit the same 100 streams h2load opens) and has no limit across connections, so h2load's 100 streams on each of 256 connections are all admitted: 25,600 requests in flight, each served by its own fiber (`serve_connection.cr` line 366). Against the 10-stream cell (2,560 in flight, 104.1 MiB) the 100-stream cell holds 164.7 MiB more for 23,040 more requests in flight, about 7.3 KiB per in-flight request before its body. The 512 MB droplet has about 300 MB available, so P1's 21 KB of allocation per request (against P0's 4 KB) pushes the heap past it.
- **The runs that survive are slow because they are full:** CPU per request doubles (138.7-153.4 µs against 70.2 µs), consistent with the collector marking a heap 2.6 times larger, and each request waits behind 25,600 others (p50 about 10 s at about 2,500 req/s, which is Little's law for 25,600 in flight). The h2load reports show requests completing up to 34 s after they were sent (`pair1-run1/h2load.txt`).
- **P0 survives the same load** (14-15 of 15 runs) at 250 MiB, because an empty-body request allocates 4 KB and finishes quickly; it is still slow (p50 355 ms) and memory sits within 50 MB of the droplet's limit.
- **Follow-up (an Amber card):** give `Amber::HTTP2::ServeConnection` a server-wide limit on streams in flight with back-pressure (stop reading new HEADERS, or refuse new streams with `REFUSED_STREAM`, once the limit is reached), and size the default from memory: at about 7.3 KiB per stream plus its request, a 512 MB droplet should admit a few thousand at once. Amber's per-connection default is already 100 (RFC 9113's recommended minimum), which admits the same 25,600 here, so only a cross-connection limit protects the server from many connections. The 10-stream cells (2,560 in flight) already give the best schema-JSON throughput at 256 connections.

## HPACK: dynamic table 4,096 bytes against 0 (`ac3-202612041605`, `ac3-202612041700`)

| Cell (X25519MLKEM768, P0) | Table | Median req/s | CPU µs/req | Out B/reply (wire) | In B/request (wire) | h2load header savings |
|---|---:|---:|---:|---:|---:|---:|
| C16 S10 | 4,096 | 79,737 | 11.1 | 35.8 | 35.8 | 93.6% |
| C16 S10 | 0 | 75,884 | 11.9 | 47.8 | 65.8 | 68.1% |
| C256 S10 | 4,096 | 72,312 | 12.3 | 38.3 | 37.0 | 93.6% |
| C256 S10 | 0 | 67,497 | 13.2 | 50.6 | 67.0 | 68.1% |
| C16 S100 trimmed | 4,096 | 100,233 | 8.9 | 13.3 | 29.1 | 92.0% |
| C16 S100 trimmed | 0 | 93,133 | 9.7 | 16.4 | 59.5 | 80.0% |

Turning the dynamic table off costs 7-9% more CPU per reply, 23-34% more bytes out and 1.8-2.0 times the bytes in, and saves only the table's memory (4,096 bytes each way per connection, 8 KB at most). Keep the default 4,096 for health checks too.

## The smallest reply (PLAN section 6)

Bytes per reply from the target's interface counters over each run (`wire.json`, which include the 14-byte Ethernet header), plus 24 bytes per packet for preamble, frame check sequence and inter-frame gap ("with framing", as section 6 counts):

| Cell | Replies per packet | Out B/reply | With framing | Section 6 |
|---|---:|---:|---:|---:|
| T2 P0 C16 S1, untrimmed (`ac3-202612041605`) | 1.0 | 115.0 | 139.0 | 122 |
| T2c P0 C16 S1, untrimmed, cleartext (`ac3-202612041700`) | 1.0 | 93.0 | 117.0 | 100 (122 less the 22-byte TLS record) |
| T2 P0 C16 S100, trimmed, HPACK 4,096 (`ac3-202612041700`) | about 33 | 13.3 | 14.1 | "about 11 million per second when many replies share a packet" |
| T2 P0 C16 S100, trimmed, HPACK 0 | about 33 | 16.4 | 17.2 | |
| T2 P0 C16 S100, untrimmed | about 33 | 29.8 | 30.5 | |
| T1 P0 C16 (HTTP/1.1 over TLS, `ac3-202612041506`) | 1.0 | 182.0 | 206.0 | |

- **One reply per packet:** 139 bytes, 17 more than section 6's 122. The untrimmed health check carries a 6-byte body in its own DATA frame (9-byte frame header + 6 bytes = 15) and two indexed header bytes (`content-type`, `content-length`). Its HEADERS frame and DATA frame share one TLS record, which adds exactly 22 bytes (T2 against T2c: 115.0 - 93.0). The trimmed reply (`:status 200` and `content-length: 0`, both indexed after the first reply) works out to 11 bytes of HTTP/2 and 123 bytes on the wire one per packet, one byte above section 6 because of `content-length` (derived; that cell was run only at 100 streams).
- **Many replies per packet:** the trimmed reply costs 14.1 bytes on the wire, so a 1 Gbps link carries about 8.9 million per second; the target's one vCPU served 100,233 per second.
- HTTP/1.1 over TLS sends 206 bytes per empty-body reply with framing, 1.5 times HTTP/2's 139 one per packet.

## Per-cell tables

Each session's two tables are copied from its `summary_table.md` (written by `harness/analyze.rb`). The first uses AC1's columns: "GC heap alloc B/req" is the collector's allocation per request; "Wire in/out" are bytes per request on the target's interface; the "vs T0" and "New-conn" columns are empty for AC3's cells (no T0 cells, and h2load has no keep-alive-off mode). The second adds AC3's columns: full-handshake CPU and handshakes per second (P0 cells), peak and steady RssAnon, bytes out per reply with framing, the highest one-second load-generator CPU among kept runs, and the group check against the capture.

### T1: D-new (both groups) and D-old, P0 and P1 (`ac3-202612041506`)

{{TABLE:ac3-202612041506}}

### T2 P1: schema JSON, 1, 10 and 100 streams (`ac3-202612041401`)

{{TABLE:ac3-202612041401}}

### T2 P0: empty-body GET, 1, 10 (HPACK) and 100 streams (`ac3-202612041605`)

{{TABLE:ac3-202612041605}}

### T2 P2: schema CBOR, 1 and 100 streams (`ac3-202612041631`)

{{TABLE:ac3-202612041631}}

### T2c (cleartext) P0 and P1, and the trimmed health check (`ac3-202612041700`)

{{TABLE:ac3-202612041700}}

### Load-generator comparison cells (`ac3-202612041831`)

{{TABLE:ac3-202612041831}}

Notes on these tables:
- **TLS on HTTP/2 against cleartext HTTP/2** (different sessions): P0 C16 S100 8.5-8.7 µs against 8.7 µs, P0 C256 S100 11.4-11.8 against 12.2, P1 C16 S100 46.1-47.0 against 39.9, P1 C256 S1 101.8-104.5 against 81.6. On the health check at 100 streams TLS adds nothing measurable; on schema JSON it adds 16-28%, a figure that mixes TLS with host differences between sessions.
- **HTTP/2 at one stream and 16 connections does not keep the target busy:** for schema JSON the target was 69-70% busy (`target_busy_during_load_percent`) against 90% for T1 at 16 connections, with p50 latency of 1.5 ms against 1.0 ms. A request on the HTTP/2 path passes from the reader to its stream's fiber to the writer; with only 16 requests in flight, that wait rather than the CPU likely sets the rate (not measured directly). Those cells' req/s understate the server's capacity; their CPU per request is still valid. (The empty-body cells at 16 connections leave the target partly idle on both transports: 56-74% for T2 S1, 71-74% for T1.)
- **CBOR (P2) against JSON (P1) on HTTP/2:** 69.4-69.8 µs against 88.9-91.8 µs at C16 S1 and 35.4-35.6 against 46.1-47.0 at C16 S100. These ran in different sessions, so AC4 owns the comparison.
- Memory per active connection rises with streams: peak RssAnon at P1 C16 is 14.4-14.5 MiB at 1 stream, 77 MiB at 10, 80-95 MiB at 100.

## Load-generator cost

The comparison cell (`ac3-202612041831`, one target, three runs per cell, X25519MLKEM768, P1, C256): the Premium generator alone against three Basic generators started in the same second, each driving a third of the connections, their results summed.

| Cell | Generators | req/s, median (range) | Target CPU busy during load | Generator CPU, highest one-second reading | Generator CPU, mean |
|---|---|---:|---:|---:|---:|
| T1 P1 C256 | 1 x `s-8vcpu-16gb-intel` (8 vCPU) | 16,627 (16,522-17,239) | 96.9-97.7% | 12.8-27.1% | 10.3-12.1% |
| T1 P1 C256 | 3 x `s-2vcpu-4gb` (2 vCPU each) | 16,821 (16,772-17,277) | 100% | 31.9-46.9% per generator | 16.8-28.8% |
| T2 P1 C256 S10 | 1 x `s-8vcpu-16gb-intel` | 22,296 (21,068-22,434) | 94.2-95.7% | 12.6% | 4.0-4.5% |
| T2 P1 C256 S10 | 3 x `s-2vcpu-4gb` | 21,949 (21,585-22,185) | 100% | 24.6-43.2% per generator | 10.7-25.8% |

The three Basic droplets kept the target at least 85% busy (100% during load) and matched the Premium generator's throughput within 1.6%. "Target CPU busy" over the whole run reads 82-85% for the split cells because the three generators' 60-second windows start and stop up to a second apart; during the shared load it is 100% (`target_busy_mean_percent` and `target_busy_during_load_percent` in `summary.json`).

| Generator setup | Hourly price | vCPUs |
|---|---:|---:|
| 1 x `s-8vcpu-16gb-intel` (Premium Intel) | $0.16667 | 8 |
| 3 x `s-2vcpu-4gb` (Basic) | $0.10713 | 6 |

Every session's droplets (from each `session/session.json`, `cost_by_size`; hours are droplet hours):

| Session | `s-1vcpu-512mb-10gb` (target) | `s-8vcpu-16gb-intel` (generator) | `s-4vcpu-8gb-intel` (calibration) | `s-2vcpu-4gb` (Basic generators) | Total |
|---|---|---|---|---|---:|
| `ac3-202612041401` | 3, 6.169 h, $0.0367 | 3, 6.178 h, $1.0297 | 1, 0.228 h, $0.0190 | | $1.0854 |
| `ac3-202612041503` | 1, 0.004 h, $0.0000 | 1, 0.005 h, $0.0008 | 1, 0.007 h, $0.0006 | | $0.0014 |
| `ac3-202612041506` | 3, 5.647 h, $0.0336 | 3, 5.651 h, $0.9418 | 1, 0.337 h, $0.0281 | | $1.0035 |
| `ac3-202612041605` | 3, 7.280 h, $0.0432 | 3, 7.279 h, $1.2131 | 1, 0.424 h, $0.0353 | | $1.2916 |
| `ac3-202612041631` | 3, 4.049 h, $0.0240 | 3, 4.054 h, $0.6757 | 1, 0.217 h, $0.0181 | | $0.7178 |
| `ac3-202612041700` | 3, 5.161 h, $0.0306 | 3, 5.166 h, $0.8609 | 1, 0.276 h, $0.0230 | | $0.9145 |
| `ac3-202612041753` | 3, 3.852 h, $0.0229 | 3, 3.867 h, $0.6445 | 1, 0.291 h, $0.0242 | | $0.6916 |
| `ac3-202612041831` | 1, 0.451 h, $0.0027 | 1, 0.454 h, $0.0757 | 1, 0.186 h, $0.0155 | 3, 1.355 h, $0.0484 | $0.1423 |
| **Measured sessions** | 20, 32.613 h, $0.1937 | 20, 32.654 h, $5.4422 | 8, 1.966 h, $0.1638 | 3, 1.355 h, $0.0484 | **$5.8481** |
| Smoke sessions and attempt (`smoke/`, `../attempts/AC3-smoke1-202612041246`) | | | | | $0.4048 |
| **Card total** | | | | | **$6.2529** |

**Recommendation:** use three `s-2vcpu-4gb` Basic droplets per pair as the load generator for future single-vCPU cells. They saturated the target at the same throughput, their busiest one-second reading was 47% (under the 70% exclusion line), and they cost $0.10713 an hour against $0.16667: in this card the generators were 93% of the bill ($5.44 of $5.85), so the switch would have saved about $1.94 (36% of the generator cost). Two caveats keep the Premium droplet as the builder: the session builds the binaries and HTTP/2 tools on the first generator, and the idle-connection holder and full-handshake clients have not been tried on a 2-vCPU droplet; keep one larger droplet for building, or build once and copy, before moving every cell over. Two Basic generators were not tried (each would run near 70% at its peak).

## Paper trail (PLAN section 10)

- **environment.json:** present in every run that completed (774 of 822 throughput run folders across the measured sessions); the 48 without one are the runs ended by the out-of-memory killer, each with its `ERROR.txt`. Every idle folder has one.
- **Raw outputs:** in each run folder, as AC1 (`load.json` from oha or `h2load.txt` with `load.json` derived from it, `cpu.json`, `proc_stat.tsv`, `loadgen_proc_stat.tsv`, `smaps.tsv`, `gc.tsv`, `sockstat.tsv`, `slab.txt`, `alloc.json`, `per_connection.json`, `wire.json`, `snapshots.json`; `tls_probe.txt` and `http2_probe.txt` in first runs; `full_handshake/` with each client's output). Profiles: `pair*-profile/perf.svg`, `perf.folded`, `perf.txt.gz`. Packet captures: `sample.pcap` (every run) and the connection-setup captures over 1 MB (`tls_handshakes.pcap`) are archived gzipped in the vault, `reports/amber-capacity-2026-12-03/AC3/pcaps/<session>/...`; `pcap_manifest.sha256` lists each original's sha256 (moved by `harness/archive_pcaps.rb ../AC3 <vault>/AC3/pcaps --handshakes-over 1000000`). The 43 smaller connection-setup captures are in the release archive.
- **Commit:** every session ran at `da981acfecf320dbb026579f99ade1a922479328` (`session/session.json` `amber_commit`), with one D-new binary across all sessions (`schema_contract_http_server-dnew` sha256 `0b2f05e85a265e59aed7e08c98a6fbc2a4b5d84167f657c93b8d44932d018468`) and D-old `97d75c7a64fb7f98e56375d1d8cb46081c282bee326c716e0949df6280e5e2d7` (`build/<binary>/binaries.sha256`). Profiles ran the `-profile` builds listed beside them.
- **Link proof:** `build/dnew/link-needed.txt` lists libc, libm, libgcc_s and ld-linux only, and `link-symbol-families.tsv` shows 0 pcre2, SSL, OpenSSL, EVP and yaml imports; D-old needs libssl3, libcrypto3, libyaml, libz and libpcre2-8, as in AC1.
- **Rerun one cell with one command** (from `benchmarks/digitalocean/round28/harness` at `da981acf`):

  ```sh
  /usr/bin/ruby round28.rb session cells/AC3-t2-p1.json     # or -t1, -t2-p0, -t2-p2, -t2c-smallest, -idle, -loadgen-cost-3xs-2vcpu-4gb
  /usr/bin/ruby analyze.rb ../AC3/<session id>
  /usr/bin/ruby profile_buckets.rb ../AC3/<session id> --detail   # P1 sessions: the cost buckets below
  ```

  `cells/make_ac3_cells.rb` regenerates the cells files.
- **Droplet creation and destruction:** each `session/session.json` `timeline` holds a `created droplet ... id=...` line per droplet, `calibration droplet destroyed`, `destroying droplets tagged amber-capacity-<session>` and the cleanup check; `ac3-202612041503`'s timeline ends with the droplet-limit error and its cleanup.
- **doctl after each session:** `<session>/cleanup/doctl-after.txt` shows `doctl compute droplet list --tag-name amber-capacity-<session>` with no droplets and no VPC left, for all eight sessions.

## Exclusions

`analyze.rb` excludes a run only for a recorded reason (steal above 10% for more than 5 s, a non-2xx or client error, load-generator CPU above 70%, a missing file). In these sessions the only reason that fired is a failed run: the server was killed by the out-of-memory killer during the run, so the post-run reading found no process. That happened in 48 runs: 22 in `ac3-202612041401` (T2 P1 C256 S100, 12 and 10), 17 in `ac3-202612041631` (T2 P2 C256 S100, 9 and 8), 8 in `ac3-202612041700` (T2c P1 C256 S100) and 1 in `ac3-202612041605` (T2 P0 C256 S100 X25519). Each stays in its session's `summary.json` with its reason. No run was excluded for steal (mean steal at most 0.13% in any kept run) or for load-generator CPU (the highest one-second reading among kept runs was 46.9%, a Basic generator in the comparison cell). Three profiling runs produced no profile: two of T2/P1/C256/S1/X25519 (h2load's per-request log was missing, `pair1-profile/ERROR.txt`, `pair2-profile/ERROR.txt`) and the S100 cells (the server was out of memory; `perf record` failed with 244).

## Predictions (PLAN section 9)

| Prediction | Outcome |
|---|---|
| H3: HTTP/2 with 10 or more streams per connection raises throughput per connection and lowers memory per active client against T1 | **Throughput confirmed, memory refuted.** At 16 connections, schema JSON rises from 14,200 req/s (T1) to 18,021 at 10 streams and 19,024 at 100, and CPU per request falls from 62.9 to 52.6 and 46.1 µs; on one droplet at 256 connections, 16,627 against 22,296 req/s. But memory rises: peak RssAnon per active connection goes from 29.8 MiB at 16 T1 connections to 77.1 MiB at 16 T2 connections with 10 streams, and an idle HTTP/2 connection costs twice an idle HTTP/1.1 one (165.8 against 80.9 KB). Follow-ups: the per-connection read buffer and the extra fibers (memory, an Amber card); a server-wide limit on streams in flight (the collapse). At one stream per connection HTTP/2 is worse than HTTP/1.1 on every measure. |
| H2 (AC1's, rechecked): D-new matches or beats D-old on CPU per request at T1 | Holds with both groups: 0.77-0.82 times D-old's CPU per request. |
| H1, H4, H5, H6 | Not tested here (no T0 cells; CBOR against JSON is AC4's; route tables AC1's; game capacity AC5's). |

## Where to look for more speed

`perf record -g` at 99 Hz for 20 s on the target during a separate P1 run at 256 connections (one per cell and droplet), folded by FlameGraph. `harness/profile_buckets.rb` charges each sampled stack to one bucket by walking from the leaf toward the root and taking the first frame that names a bucket (frames that name no work, such as `*Hash`, `[libc.so.6]` or a mutex, are passed over; a stack with no naming frame is "unattributed"). It read these 16 files:

- `ac3-202612041401/T2-Dnew-P1-C256-S1-R1002-KXmlkem/pair{1,2,3}-profile/perf.folded`
- `ac3-202612041401/T2-Dnew-P1-C256-S1-R1002-KXx25519/pair3-profile/perf.folded`
- `ac3-202612041401/T2-Dnew-P1-C256-S10-R1002-KXmlkem/pair{1,2,3}-profile/perf.folded`
- `ac3-202612041401/T2-Dnew-P1-C256-S10-R1002-KXx25519/pair{1,2,3}-profile/perf.folded`
- `ac3-202612041506/T1-Dnew-P1-C256-R1002-KXmlkem/pair{1,2,3}-profile/perf.folded`
- `ac3-202612041506/T1-Dnew-P1-C256-R1002-KXx25519/pair{1,2,3}-profile/perf.folded`

and the D-old cell `ac3-202612041506/T1-Dold-P1-C256-R1002-KXx25519/pair{1,2,3}-profile/perf.folded` for reference. Output: `profile_buckets.md` (with `--detail`, the naming frames inside each bucket) and `profile_buckets.json` in this folder.

Share of the target's CPU, median over three droplets, and the same share as µs of the cell's measured CPU per request (the profile is a separate run, so the µs column is an estimate):

{{BUCKETS}}

**Ranked, for the HTTP/2 path Amber would serve (T2, 10 streams, X25519MLKEM768), with the change for each:**

1. **Allocation and garbage collection: 43.5% (about 30.5 µs per request; 25.1% and 18.4 µs on HTTP/1.1).** `GC_mark_from` alone is 12.3%; allocation (`GC_malloc_kind`, `GC_generic_malloc_many`) about 8%. The HTTP/2 path allocates 20.9 KB per schema-JSON request against 16.6 KB on HTTP/1.1, and 4.45 KB against 1.52 KB per health check (`alloc_bytes_per_request`). Changes: reuse per-stream request, header and response objects across streams (Amber already has `http2/response_pool.cr`; extend it to the request side and the stream itself); remove the 4 KiB block per request that AC0 traced to the query-string scan (#1496, 5.26 KB per request); and shrink the live heap the collector marks, which per-connection buffers and fibers inflate (item 5 of the memory list below).
2. **JSON, CBOR and schema validation: 18.6% (about 13.1 µs).** The naming frames are `Amber::Schema::Definition#validate` and `#validate_fields` (3.5-3.6% each, with hash lookups under them), the JSON lexer (`consume_string`, `next_token`, about 5%) and `respond_with`. The schema builds a `JSON::Any` tree and then validates and coerces field by field through hashes (`JSON::Any#clone`, `TypeCoercion.coerce` appear). Change: generate a typed decoder per schema at compile time that validates while it parses, with no intermediate `JSON::Any` and no per-field hash lookups.
3. **Kernel network path: 9.3% (about 6.5 µs; 28.3% and 20.8 µs on HTTP/1.1).** HTTP/2 already batches replies into fewer packets (0.23 packets per reply at 10 streams against 1.0 on HTTP/1.1). For HTTP/1.1, write each response, headers and body, as one TLS record in one `write` (AC1 found Beryl sending a record header as its own TCP segment), and read with fewer, larger `read` calls.
4. **HTTP/2 framing and streams: 7.8% (about 5.5 µs).** `ServeConnection#receive`, `Mica::HTTP2::Connection#handle_frame`, `remember_closed` (a hash of closed streams, updated per stream), `RequestBody#read` under a `Sync::Mutex`, and the writer handoff. Changes: hand frames to the stream without a mutex per read, keep closed-stream records in a fixed ring instead of a growing hash, and let the reader write small replies directly when the writer is idle instead of waking another fiber (this handoff is also the likely cause of HTTP/2's latency at one stream).
5. **Unattributed: 7.3%.** Stacks perf could not walk past libc (`memcpy` and the like) or an anonymous closure. Building the profiling binary with frame pointers kept would place them.
6. **Amber pipeline and controller: 3.8%** (`Amber::Pipe::Pipeline#call` with hash lookups under it). The hash lookups under `Pipeline#call` are the target: resolve each route's pipeline once at boot.
7. **Fibers and scheduling: 2.5%** (3.7% at X25519); 6.3% at one stream per connection, where every request crosses three fibers. Fewer fibers per connection (merge the watchdog into the reader's timeouts) reduces both this and memory.
8. **HTTP request and header objects: 1.9%; TLS record work: 1.8% (10.9% on HTTP/1.1, where Beryl's AES-GCM runs `encrypt_counter_singles`, its one-block path, for small records); routing: 1.4%; HPACK: 0.6%.** Small now. For HTTP/1.1's TLS share, encrypting small records on Beryl's grouped AES-GCM path is the change to try.
9. **ML-KEM and X25519: 0.0% of steady-state CPU.** Key exchange runs once per connection; its cost is the 104-157 µs per full handshake above, which matters only for workloads that open a new connection per request.

**Memory, ranked by what it costs on the 512 MB droplet:**

1. **Requests in flight, about 7.3 KiB each before their bodies,** with no server-wide limit: 25,600 at once kills the server (the collapse). Change: a server-wide stream limit with back-pressure.
2. **The idle HTTP/2 connection, about 162-166 KB** against 81 KB for HTTP/1.1: a 64 KiB read buffer allocated per connection and two extra fibers. Change: read into a pooled buffer sized to the frame being read (16,384 bytes is the default maximum frame size), return it when the connection goes idle, and merge the watchdog fiber into the reader. That would bring the droplet from about 1,500 to near 3,000 idle HTTP/2 connections.
3. **The HTTP/1.1 connection on `DualProtocolServer`, 81 KB,** against 62 KB with the standard library server in AC1: worth a look once item 2 is done, since an Amber app serves HTTP/1.1 through this server.
4. **Per-request allocation, 20.9 KB on HTTP/2,** which drives both the collector's CPU (item 1 above) and the heap's size under load.
