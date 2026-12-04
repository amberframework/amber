# Round 28 benchmark harness

Reproducible DigitalOcean runs for the Amber capacity program. One command creates the
droplets, installs pinned tools, builds the workload server, proves the network and the load
generator's headroom, runs every cell, fetches the raw files, and destroys everything.

```sh
doctl auth init                       # an account that may create droplets and VPCs
/usr/bin/ruby round28.rb preflight    # refuses while earlier amber-capacity droplets exist or the tree is uncommitted
/usr/bin/ruby round28.rb session cells/AC0.json
/usr/bin/ruby analyze.rb ../AC0/<session id> --compare-round27 ../../../results/schema_contract_r27_cloud_raw
```

AC1 (encryption on, both dependency chains) runs six sessions (P0-P3, memory, idle-soak), up to three at once; each later
one names the sessions still running so preflight and cleanup leave them alone:

```sh
/usr/bin/ruby cells/make_ac1_cells.rb                      # writes cells/AC1-*.json
/usr/bin/ruby round28.rb session cells/AC1-p1.json         # prints its session id, e.g. ac1-202612032030
/usr/bin/ruby round28.rb session cells/AC1-p2.json --alongside ac1-202612032030
/usr/bin/ruby analyze.rb ../AC1/<session id>
/usr/bin/ruby fill_ac1_results.rb                         # fills AC1/RESULTS.md tables from every session summary
```

