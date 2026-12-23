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

## Where the results live

Git holds what a person reads or runs. One archive on a GitHub release holds the raw output.

| Path in `round28/` | Where |
|---|---|
| `harness/`, `frameworks/` | Git, every file |
| `AC<n>/` and `attempts/`: files ending in `.md`, `.rb`, `.sh` or `.cr` | Git |
| `AC<n>/` and `attempts/`: every other file | the release archive |

`../.gitignore` states the same rule, so fetched results and a new session's output stay out of commits.

The analysis scripts read the raw files, so fetch them first (a 142 MB download, 594 MB in 83,467 files):

```sh
/usr/bin/ruby fetch_raw_results.rb
```

It downloads `round28-raw-results.tar.gz` from the release
[`benchmark-data-round28`](https://github.com/amberframework/amber/releases/tag/benchmark-data-round28), checks
it against the SHA-256 in `raw_results.lock.json`, checks every file against `raw_results.sha256.gz`, and only then
writes the files to the paths the scripts read. `--from FILE_OR_URL` takes the archive from somewhere else, with the
same checks. To check the files in place later:

```sh
cd .. && gzip -dc harness/raw_results.sha256.gz | shasum -a 256 -c --quiet
```

`pack_raw_results.rb COMMIT OUT_DIR` made the archive from tag `v2.0.0-beta.24` (commit f8f542f4), the last
release whose tree holds these files; the same commit gives the same archive again. You can also
[read them there on GitHub](https://github.com/amberframework/amber/tree/v2.0.0-beta.24/benchmarks/digitalocean/round28).

The scripts changed after some tables were published, so running them again gives those tables other columns and, in
AC6, leaves out the rows that `analyze_ac6.rb` lists as superseded. `git log` on a table names the commit that wrote it.

## What each card adds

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

AC3 (HTTP/2 over TLS 1.3, post-quantum key exchange) runs six sessions, two waves of three
(`cells/make_ac3_cells.rb` writes them and states the trim of the full sweep in its header):

```sh
/usr/bin/ruby cells/make_ac3_cells.rb                      # writes cells/AC3-*.json with each session's estimate
/usr/bin/ruby test/check_ac3_analysis.rb                   # laptop check of analyze.rb on a hand-made h2load report and captures
/usr/bin/ruby round28.rb session cells/AC3-t1.json         # wave 1: AC3-t1, AC3-t2-p1, AC3-t2-p0 (each later one --alongside the earlier ids)
/usr/bin/ruby round28.rb session cells/AC3-t2-p1.json --alongside ac3-<id of t1>
/usr/bin/ruby analyze.rb ../AC3/<session id>
```

What AC3 adds:
- **Transports T2 and T2c.** h2load (nghttp2 1.69.0, the newest that builds with C++20) drives HTTP/2 over TLS 1.3 with ALPN h2 (T2)
  and prior-knowledge h2c (T2c), `-m` streams per connection (cell key `streams`), 4 threads.
  `load.json` is written in oha's shape from `h2load.txt` and h2load's per-request log
  (`remote/h2load_report.rb`: p50/p90/p99 from every request, a latency histogram; the log is
  deleted). HTTP/2 cells have no new-connection run (h2load has no keep-alive-off mode).
- **The HTTP/2 tools, built once per session** (`"h2tools": true`, `remote/build_h2tools.sh`):
  OpenSSL 3.5.10, libev, c-ares and nghttp2 from release tarballs pinned by sha256 in
  `tools.lock.json`, into `/opt/amber-bench/h2tools` on the builder, packed and copied to every
  load generator by sha256. OpenSSL 3.5's `s_time` runs T1 full handshakes; `run_full_handshakes.cr`
  (16 processes, a full handshake with ALPN h2, preface, SETTINGS and one GET each) runs T2's;
  `hold_idle_connections.cr --http2` holds T2 idle connections. All clients offer
  X25519MLKEM768 and X25519 key shares (h2load `--groups=*X25519MLKEM768:*X25519:P-256`).
- **D-new on Beryl main.** A binary's `"shards"` key names a `benchmark_shards` entry in
  `tools.lock.json`; `round28.rb` installs that shard.lock (or the repository's) with
  `minecart install --frozen` (sha256-v2 checksums checked) on the laptop and streams `lib/` into
  the builder's source tree. AC3's D-new uses `shards/dnew-beryl-7ae0e3b` (Beryl 7ae0e3b).
- **Server settings per cell**, as workload-server flags: `http2_server` (`--http2`,
  Amber::HTTP2::DualProtocolServer with `--max-concurrent-streams=256`), `kx` (the plan's
  `kx_groups` list as `--tls-groups`; D-old cells keep AC1's groups), `hpack_table_size`
  (`--hpack-table-size` on the server and h2load's `--header-table-size`, so both directions'
  tables match), `trim_response_headers` (`../AC3/HEADERS.md`). A server process serves every
  cell with the same binary and arguments, so T1 and T2 cells of one setting share it.
- **Proof of the group.** Every TLS cell's first run on each pair captures its connection setup
  (`tls_handshakes.pcap`, both directions, full length), as do the new-connection and
  full-handshake runs. `analyze.rb` follows each ServerHello (through a HelloRetryRequest) to the
  negotiated group, cipher and resumption, measures the handshake's bytes each way (ClientHello,
  the client's and server's handshake records, and the same flights as frames on the wire), and
  marks a cell invalid (`group_check`) when a group differs from its `kx` (0x11EC
  X25519MLKEM768, 0x001D X25519). ALPN is encrypted in TLS 1.3, so it comes from h2load's report
  (every T2 run), `openssl s_client -alpn` (`tls_probe.txt`) and `nghttp -nv` (`http2_probe.txt`,
  which also records the server's SETTINGS and the reply's headers).
- **Profiles** are charged by `analyze.rb` to categories (ML-KEM, handshake math, TLS records,
  HPACK, HTTP/2 framing, routing, JSON and schema, allocation, GC, kernel) by each stack's
  leaf-most matching frame (`profile_cpu_share_percent`); a heuristic beside the flame graph.

AC6 (Amber against other frameworks, TLS 1.3 on every row) adds framework cells:

```sh
/usr/bin/ruby cells/make_ac6_cells.rb                      # AC6-smoke.json, AC6-amber.json, AC6-<framework>.json for each landed framework
/usr/bin/ruby round28.rb session cells/AC6-smoke.json      # 1 pair, 1 short run per cell
/usr/bin/ruby round28.rb session cells/AC6-go-nethttp.json --alongside ac6-202612041200
/usr/bin/ruby analyze.rb ../AC6/<session id>
/usr/bin/ruby analyze_ac6.rb                               # ../AC6/combined.json and ../AC6/cross_framework_table.md
```

- **Framework cells.** A cell may name `"framework": "<name>"` and `"front": "own" | "caddy"`.
  With a `"binary"` it is the Crystal workload server above (the amber row: AC1's D-new
  build). Without one, the harness drives the framework only through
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
  `held_by_client`; `idle.json` gives memory per connection both ways. Each reading also records
  `seconds_since_holder_started` (an upper bound on how long the oldest connection had been held),
  and `idle.json` the whole hold time, so a reading taken under a server's keep-alive timeout
  measures open idle connections. A cell's `server_env` adds to run.sh's environment (for example
  an `AMBER_SERVER_*` override) and is recorded in `idle.json` and `environment.json`.
- **Superseded sessions.** `analyze_ac6.rb`'s `SUPERSEDED` names a session's rows that a later
  session measured again; they stay in the session folder and the Sessions table but leave every figure.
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
