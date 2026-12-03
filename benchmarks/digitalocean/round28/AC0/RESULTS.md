# Round 28, card AC0: the harness and the Round 27 control rerun

Plan: vault `agent_resources/plans/amber-capacity-2026-12-03/PLAN.md`, section 7 "AC0". Run on 2026-12-03.

## Result in one paragraph

Today's v2-dev did not reproduce Round 27 at first: schema-validated JSON fell from 19,488 to 4,732 requests per second. The cause is a named commit. #1419 (parameter limits, merge 08770de5) made every JSON body read allocate a 64 KiB heap buffer, which roughly tripled server CPU per JSON request. #1494 fixes it and is merged into v2-dev at b0ead5c9. With the fix, JSON runs at 14,306 requests per second and CBOR at 14,798, both still below Round 27's ranges. Three named causes account for that gap; the third is measured only within this session, so it does not settle the comparison with Round 27's hosts:

- #1419 still costs JSON about 24% more CPU per request, even with the fix (issue #1496).
- Every other change since Round 27 costs about 6%, measured on CBOR.
- The three droplet hosts differ widely: the same binary cost 58 to 105 µs of CPU per request depending on the host.

**Done-test status:** the control medians are not inside Round 27's ranges. The JSON regression is explained by a named commit and fixed. The rest of the gap is attributed to #1419, about 6% from other changes, and host-to-host variance (not checked against Round 27's own hosts); see "Why the control is below Round 27". Every section 4 file is present for every run, and every droplet was destroyed, with `doctl` listings as proof.

## Sessions

| Session | Amber commit (what ran) | Pairs | Runs kept | Droplet cost |
|---|---|---:|---:|---:|
| `ac0-202612031601` | 4323fb7e = v2-dev ddb5febe + harness | 3 | P1 5/15, P2 7/15 | $0.26 |
| `ac0-202612031657` | 4d5304f3 = v2-dev ddb5febe + #1494 + harness (the same source as v2-dev after #1494, plus the benchmark-only hook) | 3 | P1 10/15, P2 9/15 | $0.28 |

Three earlier trial sessions stopped on harness bugs before measuring anything. Each is recorded under `../attempts/` (plus one stopped by hand about two minutes into setup). All droplets were destroyed in each case.

## Tables (medians of kept runs; range is min-max of kept runs)

Cell names follow PLAN section 3: T0 is plain HTTP/1.1; D-old is stock Crystal 1.22.3 with PCRE2; P1 is schema JSON (257-byte request) and P2 is schema CBOR (223 bytes); C16 is 16 connections; R1002 is 1,000 filler routes plus the 2 measured routes.

**Before the fix** (`ac0-202612031601`, v2-dev ddb5febe):

| Cell | Req/s median | Range | Round 27 median (range) | p50 ms | p99 ms | CPU µs/req | Alloc B/req | Wire in/out B/req |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| T0-Dold-P1-C16-R1002 | 4,732 | 4,185-5,279 | 19,488 (18,573-22,236) | 3.412 | 11.021 | 189.1 | 82,142 | 530/298 |
| T0-Dold-P2-C16-R1002 | 8,736 | 7,452-10,159 | 21,742 (19,904-23,256) | 1.300 | 7.416 | 91.1 | 14,776 | 496/280 |

**After the fix** (`ac0-202612031657`):

| Cell | Req/s median | Range | Round 27 median (range) | p50 ms | p99 ms | CPU µs/req | Alloc B/req | Wire in/out B/req |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| T0-Dold-P1-C16-R1002 | 14,306 | 9,090-16,318 | 19,488 (18,573-22,236) | 0.819 | 3.932 | 65.8 | 16,581 | 530/298 |
| T0-Dold-P2-C16-R1002 | 14,798 | 9,805-16,577 | 21,742 (19,904-23,256) | 0.765 | 3.816 | 62.7 | 14,772 | 496/280 |

Per-pair medians after the fix (req/s):

| Cell | pair 1 | pair 2 | pair 3 |
|---|---:|---:|---:|
| P1 | 13,422 | 15,445 | 9,162 |
| P2 | 14,416 | 15,808 | 9,805 |

New TCP connection per request (keep-alive off, 15 s after each measured run), after the fix:

| Cell | Req/s | CPU µs/request |
|---|---:|---:|
| P1 | 5,305 | 175 |
| P2 | 5,110 | 180 |

These are AC1's plain-TCP baseline for TLS handshake cost.

Full per-run data: `<session>/summary.json`. Raw files: `<session>/<cell>/pair<k>-run<n>/`.

## Why the control is below Round 27