What AC1 adds:
- **Two chains per session.** A binary in the cells file names its own `compiler` and
  `build_flags`. `D-old` is the stock Crystal 1.22.3 tarball; `D-new` is crystal-alpha
  installed from pinned Homebrew commits by `remote/homebrew/` (copied from amber_cli at the
  commit in `tools.lock.json`, with each file's sha256), every bottle checked against its formula.
  Binaries build in parallel on the first load generator.
- **TLS 1.3 (T1).** `-Dbenchmark_tls_openssl` builds stock Crystal's OpenSSL listener and
  `-Dbenchmark_tls_beryl` builds Amber's own Beryl listener (`amber/tls`). Both prefer
  TLS_AES_128_GCM_SHA256 with X25519, set TCP_NODELAY, run the handshake in the connection's
  fiber, and refuse TLS 1.2. The session makes one self-signed ECDSA P-256 certificate. oha
  connects with `--insecure`. The first run of each TLS server variant keeps `tls_probe.txt`
  (openssl s_client at TLS 1.3, and a refused TLS 1.2) and `handshake/tls_handshakes.pcap`, a
  full-length capture whose ServerHello messages `analyze.rb` decodes.
- **Route tables per cell.** `R1002`, `R1002D1000` (plus 1,000 routes shadowed by earlier ones,
  so R1002 is its pruned form) and `R10k`; `server_starts-pair<k>.jsonl` records each server's
  time to listen and its memory at rest.
- **Idle cells** (`"kind": "idle"`). `hold_idle_connections` (built on the load generator) opens
  keep-alive connections, each finishing its handshake and one GET, and pauses at each level of
  `idle_levels`. At each level the target's process memory, kernel TCP buffers, slab and
  MemAvailable are read and divided by the connections held (`idle.json`). The holder stops
  opening when the target's MemAvailable falls below 32 MiB and the count reached is recorded.
- **Soak cells** (`"kind": "soak"`): one long run with its own `measured_seconds`; memory is
  sampled every second and `analyze.rb` reports anonymous memory's first and last five minutes
  and its slope.
- **Profiles** run only for cells marked `"profile": true`.
- `analyze.rb` adds, for each T1 cell, the change against the T0 cell with the same chain,
  payload, connections, routes and binary.

AC4 (CBOR against JSON) adds one key:
- **`"codec_runs": N`** builds `benchmarks/codec/cbor_json_codec_bench.cr` with each binary's
  compiler and flags (`codec_bench-<label>`, hashed and checked like the servers) and runs it N
  times per chain on every target before its cells, alternating which chain goes first. Each pass
  writes `codec/pair<k>/<label>-run<n>.jsonl` and the `/proc/stat` lines around it
  (`-proc_stat.txt`); `benchmarks/codec/summarize_codec_runs.rb` builds the tables and excludes a
  pass whose steal passed 10%. The client-side places (macOS arm64, the game kit's wasm build in
  Chrome) run from `benchmarks/codec/run_codec_on_mac.rb`. See `../AC4/RESULTS.md`.

AC6 (Amber against other frameworks, TLS 1.3 on every row) adds framework cells:

```sh
/usr/bin/ruby cells/make_ac6_cells.rb                      # AC6-smoke.json, AC6-amber.json, AC6-<framework>.json for each landed framework
/usr/bin/ruby round28.rb session cells/AC6-smoke.json      # 1 pair, 1 short run per cell
/usr/bin/ruby round28.rb session cells/AC6-go-nethttp.json --alongside ac6-202612041200
/usr/bin/ruby analyze.rb ../AC6/<session id>
/usr/bin/ruby analyze_ac6.rb                               # ../AC6/combined.json and ../AC6/cross_framework_table.md
```

- **Framework cells.** A cell may name `"framework": "<name>"` and `"front": "own" | "caddy"`.
  With a `"binary"` it is the Crystal workload server above (the amber rows: `amber` is AC1's
  D-new build; `amber-premium` the same source with the compiler `D-premium` once that compiler
  is pinned in `tools.lock.json`). Without one, the harness drives the framework only through
  `../frameworks/<name>/` (the AC6 interface): the first load generator runs
  `build.sh OUT_DIR` from `git archive` of the session's commit (at most an hour), the build must
  write `OUT_DIR/<name>.tar.gz` and a `build.json` naming the tarball's sha256, and the builder
  copies the tarball over the private network to each target, where its sha256 is checked
  before it is unpacked into `/opt/r28/<name>/` (the folder `build.sh` installs its toolchain
  under, so absolute paths agree). `run.sh` (at the top of the tarball or inside its one
  top-level folder) starts as the systemd unit `amber-bench` with `PORT`, `MODE` (`tls`, or
  `plain` behind Caddy), `BIND`, `TLS_CERT` and `TLS_KEY` (the session's ECDSA P-256 pair), and
  must `exec` the server. A framework whose build or install fails is recorded in
  `session/session.json` (`frameworks_failed`, with the log tail) and its cells are dropped.
  `framework.json` may list `target_apt` rows (`{spec, sha256}`) for runtime packages the target
  needs; they install through `apt_pinned.sh` like the lock's.
- **Caddy front.** `frameworks/caddy/run.sh` runs as the unit `amber-bench-front` on `PORT`
  (`UPSTREAM_PORT` 41020), in front of the framework on `127.0.0.1:41020` in `MODE=plain`.
- **Process tree.** CPU per request comes from each unit's cgroup `cpu.stat` `usage_usec` (every
  process in it, exited ones included) and memory from `smaps_rollup` Pss summed over every
  process in each unit (`tree.tsv`, one line per unit per second plus a `tree` line). Each
  unit is reported apart in `cpu.json` (`units`) and `per_connection.json` (`process_tree`), and
  for AC6 cells `cpu_microseconds_per_request` and `smaps.tsv` carry the sums. Only the Crystal
  workload server gets SIGUSR1 (its collector statistics), so allocation per request is n/a
  for every other server.
- **Smoke.** Before a framework variant's first measured run on each pair,
  `frameworks/smoke.rb --host TARGET --port PORT --scheme https` runs from the load generator and its output is kept in
  `smoke/` (a failing smoke is recorded and the cells still run).
- **Idle cells** hold 1,000 TLS connections against the own front. A server that closes idle
  keep-alive connections on its own timeout shows it as `established_on_target` below
  `held_by_client`; `idle.json` gives memory per connection both ways.
- **Sessions.** One framework per session, with the amber row's own-front cells beside it on
  the same droplets as a reference; `make_ac6_cells.rb` refuses a cells file whose estimate
  passes 3 hours per droplet.

`round28.rb resolve cells/AC0.json` refreshes the apt pins in `tools.lock.json` (Ubuntu's
archive drops superseded versions, so pins age); commit the diff before the next session.
`round28.rb cleanup` destroys every droplet tagged `amber-capacity` and the harness's VPCs.

## What a session does

1. **Preflight.** No droplet tagged `amber-capacity`, no leftover `amber-capacity-*` VPC, and the
   workload source plus this harness committed, so every run names a commit.
2. **Machines.** A private VPC; per pair a target (`target_size`) and a load generator
   (`loadgen_size`); one calibration droplet. Every name carries an expiry time
   (`...-expYYYYMMDDHHMM`, three hours out) and the tag `amber-capacity`.
3. **Pinned tools.** `tools.lock.json` pins the image by ID, every apt package by exact version
   and archive SHA256 (the install fails if apt would add anything unlisted), and every download
   (oha, the Crystal compiler tarball, FlameGraph) by sha256.
4. **Build.** The first load generator builds `benchmarks/schema_contract_http_server.cr` from
   `git archive <commit>` with the cell file's compiler and flags (`-Dbenchmark_diagnostics` adds
   the SIGUSR1 collector-statistics hook; no route is added). It records the compiler version,
   the build command, the binary sha256, and the link proof (`ldd`, `readelf -d` NEEDED,
   `nm -D --undefined-only`). The same binary, checked by hash, goes to every target.
