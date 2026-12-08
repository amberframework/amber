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

**Apt pins.** Ubuntu withdraws a package version when it publishes a newer one, and a withdrawn pin stops
a session in setup. `/usr/bin/ruby check_apt_pins.rb` checks every pin in `tools.lock.json` against the
noble, noble-updates and noble-security indexes, whose signatures `gpgv` checks against
`ubuntu-archive-key-2018.gpg`; it names each withdrawn pin and exits 1, and `--update` writes the newest
version and hash. Every session runs it before creating anything. `test/check_apt_pin_rule.rb` tests it offline.

**Cells files waiting for a commit** hold values that start with `FILL_IN`; sessions stop and name them.

AC11 (WebSockets over HTTP/1.1 against HTTP/2 extended CONNECT, RFC 8441, both on TLS 1.3) runs AC5's
game cells (`ac5_game.rb`, `remote/run_game_cells.rb`) once per transport cell on the same pairs:

```sh
/usr/bin/ruby test/check_ac11_analysis.rb                          # laptop check: order, transport proof, GC pauses per minute, combine
/usr/bin/ruby ac11_game.rb dry-run cells/AC11.json KIT_REPO        # the whole plan, read-only (doctl lists and prices only)
/usr/bin/ruby ac11_game.rb session cells/AC11.json KIT_REPO        # create, build, run, fetch, destroy
/usr/bin/ruby combine_ac11.rb ../AC11 ../AC11/<session id> [...]   # combined.json and combined_table.md
```

What AC11 adds:
- **Transport cells.** `transport_cells` lists `{label, transport: h1|h2, relay_environment, generator_arguments}`;
  each runs a ramp and holds by AC5's rule, every phase on a fresh relay, with `relay_load --transport`.
  The order rotates by one cell per pair, so with two cells each transport goes first on every other pair.
  `relay_environment` overrides the relay's production YAML per cell (Amber's `AMBER_SERVER_*` variables),
  so tuned and default cells can run in one session.
- **Transport proof per phase.** `alpn_probe.txt` (openssl s_client `-tls1_3 -alpn` offering h2 and
  http/1.1, http/1.1 alone, h2 alone) and each generator process's reported transport; a disagreement
  fails the phase, and with `require_generator_transport_report` a silent generator does too. A
  transport the generator (no `--transport` flag) or the relay (no h2 in ALPN) cannot speak is
  recorded as unavailable and skipped.
- **Relay collections.** `GC_PRINT_STATS=1` on the relay (`relay_gc_stats`); `relay_gc_journal.txt` and
  `gc_events.tsv` per phase, and per step `gc_collections` and pause p50/p99/max from
  "Complete collection took" (`remote/ac11_measures.rb`).
- **Amber's runtime shards for the relay** (Mica and Beryl from beta.17 on) are installed beside it by the
  pinned minecart from Amber's `shard.lock` (`install_shards`), for AC5's driver too.
- **Load-generator steal.** A measured minute in which the load generator lost more than `loadgen_steal_limit`
  (0.5%) of its CPU time to other tenants is disturbed (`Ac11Measures.loadgen_steal`, with the H2F-6 figures
  behind the limit). A hold with a disturbed minute decides neither held nor failed and runs again, up to
  `disturbed_repeats` (2) times; a count still undecided stays open and the next lower one is tried, so the pair
  gives a range. A ramp that stopped in a disturbed minute runs again too. `analyze_ac11_final.rb` tables each
  hold's disturbed minutes. Checked by `test/check_loadgen_steal.rb` on H2F-6's recorded files.
- **Equal load.** With `equal_load_games` (175 rooms, 700 players) every cell first runs that count for at least
  5 measured minutes on a fresh relay, back to back in the pair's order, whatever its ramp reaches later.
  `analyze_ramp_step.rb SESSION_DIR 700` gives CPU per message handled and KiB per player above rest per pair
  and at the median.
- **Pair deadline.** A phase that cannot end before `pair_deadline_seconds` is skipped and its count recorded as
  undecided; repeats also leave the cells still to run their usual time.
- **Local smoke** (`smoke/`): `make_smoke_inputs.rb` writes a folder that `run_container_smoke.sh` builds
  into an Apple container (static relay and relay_load from the same trees, Ubuntu 24.04 with systemd,
  apt pinned by `smoke/apt-smoke.txt`) and runs `remote/run_ac11_cells.rb` in against 127.0.0.1.