1. **#1419's 64 KiB buffer (fixed by #1494).** In the cloud, P1 allocated 82 KB per request against P2's 15 KB. On m4-mini-02 a first-parent bisect of `36bbceac..ddb5febe` named 08770de5 (merge of #1419): JSON CPU per request went from 13.8 to 55.1 µs there. `ParamBudget#read_bounded` and `#skip_bounded` allocated `Bytes.new(65_536)` for every body they read. With the fix, cloud JSON allocation fell from 82,142 to 16,581 bytes per request and JSON throughput tripled (4,732 → 14,306 req/s). Evidence: `diagnostics-m4-mini-02/` (`bisect.log`, `run.log`, `README.md`).
2. **#1419's remaining JSON cost (issue #1496).** The JSON bisect was rerun with #1494's fix applied to every candidate. Each probe measured Round 27's commit and the candidate side by side in the same job (`pair.rb`, `step3.sh`). It again named 08770de5, at a CPU ratio of 1.24 against 0.99 for the commit before it. Evidence: `bisect-json.log`, `run-json.log`.
3. **Everything else since Round 27 is small.** Paired on CBOR, v2-dev ddb5febe costs 1.057 times Round 27's commit, below the 10% bisect threshold. Evidence: `bisect-cbor.log`.
4. **The compiler is not a factor.** Round 27's commit built with Crystal 1.21.0 (Round 27's compiler) and with 1.22.3 gives the same CPU per request: 12.6-15.6 µs in both cases. Evidence: `compiler-ab-1.21.0-vs-1.22.3.txt`.
5. **Cloud hosts varied by about 1.7 times within one session.** All three targets were CPU-saturated, at 88-97% busy in every kept run. With the identical binary, CPU per request was 58-63 µs on pair 2 and 92-105 µs on pair 3. Steal excluded 5 to 10 runs per cell per session. Two more signs of host variance:
   - The calibration responder, a fixed no-op program, reached 13,265-18,021 req/s at 16 connections in the first session, 25,739-49,209 in the second, and 24,057-37,401 in an earlier trial.
   - Round 27's own target CPU model is hidden ("DO-Regular"), so its host cannot be matched.

Round 27 reported a single pair of droplets. This round's best pair (pair 2) is 15,445 (P1) and 15,808 (P2), within about 20-30% of Round 27's medians. Items 2 and 3 account for 6-24% of that.

## Load generator and network (PLAN 11a)

DigitalOcean no longer sells a dedicated-CPU size in nyc1. Round 27's c-4 is now offered only in blr1, lon1, sfo2 and sgp1. The target stays in nyc1, and the load generator is `s-8vcpu-16gb-intel`, 8 shared vCPUs. The decision is in the vault `decision_log.md`.

- **iperf3 over the VPC:** 1.86-1.90 Gbit/s on every pair.
- **Ping:** 0.55-1.29 ms average.
- **Load-generator CPU:** the mean stayed at 11-24% in every kept run, under the 70% exclusion line.
- **The three-times calibration (11a.3c) fails at 16 connections.** The no-op responder on a 4-vCPU droplet reached 25,739-49,209 req/s at 16 connections in session 2. That is under three times the target's 16,577 best, because 16 connections over a 0.5-1.3 ms round trip cap the request rate whatever the server does. At 64 connections it reached 39,960-69,866 req/s.
- **The targets were still the limit.** They were CPU-saturated (88-97% busy), so the C16 numbers measure the target's CPU, not the load generator. AC1 should add 64-connection cells and rank on CPU µs per request, as PLAN section 8 already does.

## Memory

- **Process memory (session 2):** RSS settles at 17-20 MiB during measured runs, with the collector heap at 9-13 MiB. It does not grow from run to run, as the per-run `smaps.tsv` and `gc.tsv` show.
- **Why the peak reads 45 MiB:** the session peak comes from the start of each run, right after the keep-alive-off connection run, and it falls back within seconds. Round 27 reported 16.6 MiB for the service as a whole, without the connection-churn runs.
- **Per-connection memory is not measured here.** At 16 active connections it is below the method's resolution:
  - `per_connection.json` shows negative process values, because the "0 connections" reading falls right after the churn run.
  - It shows 0 kernel pages, because kernel socket pages do not change at 16 connections.
  - AC1's idle cells (1,000 / 10,000 / 50,000 connections) are the measurement of record for memory per connection.

## Profiles

Session 2 has `perf.svg` for each cell and pair. It was recorded on a frame-pointer build of the same source (`schema_contract_http_server_profile`), started only after the measured runs. Session 1's profiling failed: DWARF unwinding produced no stacks, and that is recorded in each `ERROR.txt`.

Pair 2, P1, inclusive share of samples:

| Frame | Share |
|---|---:|
| `Amber::Pipe::Pipeline#call` | 51% |
| `ParserRegistry.parse_request` | 12% |
| `JSON::Parser` | 8% |
| `Definition#validate` | 6% |
| collector, marking plus allocation | about 20% |

## Exclusions

`analyze.rb` excludes a run only for a recorded reason: steal above 10% for more than 5 s, any non-2xx or client error, load-generator CPU mean above 70%, or a missing file. The only exclusion reason that fired in either session was target steal. Each excluded run and its reason are printed by `analyze.rb` and kept in `summary.json`.

## Reproduce

From a commit of this branch:

```sh
cd benchmarks/digitalocean/round28/harness
/usr/bin/ruby round28.rb preflight
/usr/bin/ruby round28.rb session cells/AC0.json
/usr/bin/ruby analyze.rb ../AC0/<session id> --compare-round27 ../../../results/schema_contract_r27_cloud_raw
```

Tools are pinned in `harness/tools.lock.json`: the image ID, apt versions with archive SHA256s, oha, the Crystal tarball, and FlameGraph by sha256. Packet samples are archived gzipped in the vault (`reports/amber-capacity-2026-12-03/AC0/pcaps/<session>/`), and `pcap_manifest.sha256` here lists the original sha256 of each.

## Predictions against results (PLAN section 9)

AC0 tests none of H1-H6; it is the T0 baseline they are measured against. Two findings change the plan:

- At 16 connections over this VPC the network round trip, not only the target, can limit a cell, so AC1 adds 64-connection cells.
- The JSON path carries a regression (#1496) that AC1's P1 cells will show until it is fixed.