5. **Calibration** (PLAN 11a.3). Per pair: `iperf3` and `ping` over the VPC, then the load
   generator drives a 4-process responder on the calibration droplet at 16 and 64 connections.
   The calibration droplet is destroyed before measured runs begin.
6. **Cells.** Pairs run at the same time. Per cell: a warmup, then `runs_per_cell` measured runs
   in rotating cell order, each followed by a keep-alive-off run (`handshake/`), then one
   separate profiling run per cell (perf perturbs a 1-vCPU target, so measured runs stay clean).
7. **Cleanup.** In an `ensure` step: delete every tagged droplet and the VPC, then save
   a `doctl` listing of the tagged droplets and remaining harness VPCs to
   `<card>/<session id>/cleanup/doctl-after.txt`; the session exits non-zero if anything remains. `session/session.json` records the
   droplets, prices, droplet hours and estimated cost.

## Files per measured run (`<card>/<cell>/pair<k>-run<n>/`)

| File | Contents |
|---|---|
| `load.json` | oha output (requests per second, latency percentiles, status codes, errors) |
| `cpu.json` | server utime+stime delta from `/proc/<pid>/stat` divided by completed requests |
| `proc_stat.tsv` | target `/proc/stat` each second (steal included) |
| `loadgen_proc_stat.tsv` | load generator `/proc/stat` each second |
| `smaps.tsv` | server Rss, Pss, Anonymous each second from `smaps_rollup` |
| `gc.tsv` | collector statistics each second (heap, free, unmapped, since-GC, total bytes, collections) |
| `sockstat.tsv` | `/proc/net/sockstat` TCP line each second |
| `slab.txt` | `slabtop -o -s c` before and after |
| `alloc.json` | GC `total_bytes` delta per completed request |
| `per_connection.json` | process and kernel memory per active connection (idle-connection counts are AC1 cells) |
| `wire.json` | private-interface byte and packet deltas, both machines, per request |
| `sample.pcap` | 2-second `tcpdump -s 128` sample, captured on the load generator |
| `handshake/` | a keep-alive-off run (new TCP connection per request): `load.json`, `cpu.json` |
| `environment.json` | droplets, image, kernel, lscpu, compiler, build command and flags, commit, binary hashes, link proof, tool pins, prices, the exact oha commands |
| `snapshots.json` | the raw before/after readings the JSON files were computed from |
| `tree.tsv` | each second, per unit of the server and summed: process count, Rss, Pss, Anonymous |

Per cell and pair, `pair<k>-profile/` holds `perf.svg`, `perf.folded`, `perf.txt.gz` and the
profiling run's `load.json`. Per pair, `pairs/pair<k>/` holds `iperf3.json`, `ping.txt`,
`calibration/`, host facts and the target service's accounting and journal.

## Variables (PLAN section 3)

A cells file lists cells by transport (`T0` today; `T1`/`T2` land with AC1 and AC3),
dependency chain (`compiler` names an entry in `tools.lock.json`), payload (`P0` empty-body GET
on a filler route, `P1` schema JSON, `P2` schema CBOR, `P3` COSE), connections, and route table
(`R1002` = 1,000 filler routes plus the two measured endpoints).

## Exclusion rules (`analyze.rb`)

A run is excluded only for a recorded reason, and stays in `summary.json` with it: any non-2xx
or client error; target steal above 10% for more than 5 seconds; load-generator CPU mean above
70%; any missing section 4 file.
