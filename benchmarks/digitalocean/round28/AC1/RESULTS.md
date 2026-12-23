# Round 28, card AC1: encryption on, the old dependency chain against Beryl and Mica

Plan: vault `agent_resources/plans/amber-capacity-2026-12-03/PLAN.md`, section 7, "AC1". Run on 2026-12-03 on DigitalOcean nyc1. The raw files this page names (`summary.json`, `session.json`, every run folder) are in a release archive: `/usr/bin/ruby ../harness/fetch_raw_results.rb` puts them back ([where the results live](../harness/README.md#where-the-results-live)).

## Result

1. **TLS 1.3 with keep-alive costs Amber 10-14% of plain-HTTP throughput on Beryl at 16 connections** (P0 to P3), and 8-29% on OpenSSL. H1 (10-35%) holds.
2. **Beryl, the new chain's TLS, beats OpenSSL on every TLS cell.** CPU per request at T1 is 5-21% lower. A full TLS 1.3 handshake costs 673 µs of server CPU against 1,129-1,158 µs, so one vCPU completes about 1.7 times as many (medians of 1,393-1,410 per second against 801-831, from the clients' own clocks). Peak memory at 256 busy connections (median of runs) is 35-43 MiB against 68-84 MiB, about 1.9 times less; In these four sessions OpenSSL's peak at 256 connections swings by up to 34 MiB between runs (66-100 MiB at P0), Beryl's by under 2 MiB.
3. **The gain comes from Beryl, not the compiler.** The attribution cell (stock Crystal with Beryl) lands within 2% of D-new on CPU per request at P1, and its median peak memory at 256 connections is 47.0 MiB against D-new's 43.3 and OpenSSL's 83.5. (The attribution binary still links libssl and libcrypto through the standard library, which accounts for part of its extra 4 MiB; it serves TLS through Beryl.)
4. **At 1,000 held idle connections, each costs 36.7-39.4 KiB of process memory in plain HTTP, 60.8 KiB with Beryl and 87.7 KiB with OpenSSL.** TLS adds 24.1 KiB per connection on Beryl and 48.3 KiB on OpenSSL, so H2's "about 8 KiB" is three times too low for Beryl and six for OpenSSL. Keeping a 32,768 kB reserve, a 512 MB droplet has room for about 5,700-6,050 plain, 3,900-4,300 Beryl or 2,750-2,850 OpenSSL idle connections, so Beryl holds about 1.4 times as many idle TLS connections as OpenSSL (derivation in the idle section). The 10,000 and 50,000 levels are out of reach on this size.
5. **Memory holds steady under 30 minutes of load.** Anonymous memory in the last five minutes equals the first five within 30 KB on all three droplets (21-25 million requests each, all 200).
6. **1,000 shadowed routes cost 1.7 MB at rest and no lookup time; 10,000 routes cost 21 MB at rest, 27-28 MiB at peak, and 14% CPU per request at P1.** H5 holds for pruning; the large table's CPU cost is a finding.

**Done-test** (PLAN section 7, AC1):

| Requirement | Status |
|---|---|
| For every cell: req/s (median and range), CPU µs per request, allocation per request, memory per connection, bytes on the wire each way, encryption cost as % of T0 | Met for the 32 throughput cells (P0-P3), the attribution cells, the route cells and the soak (tables below). Allocation is the GC heap's allocation per request (Boehm `GC_get_total_bytes`); allocations outside the GC heap (OpenSSL's own `malloc`) are not in that column and show up in the memory columns instead. Memory per connection comes from the idle cells (held connections) and from peak RSS at 256 busy connections. |
| Idle memory at 1,000, 10,000 and 50,000 connections, T0 and T1 | Partly met. The 1,000 level is measured for all four cells on three droplets each. 10,000 and 50,000 cannot be held on the 512 MB target: the harness stops opening at its memory floor between 3,000 and 6,250 connections (in steps of 250), and the capacity each cost implies is derived in the idle section. |
| Handshake runs | Met: new-connection runs (oha, every cell; 96-100% of them resumed in the payload sessions) and full handshakes (`openssl s_time -new`, T1 P0 cells), with packet captures of each. |
| R1002, R-pruned and R10k at T1/D-new/P1 | Met, with P0 as well. R-pruned is R1002 measured against R1002D1000 (R1002 plus 1,000 shadowed routes that AC2's audit would remove). |
| One 30-minute T1/D-new/P1/C256 run sampling RssAnon | Met on all three pairs, sampled every second, reported every 10 s. |
| Link proof for every binary | Met for D-new, D-old and the attribution binary (section "Link proof"). |

## Sessions

| Session | What ran | Pairs | Runs kept | Droplet cost |
|---|---|---:|---|---:|
| `ac1-202612032002` | P1: T0/T1 x D-old/D-new x C16/C256, plus the attribution cells (D-old + Beryl) | 3 | 121/150 | $0.90 |
| `ac1-202612032035` | P2: T0/T1 x D-old/D-new x C16/C256 | 3 | 109/120 | $0.69 |
| `ac1-202612032143` | P0: T0/T1 x D-old/D-new x C16/C256, with full handshakes | 3 | 111/120 | $0.73 |
| `ac1-202612032200` | P3: T0/T1 x D-old/D-new x C16/C256 | 3 | 119/120 | $0.64 |
| `ac1-202612032033` | route tables (R1002, R1002D1000, R10k) at T1/D-new, P0 and P1, C256 | 3 | 88/90 | $0.64 |
| `ac1-202612032149` | idle connections (T0/T1 x D-old/D-new) and the 30-minute soak | 3 | 3/3 soak runs; idle cells: every pair | $0.51 |

The P1 and P2 sessions and the route session ran at commit 5ae50360; the P0, P3 and idle-soak sessions ran at 89862551. Between them, review 1's fixes (ca5cbd94) changed the OpenSSL listener to issue one session ticket (it sent two before, Beryl sends one), and replaced the idle-connection holder. `ac1-202612032033`'s idle cells used the old holder, which drove one target out of memory; they are superseded by `ac1-202612032149` and kept only as a record.

Cell names follow PLAN section 3:
- T0 is plain HTTP/1.1; T1 is HTTPS, TLS 1.3 only.
- D-old is stock Crystal 1.22.3 with OpenSSL (Ubuntu libssl3) through the standard library's `HTTP::Server#bind_tls`. D-new is crystal-alpha 1.22.3-incremental-8_2 with Amber's own Beryl listener (`amber/tls`). `dmid` is the attribution build: stock Crystal 1.22.3 with Beryl.
- P0 is an empty-body GET on a filler route; P1 is schema JSON; P2 is schema CBOR; P3 is COSE.
- C16 and C256 are 16 and 256 keep-alive connections; R1002 is 1,000 filler routes plus the measured routes.

Both TLS chains run with the same core settings: TLS 1.3 only, AES-128-GCM first, X25519 first, one session ticket per handshake (P0, P3 and idle-soak sessions), `TCP_NODELAY`, the handshake inside the connection's fiber. Every TLS run's probe confirms the server refuses TLS 1.2, and every captured handshake negotiated AES-128-GCM and X25519. Known differences that remain: Beryl offers ALPN `http/1.1` and the OpenSSL context offers none; the standard library's OpenSSL server sets `RELEASE_BUFFERS` and keeps OpenSSL's server session cache; both listeners use the default listen backlog (128), not PLAN 11a's 4,096. None of these is expected to change a conclusion here; each is a candidate for AC6's tuned configurations.

Columns: "vs T0" compares T1 with the same binary's T0 cell. CPU µs per request is the server's user+system CPU over the measured 60 s divided by completed requests. "New-conn CPU" is a second run that opens a new connection per request; with TLS it is mostly a *resumed* handshake, because oha's TLS client resumes sessions. In the P0-P3 sessions 96-100% of the captured new-connection ServerHellos carry `pre_shared_key`; in the route session the share is 97% for R1002 but 67% for R1002D1000 and 62% for R10k, so the route table's New-conn column mixes full and resumed handshakes and its cells cannot be compared on it. "Full TLS handshake" is measured separately with 16 concurrent `openssl s_time -new` clients, each doing a full handshake plus one GET.

## Throughput, CPU and memory per cell

### P0: empty-body GET (`ac1-202612032143`)

| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T0-Dnew-P0-C16-R1002-dnew | 14/15 | 36,505 | 31,358-42,325 | 0.399 | 1.736 | 25.8 |  |  | 1,522 | 207/160 | 107.1 | n/a | 16.9 (16.8-17.3) |
| T0-Dnew-P0-C256-R1002-dnew | 14/15 | 30,752 | 26,664-34,541 | 7.666 | 18.569 | 30.9 |  |  | 1,535 | 207/160 | 129.7 | n/a | 35.2 (31.3-37.8) |
| T0-Dold-P0-C16-R1002-dold | 15/15 | 37,603 | 31,936-44,915 | 0.390 | 1.612 | 25.3 |  |  | 1,522 | 207/160 | 111.1 | n/a | 18.0 (17.9-18.1) |
| T0-Dold-P0-C256-R1002-dold | 13/15 | 28,627 | 25,784-35,130 | 8.186 | 19.167 | 33.0 |  |  | 1,536 | 207/160 | 143.9 | n/a | 40.2 (38.9-49.4) |
| T1-Dnew-P0-C16-R1002-dnew | 14/15 | 32,183 | 27,813-37,719 | 0.447 | 2.024 | 29.3 | +13.7% | -11.8% | 1,522 | 229/182 | 627.9 | 674.2 | 15.8 (15.4-16.2) |
| T1-Dnew-P0-C256-R1002-dnew | 13/15 | 25,020 | 22,032-28,862 | 9.527 | 22.697 | 37.8 | +22.6% | -18.6% | 1,538 | 229/182 | 607.1 | 672.7 | 35.4 (34.3-35.9) |
| T1-Dold-P0-C16-R1002-dold | 14/15 | 26,593 | 22,131-32,431 | 0.552 | 2.497 | 36.1 | +42.6% | -29.3% | 1,523 | 229/182 | 830.2 | 1157.6 | 22.8 (21.8-23.1) |
| T1-Dold-P0-C256-R1002-dold | 14/15 | 20,904 | 17,609-24,228 | 10.968 | 27.867 | 44.7 | +35.5% | -27.0% | 1,549 | 229/182 | 875.8 | 1129.3 | 68.3 (66.1-99.9) |

### P1: schema JSON (`ac1-202612032002`, binaries before the one-ticket fix)

| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T0-Dnew-P1-C16-R1002-dnew | 10/15 | 11,855 | 9,292-13,877 | 1.068 | 4.501 | 74.8 |  |  | 16,582 | 530/298 | 222.2 | n/a | 17.2 (17.1-17.5) |
| T0-Dnew-P1-C256-R1002-dnew | 14/15 | 10,554 | 7,585-13,824 | 22.571 | 59.118 | 89.5 |  |  | 16,620 | 530/302 | 190.8 | n/a | 50.4 (45.3-52.4) |
| T0-Dold-P1-C16-R1002-dold | 10/15 | 10,591 | 8,133-15,948 | 1.178 | 4.969 | 78.5 |  |  | 16,582 | 530/298 | 216.6 | n/a | 18.3 (18.1-18.4) |
| T0-Dold-P1-C256-R1002-dold | 12/15 | 9,800 | 6,973-13,008 | 24.468 | 63.428 | 96.6 |  |  | 16,623 | 530/302 | 182.9 | n/a | 53.3 (48.0-55.6) |
| T1-Dnew-P1-C16-R1002-dnew | 11/15 | 10,249 | 7,726-12,586 | 1.211 | 5.097 | 88.1 | +17.7% | -13.5% | 16,582 | 552/320 | 832.1 | n/a | 16.0 (15.8-16.3) |
| T1-Dnew-P1-C256-R1002-dnew | 13/15 | 10,291 | 7,088-11,425 | 23.270 | 59.080 | 91.6 | +2.4% | -2.5% | 16,619 | 553/324 | 726.6 | n/a | 43.3 (42.4-44.3) |
| T1-Dold-P1-C16-R1002-dmid | 11/15 | 9,690 | 7,938-13,503 | 1.237 | 5.623 | 89.5 |  |  | 16,583 | 552/320 | 750.2 | n/a | 18.7 (18.4-18.9) |
| T1-Dold-P1-C16-R1002-dold | 13/15 | 9,764 | 7,410-12,846 | 1.398 | 5.096 | 98.3 | +25.2% | -7.8% | 16,584 | 552/320 | 1102.0 | n/a | 27.1 (26.9-27.5) |
| T1-Dold-P1-C256-R1002-dmid | 14/15 | 10,483 | 6,899-12,079 | 22.412 | 59.150 | 90.3 |  |  | 16,619 | 553/324 | 670.0 | n/a | 47.0 (38.3-47.5) |
| T1-Dold-P1-C256-R1002-dold | 13/15 | 8,111 | 5,925-10,842 | 28.762 | 78.630 | 115.4 | +19.4% | -17.2% | 16,650 | 553/331 | 1139.9 | n/a | 83.5 (71.1-100.8) |

### P2: schema CBOR (`ac1-202612032035`, binaries before the one-ticket fix)

| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T0-Dnew-P2-C16-R1002-dnew | 11/15 | 14,989 | 4,539-16,575 | 0.883 | 3.483 | 64.4 |  |  | 14,772 | 496/280 | 183.6 | n/a | 17.1 (16.9-17.3) |
| T0-Dnew-P2-C256-R1002-dnew | 14/15 | 13,608 | 11,362-15,795 | 17.648 | 43.396 | 70.0 |  |  | 14,802 | 496/281 | 170.7 | n/a | 46.0 (39.9-49.1) |
| T0-Dold-P2-C16-R1002-dold | 13/15 | 15,089 | 6,756-16,949 | 0.857 | 3.654 | 64.0 |  |  | 14,772 | 496/280 | 186.3 | n/a | 18.3 (18.1-18.6) |
| T0-Dold-P2-C256-R1002-dold | 15/15 | 13,071 | 11,138-14,559 | 18.346 | 45.395 | 72.2 |  |  | 14,803 | 496/282 | 153.8 | n/a | 46.8 (40.8-52.1) |
| T1-Dnew-P2-C16-R1002-dnew | 14/15 | 13,006 | 4,617-15,278 | 0.998 | 3.924 | 72.8 | +13.1% | -13.2% | 14,773 | 518/302 | 748.1 | n/a | 16.0 (15.8-16.2) |
| T1-Dnew-P2-C256-R1002-dnew | 14/15 | 12,269 | 9,576-14,049 | 19.444 | 50.713 | 77.3 | +10.3% | -9.8% | 14,804 | 519/305 | 680.4 | n/a | 42.9 (42.0-43.2) |
| T1-Dold-P2-C16-R1002-dold | 14/15 | 11,972 | 4,154-14,656 | 1.131 | 4.527 | 76.3 | +19.3% | -20.7% | 14,774 | 518/302 | 901.5 | n/a | 27.0 (26.7-27.4) |
| T1-Dold-P2-C256-R1002-dold | 14/15 | 10,708 | 9,292-12,573 | 21.735 | 58.974 | 85.5 | +18.5% | -18.1% | 14,824 | 519/306 | 942.1 | n/a | 79.4 (71.9-101.5) |

### P3: COSE (`ac1-202612032200`)

| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T0-Dnew-P3-C16-R1002-dnew | 15/15 | 16,609 | 12,939-19,116 | 0.785 | 2.867 | 59.4 |  |  | 17,268 | 555/416 | 168.6 | n/a | 17.3 (16.9-17.5) |
| T0-Dnew-P3-C256-R1002-dnew | 15/15 | 14,225 | 11,401-17,894 | 16.960 | 37.222 | 67.6 |  |  | 17,297 | 555/417 | 138.1 | n/a | 48.6 (44.7-52.2) |
| T0-Dold-P3-C16-R1002-dold | 15/15 | 16,592 | 12,252-18,650 | 0.765 | 3.080 | 59.5 |  |  | 17,268 | 555/416 | 164.5 | n/a | 18.2 (17.9-18.4) |
| T0-Dold-P3-C256-R1002-dold | 15/15 | 13,488 | 10,305-16,203 | 17.758 | 40.167 | 71.1 |  |  | 17,298 | 555/417 | 140.7 | n/a | 50.2 (44.8-54.4) |
| T1-Dnew-P3-C16-R1002-dnew | 15/15 | 14,903 | 11,520-16,848 | 0.874 | 3.170 | 66.2 | +11.4% | -10.3% | 17,268 | 577/438 | 597.2 | n/a | 16.1 (15.6-16.4) |
| T1-Dnew-P3-C256-R1002-dnew | 15/15 | 13,393 | 10,822-15,762 | 17.436 | 43.305 | 71.7 | +6.1% | -5.8% | 17,298 | 578/440 | 563.0 | n/a | 43.0 (42.7-44.1) |
| T1-Dold-P3-C16-R1002-dold | 14/15 | 13,163 | 10,149-16,630 | 0.946 | 3.813 | 74.4 | +25.1% | -20.7% | 17,270 | 577/438 | 761.5 | n/a | 23.9 (23.6-27.5) |
| T1-Dold-P3-C256-R1002-dold | 15/15 | 12,209 | 9,732-13,596 | 19.588 | 49.838 | 78.2 | +10.0% | -9.5% | 17,313 | 578/441 | 750.6 | n/a | 80.5 (77.7-100.3) |

### D-old against D-new at T1 (CPU µs per request)

| Payload | Connections | D-old (OpenSSL) | D-new (Beryl) | D-new against D-old | D-old + Beryl (attribution) |
|---|---:|---:|---:|---:|---:|
| P0 | 16 | 36.1 | 29.3 | -18.8% |  |
| P0 | 256 | 44.7 | 37.8 | -15.3% |  |
| P1 | 16 | 98.3 | 88.1 | -10.4% | 89.5 |
| P1 | 256 | 115.4 | 91.6 | -20.6% | 90.3 |
| P2 | 16 | 76.3 | 72.8 | -4.6% |  |
| P2 | 256 | 85.5 | 77.3 | -9.7% |  |
| P3 | 16 | 74.4 | 66.2 | -11.1% |  |
| P3 | 256 | 78.2 | 71.7 | -8.3% |  |

## Handshakes

| Handshake (P0, 16 connections) | Beryl (D-new) | OpenSSL (D-old) |
|---|---:|---:|
| Full TLS 1.3 handshake + one GET, server CPU | 673 µs | 1,130-1,158 µs |
| Full handshakes per second on one vCPU (16 clients, median of runs, C16 and C256 cells; s_time reports whole seconds, so these read up to about 7% low) | 1,393 and 1,410 (range 1,248-1,770) | 801 and 831 (range 689-1,055) |
| The same, derived from CPU (1,000,000 / CPU µs) | about 1,490 | about 860-885 |
| Resumed handshake + one GET, server CPU (oha new-connection run) | 607-628 µs | 830-876 µs |
| Server bytes per connection, whole connection (resumed / full) | 478 / 996 | 580 / 1,098 |
| Server TCP segments per connection, whole connection (resumed / full) | 6 / 8 | 4 / 4 |
| Segments holding only a 5-byte TLS record header, per connection | 1 | 0 |

Segment and byte counts cover each connection the capture holds from the ServerHello to the server's FIN (handshake, session ticket, HTTP response and close), as medians of runs. Beryl uses 6-8 server segments per resumed connection across the payload cells (6 at P0 and P1, 8 for the attribution build, 8 at P2 and P3) and 8 per full handshake; OpenSSL uses 4 in every cell. One of Beryl's segments per connection carries nothing but a 5-byte record header, so Beryl writes at least one record header separately from its body. Beryl sends about 100 bytes *fewer* per connection than OpenSSL. Which other writes Beryl splits is not resolved by this measurement (the handshake after the ServerHello is encrypted); a Beryl change to write each flight at once is the hypothesis recorded under "Findings". The route session's captures (taken at 256 connections) hold no complete connection, so it has no segment counts.

Every captured handshake negotiated TLS 1.3, `TLS_AES_128_GCM_SHA256` and X25519 on both chains (`handshake/tls_handshakes.pcap` and `full_handshake/tls_handshakes.pcap` in each cell's first run, decoded in `summary.json` under `tls_server_hellos`).

## Memory per idle connection (`ac1-202612032149`)

Each cell holds keep-alive connections that each completed a handshake and one GET, opened in batches of 250 that the harness approves only while the target has more than 32 MiB available. Bytes per connection are (reading at the level - reading at level 0) / connections held; three droplets per cell, and each value is the median of the three (the process column agrees within 1% across pairs at the 1,000 level).

| Idle cell | Level | Held (per pair) | On target | Process B/conn | Kernel TCP buffers B/conn | Kernel slab B/conn | Whole machine B/conn |
|---|---|---|---|---:|---:|---:|---:|
| T0-Dnew-idle-R1002-dnew | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T0-Dnew-idle-R1002-dnew | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 37,593 | 0 | 3,912 | 45,679 |
| T0-Dnew-idle-R1002-dnew | STOPPED 6250 | 6250 / 6250 / 6250 | 6250 / 6250 / 6250 | 38,017 | 0 | 4,528 | 46,704 |
| T0-Dnew-idle-R1002-dnew | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T0-Dold-idle-R1002-dold | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T0-Dold-idle-R1002-dold | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 40,346 | 0 | 4,559 | 48,755 |
| T0-Dold-idle-R1002-dold | STOPPED 5750 | 5750 / 5750 / 5750 | 5750 / 5750 / 5750 | 40,498 | 0 | 1,450 | 49,350 |
| T0-Dold-idle-R1002-dold | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-dnew | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-dnew | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 62,296 | 0 | 3,940 | 46,297 |
| T1-Dold-idle-R1002-dold | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dold-idle-R1002-dold | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 89,760 | 0 | 3,994 | 74,613 |
| T1-Dold-idle-R1002-dold | STOPPED 3000 | 3000 / 3000 / 3000 | 3000 / 3000 / 3000 | 88,154 | 0 | 3,939 | 90,860 |
| T1-Dold-idle-R1002-dold | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |

- **Capacity.** The stop levels (6,250 / 5,750 / 4,500 / 3,000 in the table) are where the harness stopped approving batches of 250, so they move in steps of 250 and depend on each cell's memory at rest. The T1 cells started with about 25,000 kB less available than the T0 cells (MemAvailable 281,664-287,544 kB against 308,356-309,116 kB at level 0), so the stop levels mix headroom with cost per connection. The capacity in "Result" item 4 is derived two ways, each keeping the 32,768 kB reserve, and the two agree within about 10%:
  - **From the start:** (the cell's own MemAvailable at level 0 - 32,768 kB) / the whole cost per connection, which is the larger of the MemAvailable drop per connection at the stop level and process plus kernel slab per connection at 1,000. Plain: 6,056 (D-new) and 5,730 (D-old); Beryl: 3,892 (66,236 B per connection; its stop-level reading is missing); OpenSSL: 2,749 (93,754 B).
  - **From the stop:** the stop level less the connections that the memory below the reserve would have held. Plain: about 6,060 and 5,730; Beryl: about 4,320 (21,004-21,828 kB available at 4,500); OpenSSL: about 2,850 (18,328-18,916 kB at 3,000).
  - The T1 cells' starting figure was still recovering from the warmup (see "Whole machine" below), so "from the start" understates the TLS cells; the true room lies between the two.
- **T1/D-new's server was killed for running out of memory on all three pairs.** The harness stopped opening at 4,500 connections, when the target reported 21,004-21,828 kB available (the last approved batch of 250 overshot the 32,768 kB floor). The target answered that reading, then answered no other until the server had been killed. Three to four minutes later, with the 4,500 connections still held and idle, the kernel's out-of-memory killer ended the server: each pair's `pairs/pairN/target-service-journal.txt` records `Failed with result 'oom-kill'` at a 285 MB memory peak (22:14:07, 22:14:33 and 22:15:25 UTC). The target answered no reading in between, so the stop-level reading is missing; the 1,000-level reading was taken before and stands. The OpenSSL cell stopped at 3,000 with 18,328-18,916 kB available and survived. One overshoot per cell cannot separate the TLS library from the memory margin; holding 4,250 connections for five minutes on both chains would.
- Kernel TCP buffer memory per idle connection is 0: idle sockets with empty queues hold no buffer pages. Kernel slab is about 4 KB per connection at the 1,000 level (0.6-4.3 KB at the stop levels).
- "Whole machine" is the drop in MemAvailable per connection. On the T1 cells it is below the process figure (for example 46.3 KB against 62.3 KB for Beryl), which anonymous memory cannot explain: the T1 cells' level-0 reading was taken while MemAvailable was still recovering from the warmup (about 25 MB below the T0 cells), so the drop is measured from an unsettled baseline and understates. The process column is the one to compare chains by; the next idle run should wait for MemAvailable to settle before level 0.

## The 30-minute soak (T1/D-new/P1/C256)

| Pair | req/s | Requests (all 200) | RssAnon first 5 min (median) | RssAnon last 5 min (median) | RssAnon peak | Peak RSS | Slope |
|---|---:|---:|---:|---:|---:|---:|---:|
| 1 | 11,698 | 21,057,834 | 29,628 KB | 29,652 KB | 33,776 KB | 40,716 KB | -6.9 KB/min |
| 2 | 13,889 | 25,000,605 | 48,320 KB | 48,336 KB | 49,064 KB | 56,052 KB | -7.3 KB/min |
| 3 | 12,360 | 22,248,939 | 29,080 KB | 29,084 KB | 32,812 KB | 39,796 KB | -15.2 KB/min |

No growth: the retained heap settles in the first minute and stays there. Pair 2 settles higher (48 MB against 29 MB) and stays flat; one run per pair cannot say why one host settles higher. Samples are in each run's `soak.tsv`; the 10-second series is in `summary.json`.

## Route tables (`ac1-202612032033`, T1/D-new, 256 connections)

| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T1-Dnew-P0-C256-R1002-dnew | 15/15 | 30,905 | 24,869-33,683 | 7.651 | 17.335 | 30.5 |  |  | 1,534 | 229/182 | 481.1 | n/a | 43.9 (38.1-48.0) |
| T1-Dnew-P0-C256-R1002D1000-dnew | 14/15 | 30,503 | 23,534-33,461 | 7.709 | 17.501 | 30.3 |  |  | 1,534 | 229/182 | 467.7 | n/a | 44.6 (42.5-48.3) |
| T1-Dnew-P0-C256-R10k-dnew | 15/15 | 29,276 | 24,137-33,455 | 7.758 | 22.650 | 31.3 |  |  | 1,535 | 229/182 | 506.6 | n/a | 71.9 (67.6-76.1) |
| T1-Dnew-P1-C256-R1002-dnew | 14/15 | 13,366 | 11,254-15,154 | 17.450 | 43.157 | 71.0 |  |  | 16,609 | 553/322 | 562.0 | n/a | 52.8 (40.0-64.3) |
| T1-Dnew-P1-C256-R1002D1000-dnew | 15/15 | 13,335 | 10,730-14,791 | 17.082 | 43.117 | 71.0 |  |  | 16,609 | 553/322 | 552.6 | n/a | 59.2 (47.3-67.4) |
| T1-Dnew-P1-C256-R10k-dnew | 15/15 | 11,704 | 9,951-13,401 | 17.013 | 60.485 | 80.6 |  |  | 16,614 | 553/323 | 592.5 | n/a | 79.7 (77.2-86.4) |

- **Pruning (H5):** removing 1,000 shadowed routes (R1002D1000 to R1002) saves about 1.7 MB at rest, and lookup CPU does not change (30.3 against 30.5 µs at P0, 71.0 against 71.0 at P1). At peak the medians differ by 0.7 MiB (P0) and 6.4 MiB (P1), inside run-to-run ranges of 6-24 MiB, so peak memory cannot resolve the saving. Two limits: the shadowed routes share the `/bench/filler/N/` prefix, so they cost less in the route tree than unrelated dead routes would; and this card shows they are never matched only through the router rule (the first-drawn route wins), not with AC2's audit tool run on this table.
- **10,000 routes:** about 21 MB more at rest and 27-28 MiB more at peak (medians); P0 CPU rises 3% but P1 rises 14% (80.6 against 71.0 µs). The lookup itself is P0's cost, so the larger P1 cost points at the garbage collector marking the bigger route tree more often under P1's allocation rate (16.6 KB per request against 1.5 KB). Not proven here; a GC-time breakdown is the next check.
- Server start to ready: about 0.67 s with R1002 (`server_starts-pair*.jsonl`).

## Link proof

From `build/<binary>/link-needed.txt`, `link-readelf.txt` and `link-symbol-families.tsv` (undefined symbols by family, from `nm -D --undefined-only`). The lists are the same in every session at the same commit, and the builds are byte-identical across sessions at the same commit (`binaries.sha256`).

| Binary | Shared libraries it needs | pcre2 | SSL/OPENSSL | yaml | inflate | iconv |
|---|---|---:|---:|---:|---:|---:|
| D-new (crystal-alpha, Beryl) | libc, libm, libgcc_s, ld-linux | 0 | 0 | 0 | 0 | 0 |
| D-old (stock Crystal, OpenSSL) | libssl3, libcrypto3, libyaml, libz, libpcre2-8, libc, libm, libgcc_s, ld-linux | 13 | 38 at 5ae50360, 39 at 89862551 (adds `SSL_CTX_set_num_tickets`) | 21 | 4 | 3 |
| D-old + Beryl (attribution, stock Crystal) | libssl3, libcrypto3, libyaml, libz, libpcre2-8, libc, libm, libgcc_s, ld-linux | 13 | 27 | 21 | 4 | 3 |

D-new links no C library beyond libc and the compiler runtime: its TLS, regular expressions and YAML are Crystal. The attribution binary serves TLS through Beryl (its READY line says `tls_library=beryl-0.2.5`) but still links libssl and libcrypto, because stock Crystal's standard library brings them in. All three link the GC statically (0 dynamic `GC_` imports).

## Load generator and network

Every pair's load generator was calibrated against a 4-vCPU responder before its cells (session logs and `session.json`). Load-generator CPU stayed under the 70% exclusion line in every kept run (highest one-second reading 42%). Bytes on the wire per request are measured from the target's interface counters over the run; TLS adds 22 bytes each way per request (a 5-byte record header, the 1-byte inner content type and the 16-byte AES-GCM tag), except OpenSSL at 256 connections, which adds 24-29 bytes outbound.

## Exclusions

`analyze.rb` excludes a run only for a recorded reason (steal above 10% for more than 5 s, a non-2xx or client error, load-generator CPU above 70%, a missing file). Steal was the only reason that fired: 9 runs in P0, 29 runs in P1, 11 runs in P2, 1 runs in P3, 2 runs in the routes session, 0 runs in the idle session. Each one is in the session's `summary.json` with its reason. Host pairs differ by up to about 1.5x, which is why each cell runs on three pairs and D-old and D-new alternate on the same droplets. In the P1 session, for example, pair 3 ran every TLS cell at 112-125 µs per request, where pairs 1 and 2 mostly ran at 78-98 µs (one OpenSSL cell's pair 2 ran at 115 µs). Each cell's per-pair medians are in `summary.json` (`per_pair_median_cpu_us_per_request`, `per_pair_median_requests_per_second`).

## Reproduce

```sh
cd benchmarks/digitalocean/round28/harness
/usr/bin/ruby cells/make_ac1_cells.rb          # writes cells/AC1-*.json
/usr/bin/ruby round28.rb preflight
/usr/bin/ruby round28.rb session cells/AC1-p1.json   # or -p0, -p2, -p3, -memory, -idle-soak; --alongside SESSION,... to run beside another
/usr/bin/ruby analyze.rb ../AC1/<session id>
/usr/bin/ruby fill_ac1_results.rb               # writes RESULTS.md from RESULTS.template.md
```

Each session ran at the commit in its `session/session.json` (`amber_commit`): `git checkout 5ae50360` reproduces the P1, P2 and route sessions (OpenSSL issuing two session tickets), `git checkout 89862551` the P0, P3 and idle-soak sessions. The analysis and this report are at this branch's head.

- Pins in `harness/tools.lock.json`: the image ID, apt versions with archive sha256s, oha, the Crystal tarball, FlameGraph, and the D-new Homebrew install (brew, homebrew-core and tap commits, installed through amber_cli's `install_released_crystal_alpha.sh` at amber_cli b70496c5). libssl3 is not an apt pin: it comes with the pinned image ID, and each build records its version.
- Packet samples are archived gzipped in the vault (`reports/amber-capacity-2026-12-03/AC1/pcaps/<session>/`); `pcap_manifest.sha256` lists each original's sha256. The small TLS handshake captures are in the release archive.

## Predictions (PLAN section 9)

| Prediction | Outcome |
|---|---|
| H1: TLS 1.3 with keep-alive costs 10-35% of T0 throughput at C16 | Holds. Throughput lost on Beryl: 11.8% (P0), 13.5% (P1), 13.2% (P2), 10.3% (P3); on OpenSSL: 29.3%, 7.8%, 20.7%, 20.7%. CPU per request, which on one vCPU is the steadier measure, rises 13.7%, 17.7%, 13.1% and 11.4% on Beryl and 42.6%, 25.2%, 19.3% and 25.1% on OpenSSL (OpenSSL's 7.8% at P1 comes from a T0 cell that kept 10 of 15 runs, range 8,133-15,948). At P0, a full handshake costs about 23 keep-alive requests of server CPU on Beryl (673 against 29.3 µs) and about 32 on OpenSSL (1,158 against 36.1 µs). |
| H2: D-new matches or beats D-old on CPU per request at T1, and uses less memory per TLS connection (about 8 KiB) | First half holds: D-new is 5-21% cheaper on every T1 cell, and the attribution cell shows it is Beryl's doing. Second half holds in direction and fails in size: at 1,000 idle connections, TLS adds 24.1 KiB per connection on Beryl and 48.3 KiB on OpenSSL. Follow-up: find where Beryl's 24 KB per connection goes (record buffers are the first suspect) — a Beryl card. |
| H5: pruning saves memory in proportion to routes removed and changes lookup time little | Holds: 1,000 routes cost about 1.7 MB at rest and no measurable CPU. The 10,000-route table's 14% CPU cost at P1 is a separate finding. Limits in the route section. |
| H4: CBOR keeps its lead over JSON with encryption on | Not tested here: AC4 owns it. The P1 and P2 cells ran in different sessions on different droplets, so they are not compared with each other in this report. |

## Findings for later cards

1. **Beryl's per-connection memory** (24.1 KiB above plain HTTP per idle TLS connection) puts a 512 MB droplet's room at about 3,900-4,300 idle TLS connections (derived); AC5's player ceiling and AC6's memory comparison will meet it first. Where those 24 KiB go (record buffers are the first suspect) is a Beryl card.
2. **Beryl writes at least one TLS record header as its own TCP segment** and uses 6-8 segments per connection where OpenSSL uses 4. Hypothesis for a Beryl card: write each handshake flight at once.
3. **A server held near the memory floor can be killed for running out of memory** (the Beryl target, all three pairs, a few minutes after reaching 4,500 idle connections). Whether OpenSSL would do the same at the same margin is untested. Either way, an Amber app on this droplet needs a connection limit below its memory ceiling; AC6's defaults should set one.
4. **oha resumes most TLS sessions** (96-100% at 16 connections, as few as 62% in the route session), so an oha "new connection" figure is mostly resumed handshakes and its mix varies; full handshakes need `openssl s_time -new` or a client with resumption off.
5. **A 10,000-route table costs 14% CPU at P1** (likely GC marking); an AC2 follow-up.
6. The P1 and P2 sessions' OpenSSL binaries issued two session tickets per connection; the P0 and P3 sessions' issue one. The P0 numbers after the fix show OpenSSL still behind Beryl by about the same margin, so the P1/P2 comparison stands.
