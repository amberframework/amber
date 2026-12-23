# AC5 results: co-op players per $4 droplet (game kit relay, WebSockets on TLS 1.3)

Card AC5 of the Amber capacity program (vault `plans/amber-capacity-2026-12-03/PLAN.md`, section 7 "AC5", paper trail per section 10). Session f117bd34, 2026-12-03/04 (UTC). The raw files this page names (`summary.json`, `session.json`, every run folder) are in a release archive: `/usr/bin/ruby ../harness/fetch_raw_results.rb` puts them back ([where the results live](../harness/README.md#where-the-results-live)).

## Answer

| | Players (rooms of 4) |
|---|---:|
| **Every droplet measured held** (lowest of 6 pairs) | **200** (50 rooms) |
| Median of 6 pairs | 300 (75 rooms) |
| Best pair (a quiet host) | 600 (150 rooms) |
| Shipped default cap (`max_active_games` 60) | 240 (60 rooms) |

A pair's ceiling is the largest count it held for 10 measured minutes in a row, with every minute at p99 delivery at or under 50 ms and nothing lost:
- no lost or undelivered message;
- no phone gone and no rejoin;
- every game running;
- at least 32 MiB of MemAvailable.

Across the six held pairs (60 measured minutes, 25.1 million timed deliveries, 2.4 to 7.2 million per pair):
- the worst minute's p99 was 45.4 ms;
- 0 messages were lost, 0 undelivered, and 0 phones left.

**What sets the ceiling is the delivery tail, not throughput.** At 600 players the relay used 36% of its one vCPU and the machine was 50% busy. Two things push the p99 past 50 ms long before the CPU is full:
- **The relay's own garbage collector.** Boehm full collections run about once a second at 300 to 500 players, average 19 to 28 ms, and reach 53 to 76 ms. The relay is single-threaded (`-Dwithout_mt`), so every message waiting during a collection waits it out.
- **The droplet's host.** Hosts split into two groups (see "Why the pairs differ"). Quiet hosts (steal ≤ 0.03%) cost the relay 20 to 22 µs of CPU per message handled and held 500 to 600 players. Busy hosts (steal peaks 1.6 to 3.5%) cost 32 to 34 µs and held 200 to 300. A $4 droplet buyer cannot pick the host.

## H6 against the result

| Prediction (PLAN H6) | Result |
|---|---|
| One $4 droplet carries at least a few thousand concurrent co-op players at p99 under 50 ms | **Refuted.** Median 300, lowest 200, best 600: about a tenth of "a few thousand". By memory alone the droplet would reach roughly 1,500 players (below); by CPU roughly 1,200 (at 600 players the one vCPU was 50% busy: the relay 36%, TLS included, and the kernel's network work most of the rest). The tail-latency rule binds first. |

## Method

**Machines.** DigitalOcean nyc1, each session in its own VPC (private network) shared by its three pairs:
- target: `s-1vcpu-512mb-10gb` ($4/month, 1 vCPU, 512 MiB, 0.5 TB transfer);
- load generator: `s-8vcpu-16gb-intel`.

Both run Ubuntu 24.04 (image 255376831, kernel 6.8.0-149). Droplets carry the tag `amber-capacity` plus a session tag, and an expiry time in their names. Every session ends by destroying its tag and listing it empty with `doctl` (`cleanup/doctl-after.txt`).

**Relay.**
- The kit's sample game relay, `amberframework/amber_game_kit` at 6062d7f (branch `bench/ac5-players-per-droplet`), on Amber c49aa654 (the commit the relay's `shard.lock` pins). It is built on the load generator from `git archive` of both.
- Compiler: crystal-alpha D-new 1.22.3-incremental-8_2, from the pinned Homebrew tap, every download checked by sha256 (`session/compiler-install-D-new.txt`).
- Flags: `--release --mcpu=x86-64-v2 -Dwithout_mt`, as the kit's production relay build.
- It serves WebSockets on TLS 1.3 through Amber's `tls_listener` (Beryl). Each pair records an `openssl s_client -tls1_3` proof: `TLSv1.3`, `TLS_AES_128_GCM_SHA256` (`ramp/tls_probe.txt`).
- One ECDSA certificate covers the target addresses, and the relay secret is generated on the target.
- The relay runs under systemd, `AMBER_ENV=production`, logging at `warn` (the shipped production setting is `info`; at `info` the relay writes a line per connection, which this run left out). Binary sha256: game_relay `68363b3e…e647`, relay_load `1816d05a…4e47`, the same in every session.

**Caps lifted.** All phones come from one load-generator address, so the relay's per-network and total caps would refuse them long before the relay strains. `game_limits` `max_active_games`, `max_rooms_in_memory`, `max_connections_per_network` and `max_new_rooms_per_network_per_hour` are set to 1,000,000, `game_cost` is lifted, and the `tls_listener`'s per-visitor and `max_open_connections` limits are lifted (`session/relay-production-p*-target.yml`). The measured ceilings are what the relay carries; the shipped caps (60 games, 320 open connections) are what it admits.

**Load.** The kit's `tooling/relay_load` generator (`relay_load_main.cr`), built `--release -Dpreview_mt -Dexecution_context`.
- Each room seats 4 players: the host phone and 3 guests, all relay-fed (`--p2p off`, the worst case: every message goes through the relay).
- Each phone sends compact positions 6 times a second (`web/kit/peer_motion.js` `POSITION_SEND_MS` 167).
- Each host sends world snapshots 2.61 times a second with a 2,500-byte pad (the generator's defaults, measured active play).
- Every position and world carries a per-sender sequence number (about 6 bytes per position), so a gap shows a lost message. After each step the generator waits 1 s and counts every sent message that never arrived as undelivered.
- Four generator processes share each step, each with its own rooms (game numbers offset by 1,000,000) and 2 worker threads. Their reports merge step by step: counts summed, p50/p99/max the highest of the four (an upper bound on the true merged percentile). Why four processes: see "Exclusions".

**Load-generator calibration.** PLAN 11a.3c asks for a calibration cell. This card measures the generator's headroom in every step instead: the load generator's busy share, from its own `/proc/stat`, with any step over 70% excluded. Each pair also records `pairs/pair<k>/iperf3.json` and `ping.txt` for the private link.

**Phases.** Each pair ran a fresh relay for each phase:
1. **Ramp:** 25 to 300 rooms in 25-room steps, 60 s each after a 10 s warmup. It stops at the first step that fails the pass rule.
2. **Hold:** 10 consecutive 60 s steps (5 s warmup) at the last passing count. If a minute fails, it steps down 25 rooms, up to 3 attempts.

The ceiling is the count of the hold that passed. A pair whose holds all fail counts as 0.

**Pass rule per minute:**
- p99 delivery ≤ 50 ms;
- deliveries > 0;
- 0 lost, 0 undelivered, 0 phones gone, 0 rejoins, 0 games refused;
- every game running, with players = screens + games running = 4 × rooms;
- MemAvailable ≥ 32 MiB on the target.

A minute is excluded, not passed, when the load generator is over 70% busy. None was (highest 30.3%).

**Measurements.** A sampler on the target records the following once a second (`relay.tsv`, `proc_stat.tsv`, `sockstat.tsv`):
- the relay's utime and stime, RSS, PSS and anonymous memory;
- the machine's MemAvailable and unreclaimable slab;
- `/proc/stat`, including steal and softirq;
- socket counts.

Per step, `run_game_cells.rb` `step_figures` computes:
- relay CPU per message handled (in + out) and per relayed message;
- relay memory per room and per player, and machine memory per player (all against the relay at rest);
- payload bytes per player per second;
- wire bytes from the target interface counters over the whole hold.

Kernel slab per player comes from the ramp only (a hold reuses the ramp's slab pages; review 2).

## Results

### Ceiling curve: players against p99 delivery (ms), ramp, every pair

Pairs from session `ac5-202612040148` (the headline session) and `ac5-202612040221` (the replication, the same cells file and binaries). The table is from `combine_ac5.rb`.

| Players | 0148/pair1 | 0148/pair2 | 0148/pair3 | 0221/pair1 | 0221/pair2 | 0221/pair3 |
|---:|---:|---:|---:|---:|---:|---:|
| 100 | 1.8 | 3.0 | 3.3 | 6.5 | 8.8 | 7.1 |
| 200 | 3.0 | 7.7 | 6.9 | 12.3 | 17.4 | 10.7 |
| 300 | 6.8 | 34.5 | **52.9** | 21.3 | 23.0 | 18.4 |
| 400 | 11.4 | 31.4 |  | 25.0 | 38.2 | 30.0 |
| 500 | 15.7 | **64.9** |  | **64.3**† | **76.0** | 38.6 |
| 600 | 33.6 |  |  |  |  | **50.4** |
| 700 | **54.4** |  |  |  |  |  |
| **Held 10 min** | **600** | **200** | **200** | **300** | **300** | **500** |

Bold figure: the step failed the pass rule. †: one generator process strained before the others finished the step; the figure is the highest p99 of the processes that reported it.

A minute at a count is easier than ten in a row. Three pairs passed 400 players in the ramp and then failed a 10-minute hold at 400:
- 0148/pair2 failed 400 in minute 5 and 300 in minute 2, then held 200;
- 0221/pair1 failed 400 in minute 1, then held 300;
- 0221/pair2 failed 400 in minute 6, then held 300.

The tail is spiky: a collection or a burst of steal that lands in one minute is enough to fail it.

### Each pair's held hold: CPU and memory

| Pair | Ceiling | Hold attempts | Relay CPU (of 1 vCPU) | Machine busy | Steal (max minute) | Relay CPU µs per message handled | Relay RSS MiB | Relay KiB per player | MemAvailable min MiB | Load gen busy (max) |
|---|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 0148/pair1 | 600 | 600 held (worst minute p99 27.8) | 35.8% | 50.2% | 0.03% | 22.4 | 117.1 | 182.8 | 189 | 10.0% |
| 0148/pair2 | 200 | 400 failed, 300 failed, 200 held (22.9) | 17.2% | 25.8% | 2.11% | 32.3 | 43.1 | 168.7 | 270 | 16.6% |
| 0148/pair3 | 200 | 200 held (26.8) | 17.5% | 26.5% | 3.51% | 32.9 | 43.1 | 168.9 | 270 | 17.1% |
| 0221/pair1 | 300 | 400 failed, 300 held (30.9) | 26.3% | 38.0% | 1.63% | 33.0 | 57.2 | 160.4 | 254 | 20.4% |
| 0221/pair2 | 300 | 400 failed, 300 held (37.9) | 27.0% | 41.0% | 3.15% | 33.9 | 56.8 | 159.5 | 253 | 23.3% |
| 0221/pair3 | 500 | 500 held (45.4) | 26.7% | 39.8% | 0.02% | 20.2 | 93.5 | 171.1 | 215 | 30.3% |

Medians over every held minute of all six pairs (`combined.json`):

| Measure | Value |
|---|---:|
| Relay CPU per message handled (each message in or out) | 32.3 µs |
| Relay CPU per relayed message (one in, its copies out) | 129.5 µs |
| Machine CPU per message handled (relay, kernel network and TLS, everything) | 47.3 µs |
| Relay memory per room (RSS above the relay at rest, 10.6 MiB) | 675 KiB |
| Relay memory per player | 169 KiB |
| Kernel unreclaimable slab per player (ramp) | 3.8 KiB |
| Machine memory per player (MemAvailable drop) | 176 KiB |
| Lowest MemAvailable in any held minute | 189 MiB |

Memory is far from the limit. At 600 players the droplet still had 189 MiB available. At about 176 KiB a player, it would reach the 32 MiB floor near 1,500 players.

### Bytes per player per second

| Measure | Bytes per player per second |
|---|---:|
| Relayed payload the player sends (positions, and the host's worlds) | 2,110 |
| Relayed payload delivered to the player | 10,750 |
| Relayed payload, sent plus delivered (`payload_bytes_per_player_per_s`) | 12,855 |
| Target network interface, in | 3,830 |
| Target network interface, out | 12,760 |

The wire figures come from `analyze_ac5.rb` (`held_wire_*` in each session's `summary.json`); the payload figures from the merged generator reports. Each player costs about 46 MB of outbound transfer per hour (12,760 B/s × 3,600). The droplet's 0.5 TB monthly transfer allowance therefore covers about 10,900 player-hours of relay-fed play a month: 300 players playing nonstop would use it in about 36 hours. With direct links on, guests whose link opens do not go through the relay, and these figures fall with the share of linked guests. This card measured the relay-only worst case.

## Why the pairs differ

The six pairs fall into two groups with nothing in between:

| Group | Pairs | Steal (max minute) | Relay CPU µs per message | Ceilings |
|---|---|---:|---:|---|
| Quiet host | 0148/pair1, 0221/pair3 | ≤ 0.03% | 20.2 to 22.4 | 600, 500 |
| Busy host | the other four | 1.6% to 3.5% | 32.3 to 33.9 | 200, 200, 300, 300 |

All six targets report the same virtual CPU (`DO-Regular`, `CPU @ 2.0GHz`, `pairs/pair*/target-host.txt`). On a busy host the same work costs the relay about 50% more CPU time, and steal bursts add their own stalls. Load-generator busy share is also higher in those pairs: at 300 players in the ramp, 0148/pair2 and pair3 read 17% against 7% for 0148/pair1. The four generator processes report near-equal p99s in every step (`delivery_p99_ms_by_process` in each `relay_load.jsonl`), so the delay is on the relay side, not in one generator process.

## What the collector costs, and what one setting buys (input for AC6)

Two side sessions isolated the delivery tail (both printed Boehm GC statistics with `GC_PRINT_STATS=1`).

**`ac5gc-202612040125`** (2 pairs, 300 and 400 players, single-process generator):

| Phase | Relay collections | Relay pause mean / max | Generator pause mean / max |
|---|---:|---:|---:|
| Defaults | 145 to 151 in about 146 s | 18.9 to 22.2 ms / 53 ms | 24.8 to 41.1 ms / 106 ms |
| Relay starting heap 256 MiB (`AMBER_SERVER_GC_INITIAL_HEAP_MIB`) | 4 (no step ran) | 0.4 to 0.5 ms / 0.8 ms | 14.0 to 27.2 ms / 50 ms |
| Generator starting heap 4 GiB | 146 | 20.3 to 24.1 ms / 72 ms | 2 collections per pair: 2 to 3 ms, then 416 to 449 ms |

- The 256 MiB starting heap all but removed the relay's collections. But it reserved enough to put the 512 MiB droplet under the 32 MiB MemAvailable floor before the first step, so that phase stopped at once ("memory floor"). A starting heap that large does not fit this droplet.
- The single-process generator's own pauses (25 to 41 ms) inflated the measured tail. That is why the headline sessions split the generator into four processes, each with a quarter of the heap: its pauses fell to 5 to 11 ms on average.

**`ac5tune-202612040141`** (2 pairs, 300 to 500 players, four-process generator):

| Relay setting | Collections per phase | p99 at 300 / 400 / 500 players | Relay RSS at 500 players |
|---|---:|---|---:|
| Defaults | 199 to 202 in about 215 s | 13.5–21.1 / 19.5–37.7 / 40.7–41.2 ms | 93 to 94 MiB |
| `GC_FREE_SPACE_DIVISOR=1` | 80 to 81 | 5.2–8.6 / 12.3–21.8 / 24.8–33.0 ms | 106 MiB |

With `GC_FREE_SPACE_DIVISOR=1`, Boehm lets the heap grow to about twice the live data before it collects, instead of collecting when a third of the heap is free. Collections came 60% less often, and p99 fell by 19 to 61% at every count, for about 12 to 25 MiB more resident memory. Each pause stayed about as long (mean 22 to 26 ms with defaults, 26 to 28 ms with the setting), so this setting moves the ceiling, but the collector still bounds the tail. AC6 decides whether generated relays ship it. This card measured defaults, as shipped.

## Exclusions and superseded runs

- **`ac5-202612040059`** (3 pairs: ceilings 300, 300, 200) is kept but superseded. It ran one generator process with 6 workers. The GC diagnostic then showed that the generator's own collections (25 to 41 ms) were inflating the tail it measured, so its ceilings mix the relay's tail with the generator's. Its figures agree with the headline sessions within the host spread; the published numbers come from the four-process sessions only.
- **`ac5gc-202612040125` and `ac5tune-202612040141`** are diagnostics with short phases and changed GC environments. They are not ceiling measurements.
- **Under `attempts/`:**
  - `AC5-smoke-202612040025`: 1 pair, 100 players, pipeline check;
  - `AC5-interrupted-202612040036`: stopped by hand during the first full run; its droplets were destroyed and the tag listed empty;
  - `AC5-smoke2-202612040049`: 1,200 players at p99 729 ms, which set the ramp range;
  - `AC5-smoke3-202612040140`: the first four-process generator run.
- **Excluded minutes:** none. No minute had the load generator over 70% busy, and no ramp was limited by the generator (`ramp_limited_by_generator` false for all six pairs).

## Caveats

- **The p99 is an upper bound.** The merged figure is the highest of the four processes' own p99s, not the p99 of the pooled samples. The true pooled p99 is at or below it, so a ceiling can only be understated, not overstated.
- **A step on which one process strained first** is absent from the merged report and appears only in that process's own `relay_load.g<k>.jsonl` (the † cells above). The pair's ramp stop and hold count are not affected.
- **Clocks.** Delivery time is measured on the load generator, which both sends and receives, so no cross-machine clock enters it. The target's clock offset is recorded in `clocks.txt`.
- **Sequence numbers** add about 6 bytes to each compact position and a `n` field to each world. The bytes-per-player figures include them.
- **Kit commit.** The measured kit commit is 6062d7f. The branch head 104d313 changes only a comment in the generator.
- **Six pairs, two host groups.** With 2 quiet and 4 busy hosts, the median (300) is a fair central figure, but the share of quiet hosts in nyc1 at other times is unknown. The floor (200) is what we can promise.
- **Review notes N1/N2 (review 2, MINOR, open).** Both can only make a minute fail, never pass, so they can only understate a ceiling:
  - N1: when a receiver has no baseline for a stream (after a rejoin or a host change), the undelivered count takes the stream's whole history. This happens only on paths that a rejoin already fails.
  - N2: a message later than the 1 s drain counts as undelivered, so a very late message reads as a lost one. No held minute had a delivery over 1 s; the worst held maximum was 217.2 ms.

## Reproduce

From the amber repository's `benchmarks/digitalocean/round28/harness`, with `doctl` signed in and a kit checkout:

```
/usr/bin/ruby ac5_game.rb session cells/AC5.json <path to an amber_game_kit checkout at 6062d7f>
/usr/bin/ruby analyze_ac5.rb ../AC5/<session id>
/usr/bin/ruby combine_ac5.rb ../AC5 ../AC5/<session id> ../AC5/<another session id>
```

The session creates, uses and destroys its own droplets; `ac5_game.rb cleanup <session id>` destroys a session's tag by hand.

## Cost

| Session | Droplet cost (estimated) |
|---|---:|
| ac5-202612040148 (headline) | $0.28 |
| ac5-202612040221 (replication) | $0.30 |
| ac5-202612040059 (superseded) | $0.28 |
| ac5gc-202612040125, ac5tune-202612040141 | $0.07, $0.08 |
| smokes 1 to 3 | $0.08 |
| **Total** | **about $1.09** (plus the interrupted run's few minutes) |

## Paper trail

| Item | Where |
|---|---|
| Harness scripts | `harness/ac5_game.rb`, `harness/remote/run_game_cells.rb`, `harness/remote/build_game.sh`, `harness/remote/game_target_sampler.sh`, `harness/analyze_ac5.rb`, `harness/combine_ac5.rb`, `harness/cells/AC5*.json`. Each session records the harness commit it ran (`session/session.json` `amber_harness_commit`; f3a65bc2 for the headline session, c993c1a5 for the replication; neither commit changed a harness script after 337fca15). Those commits are on `crimson-knight/amber` branch `bench/round28-ac5-game`, where the sessions ran; the same work was then rebased onto `v2-dev` for the merge, which changes the SHAs but not the scripts |
| Generator | `amberframework/amber_game_kit` `tooling/relay_load/`, branch `bench/ac5-players-per-droplet`, commit 6062d7f (measured) |
| Environment for every run | `AC5/<session>/pair<k>/environment-pair<k>.json`, plus `session/session.json` (the tool lock with every sha256, droplet records, prices) |
| Raw tool output | every phase folder holds: `relay_load.g<k>.jsonl` and `generator.g<k>.out` (each process), `relay_load.jsonl` (merged), `relay.tsv`, `proc_stat.tsv`, `sockstat.tsv`, `loadgen_proc_stat.tsv`, `relay_journal.txt`, `tls_probe.txt`, `clocks.txt`, `snapshots.json`, `steps.json` |
| Per-session tables | `AC5/<session>/summary.json`, `summary_table.md` (from `analyze_ac5.rb`) |
| Combined figures | `AC5/combined.json`, `AC5/combined_table.md` (from `combine_ac5.rb AC5 AC5/ac5-202612040148 AC5/ac5-202612040221`) |
| Droplet creation and destruction | `session/session.json` `timeline` (every `created droplet` line, with id, size and addresses), `destroyed_at`; `cleanup/doctl-after.txt` (the empty tag listing) |
| Reviews | vault `reports/amber-capacity-2026-12-03/AC5/reviews/` |
