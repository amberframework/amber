# Round 28, card AC0: the harness and the Round 27 control rerun

Plan: vault `agent_resources/plans/amber-capacity-2026-12-03/PLAN.md`, section 7, "AC0". Run on 2026-12-03. The raw files this page names (`summary.json`, `session.json`, every run folder) are in a release archive: `/usr/bin/ruby ../harness/fetch_raw_results.rb` puts them back ([where the results live](../harness/README.md#where-the-results-live)).

## Result

1. **The harness reproduces Round 27.** Session `ac0-202612031804` ran Round 27's own commit (36bbceac) on pair 3, the one pair whose network did not cap throughput. Counting only its runs where the target was at least 85% busy, it gave medians of 20,917 req/s for schema JSON (Round 27: 18,573-22,236) and 21,810 req/s for schema CBOR (Round 27: 19,904-23,256), both inside Round 27's ranges.
2. **Today's v2-dev is slower than Round 27 because of named commits.**
   - First, #1419 (parameter limits, merge 08770de5) gave every JSON body read a 64 KiB heap buffer. Before the fix, JSON ran at 4,732 req/s against Round 27's 19,488.
   - #1494 fixed that and is merged into v2-dev at b0ead5c9.
   - After the fix, on the same droplets as Round 27's binary, v2-dev still costs **17-26% more server CPU per request on both codecs** and allocates about **6.1 KB more per request**. An allocation bisect over every commit names **8952255e** ("Security: bound request parameter parsing", part of #1419). That commit adds 5.26 KB per request on both codecs; later commits add about 0.7 KB more. Issue #1496 tracks the fix; the likely cause is a 4 KiB heap block that the query-string scan allocates on every request.

**Done-test** (PLAN section 7, AC0):

| Requirement | Status |
|---|---|
| Control inside Round 27's ranges, or the difference explained by named commits | Met. Round 27's binary lands inside Round 27's ranges on pair 3. The head's shortfall is measured on the same droplets and traced to named commits in #1419: the 64 KiB buffer (08770de5, first-parent) is fixed by #1494, and the extra 6.1 KB per request on both codecs bisects to 8952255e (5.26 KB of it). #1496 tracks that fix. |
| Every section 4 file present for every run | Met for every measured run in all three sessions, with two exceptions. Session 1's `perf.svg` files are empty because the DWARF unwinding failed (see each `ERROR.txt`). Per-connection memory is not resolvable at 16 connections (see "Memory"). |
| Droplets destroyed, with a `doctl` listing as proof | Met. `<session>/cleanup/doctl-after.txt` shows no tagged droplets after every session and attempt; session 3's file also shows no harness VPCs, and the harness now fails a session that leaves any behind. |

## Sessions

Session 3 compares two binaries on the same droplets, alternating run by run:
- `head` is session commit 7a86f37d, which equals v2-dev after #1494 plus the benchmark files. That commit lived on a branch since replaced by this PR's single commit; its harness, benchmark server file and `src/` are byte-identical to this PR's first commit, 70d65ed8. Later commits in this PR change only harness error handling and this report.
- `r27` is 36bbceac with today's benchmark server file laid over it. That file is identical apart from the SIGUSR1 diagnostics hook.

| Session | What ran | Pairs | Runs kept | Droplet cost |
|---|---|---:|---|---:|
| `ac0-202612031601` | v2-dev ddb5febe (before #1494) + harness, commit 4323fb7e | 3 | P1 5/15, P2 7/15 | $0.26 |
| `ac0-202612031657` | v2-dev + #1494 + harness, commit 4d5304f3 | 3 | P1 10/15, P2 9/15 | $0.28 |
| `ac0-202612031804` | same-droplet A/B: `head` and `r27` | 3 | 59/60 | $0.54 |

Three trial sessions stopped on harness bugs before measuring anything:
- an apt-index SIGPIPE;
- a preflight refusal because the tree was not committed;
- `pkill` matching its own shell.

A fourth was stopped by hand about two minutes into setup. Two of these left a session folder, now under `../attempts/`. Every session destroyed its droplets.

Cell names follow PLAN section 3:
- T0 is plain HTTP/1.1, and D-old is stock Crystal 1.22.3 with PCRE2.
- P1 is schema JSON (a 257-byte request); P2 is schema CBOR (223 bytes).
- C16 is 16 connections, and R1002 is 1,000 filler routes plus the 2 measured routes.

## Same-droplet comparison (session 3): the result of record

Server CPU per request, median of each pair's runs. This measure holds even when the network caps throughput, because it divides the server's own CPU time by the requests it completed.

| Pair | P1 head | P1 r27 | P1 head/r27 | P2 head | P2 r27 | P2 head/r27 |
|---|---:|---:|---:|---:|---:|---:|
| 1 | 73.6 µs | 62.9 µs | 1.17 | 71.4 µs | 57.5 µs | 1.24 |
| 2 | 91.1 µs | 72.5 µs | 1.26 | 81.7 µs | 68.3 µs | 1.20 |
| 3 | 54.6 µs | 46.1 µs | 1.19 | 50.1 µs | 42.1 µs | 1.19 |

Allocation per request (median over all pairs):

| | head | r27 |
|---|---:|---:|
| P1 JSON | 16,583 B | 10,470 B |
| P2 CBOR | 14,775 B | 8,646 B |

Throughput, pair 3: only runs where the target was at least 85% busy, per this report's rule. Three runs at 73-79% busy are left out of this table:
- r27 P1 at 14,706 req/s;
- head P1 at 14,481 req/s;
- head P2 at 14,281 req/s.

| Binary, cell | Median req/s | Runs (req/s) | Round 27 range |
|---|---:|---|---|
| r27, P1 | 20,917 | 19,763 / 20,716 / 21,119 / 21,636 | 18,573-22,236 |
| r27, P2 | 21,810 | 21,491 / 21,502 / 21,810 / 22,809 / 23,960 | 19,904-23,256 |
| head, P1 | 17,084 | 16,013 / 16,471 / 17,696 / 18,014 | 18,573-22,236 |
| head, P2 | 18,906 | 18,354 / 18,860 / 18,953 / 20,058 | 19,904-23,256 |

Pair 3 ran close to its own network cap: its calibration responder reached 23,012 req/s at 16 connections, and the fastest r27 run reached 23,960. So r27's pair 3 throughput is a lower bound.

Pairs 1 and 2 were limited by their network path, so their throughput is not compared with Round 27:
- The calibration responder (a 4-vCPU no-op server) reached only 15,882 req/s on pair 1 and 4,480 req/s on pair 2 at 16 connections, against 23,012 on pair 3.
- Their targets were 32.8-80.6% busy.
- Their CPU-per-request ratios agree with pair 3's.

A new TCP connection per request (keep-alive off) is AC1's baseline for TLS handshake cost:

| Binary, cell | Req/s (median) | CPU µs/request |
|---|---:|---:|
| head, P1 | 3,240 | 210 |
| r27, P1 | 3,621 | 166 |
| head, P2 | 3,398 | 205 |
| r27, P2 | 3,706 | 159 |

## Before and after #1494 (sessions 1 and 2, `head` only)

| Cell | Session | Req/s median (range) | p99 ms | CPU µs/req | Alloc B/req | Wire in/out B/req |
|---|---|---:|---:|---:|---:|---:|
| P1 | 1 (before) | 4,732 (4,185-5,279) | 11.02 | 189.1 | 82,142 | 530/298 |
| P2 | 1 (before) | 8,736 (7,452-10,159) | 7.42 | 91.1 | 14,776 | 496/280 |
| P1 | 2 (after) | 14,306 (9,090-16,318) | 3.93 | 65.8 | 16,581 | 530/298 |
| P2 | 2 (after) | 14,798 (9,805-16,577) | 3.82 | 62.7 | 14,772 | 496/280 |

What the fix changed, read within each session so host differences cancel:
- **Session 1:** P1 cost 189.1 µs/req against P2's 91.1, or 2.1 times.
- **Session 2:** after #1494, P1 cost 65.8 against P2's 62.7, or 1.05 times.
- **Allocation:** P1 fell from 82 KB to 16.6 KB per request.

Session 1's absolute numbers are lower partly because its hosts were slower. Its calibration responder reached 13,265-18,021 req/s at 16 connections, against 25,739-49,209 in session 2. Its P2 targets were also only 73-85% busy.

Full per-run data: `<session>/summary.json` and `<session>/<cell>/pair<k>-run<n>/`.

## Diagnostics on m4-mini-02 (`diagnostics-m4-mini-02/`)

These runs use loopback, so read only the ratios. The mini is shared with other work, which makes the paired ratios noisy.

- **First-parent bisect, `36bbceac..ddb5febe`, JSON CPU per request** (`bisect.log`, `run.log`): 5944805a measured 13.8 µs and 08770de5 (#1419) measured 55.1 µs. The cause was `ParamBudget#read_bounded` and `#skip_bounded` allocating `Bytes.new(65_536)` on every call, which #1494 fixes.
- **JSON bisect with #1494's fix applied to every candidate**, each probe paired against 36bbceac in the same job (`pair.rb`, `step3.sh`, `bisect-json.log`): 5944805a gave a ratio of 0.99 and 08770de5 gave 1.24, so the first bad commit is 08770de5 again.
- **v2-dev after #1494 (fbb625e6) paired against 36bbceac:** JSON 1.43 and 1.35, CBOR 1.26 and 1.06, over two rounds (`paired-head.log`). This is noisier than the cloud same-droplet result above, which is the figure of record.
- **Allocation bisect, every commit, both codecs** (`alloc.rb`, `step4.sh`, `bisect-alloc.log`, `run-alloc.log`). Allocation per request is a count, so host load does not affect it. Candidates have #1494's fix applied. Each probe is 20,000 requests per codec after a 5,000-request warmup.
  - Round 27 (36bbceac) allocates 10,530 B per JSON request and 8,705 B per CBOR request; today's head (fbb625e6) allocates 16,657 and 14,850, matching the cloud's 16,583 and 14,775.
  - The first bad commit is 8952255e: JSON goes from 10,658 to 15,921 B and CBOR from 8,834 to 14,112.
- **Compiler:** Round 27's commit built with Crystal 1.21.0 (Round 27's compiler) and with 1.22.3 costs the same, 12.6-15.6 µs/req (`compiler-ab-1.21.0-vs-1.22.3.txt`).

## Load generator and network (PLAN 11a)

DigitalOcean no longer sells a dedicated-CPU size in nyc1; Round 27's c-4 exists only in blr1, lon1, sfo2 and sgp1. The target stays in nyc1, and the load generator is `s-8vcpu-16gb-intel` with 8 shared vCPUs. The decision is in the vault `decision_log.md`.

| Measurement | Session 1 | Session 2 | Session 3 |
|---|---|---|---|
| iperf3 over the VPC | 1.87-1.89 Gbit/s | 1.86-1.90 Gbit/s | 1.88-1.90 Gbit/s |
| Ping average | 0.84-1.22 ms | 0.55-1.29 ms | 0.75-1.22 ms |
| Calibration at 16 connections | 13,265-18,021 req/s | 25,739-49,209 req/s | 4,480-23,012 req/s |
| Calibration at 64 connections | 24,006-50,372 req/s | 39,960-69,866 req/s | 10,525-33,294 req/s |
| Load-generator CPU, kept runs (mean / highest second) | 7.7-23.6% / 26.7% | 11.5-18.5% / 25.2% | 16.2-32.8% / 36.9% |

The load generator itself stayed under the 70% exclusion line in every run.

PLAN 11a.3c's check (the generator reaches three times the target) fails at 16 connections in every session. With a round trip of 0.5-1.3 ms, 16 connections cap the request rate whatever the server does, and the cap moved a lot between sessions and pairs. For that reason:
- the same-droplet CPU-per-request ratio is the result of record;
- AC1 should add 64-connection cells, and judge cells by CPU per request (PLAN section 8 already does).

**Target busy (kept runs):**

| Session | Busy |
|---|---|
| 1 | P1 88.9-93.9%, P2 73.2-85.4% |
| 2 | 90.2-97.1% |
| 3 | 73.3-95.2% on pair 3 (runs below 85% left out of its throughput table); 32.8-80.6% on pairs 1 and 2 |

## Memory

- **Steady memory:** during measured runs, RSS settles at 17-20 MiB with a collector heap of 9-13 MiB. It does not grow from run to run (`smaps.tsv` and `gc.tsv` per run).
- **The higher peaks** (39.6-46.4 MiB for P2 in sessions 2 and 3) come from the first seconds of a run that starts right after a keep-alive-off connection run. Round 27 had no such churn runs. It reported 16.6 MiB for the whole service, and this round's steady figure agrees with it.
- **Per-connection memory:** at 16 active connections it is below what this method resolves. `per_connection.json` shows negative process values, because the "0 connections" reading falls right after the churn run, and 0 kernel pages, because kernel socket pages do not move at 16 connections. AC1's idle cells (1,000 / 10,000 / 50,000 connections) are the measurement of record for memory per connection.

## Profiles

Sessions 2 and 3 have a `perf.svg` per cell and pair. They were recorded on a frame-pointer build of the same source (`schema_contract_http_server-<label>-profile`), started only after the measured runs. Session 1's profiling failed because DWARF unwinding produced no stacks; the reason is in each `ERROR.txt`. In session 2, pair 2, P1, the inclusive shares were:

| Frame | Share of samples |
|---|---:|
| `Amber::Pipe::Pipeline#call` | 51% |
| `ParserRegistry.parse_request` | 12% |
| `JSON::Parser` | 8% |
| `Definition#validate` | 6% |
| The collector (marking plus allocation) | about 20% |

## Method differences from Round 27

- **Run length:** each run is 60 s after a 15 s warmup (Round 27 used 15 s runs after 3 s warmups).
- **Repetitions:** five runs per cell per pair, on three pairs, with rotating order.
- **Churn runs:** each measured run is followed by a 15 s keep-alive-off run.
- **Load generator:** the 8-vCPU shared size above instead of c-4.
- **Compiler:** Crystal 1.22.3 instead of 1.21.0. The diagnostics above show no difference.
- **Diagnostics hook:** the benchmark server sends the collector statistics hook a SIGUSR1 once a second; Round 27 had no hook.

## Exclusions

`analyze.rb` excludes a run only for a recorded reason:
- steal above 10% for more than 5 s;
- any non-2xx or client error;
- a load-generator CPU mean above 70%;
- a missing file.

Steal was the only reason that fired. It excluded 18 runs in session 1, 11 in session 2 and 1 in session 3. Each one is in `summary.json` with its reason.

Runs whose throughput the network capped are kept. They are flagged by target busy below 85%, and this report does not compare their req/s with Round 27.

## Reproduce

```sh
cd benchmarks/digitalocean/round28/harness
/usr/bin/ruby round28.rb preflight
/usr/bin/ruby round28.rb session cells/AC0-same-host.json   # or cells/AC0.json for the head-only control
/usr/bin/ruby analyze.rb ../AC0/<session id> --compare-round27 ../../../results/schema_contract_r27_cloud_raw
```

- **Pins** in `harness/tools.lock.json`: the image ID, apt versions with their archive SHA256s, oha, the Crystal tarball, and FlameGraph, each by sha256. `doctl` on the laptop and the mini's compilers are not pinned; the mini diagnostics record their versions.
- **Packet samples** are archived gzipped in the vault (`reports/amber-capacity-2026-12-03/AC0/pcaps/<session>/`). `pcap_manifest.sha256` lists the original sha256 of each one.

## Predictions (PLAN section 9) and what AC0 changes

AC0 tests none of H1-H6; it is the T0 baseline they will be measured against. Findings that change the plan:
- **Network round trips can cap a 16-connection cell.** AC1 adds 64-connection cells, and every cell is judged by CPU per request.
- **Old and new chains belong on the same droplets.** AC1 should run D-old against D-new with the per-cell binaries this harness now supports, because host variance between droplets (up to 1.7 times in CPU per request) is larger than most effects being measured.
- **The baseline carries a known regression.** Until #1496 is fixed, v2-dev's numbers include its 17-26% CPU cost.
