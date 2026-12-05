# AC11 relay allocation and collector settings, measured on the $4 droplet

Card AC11, piece 4b, run on DigitalOcean droplets (2026-12-04). The relay before the allocation work and after it, under AC5's load shape, and the collector settings the sample relay ships.

## Answer

- **The relay after kit#19 allocates 11 to 21 bytes per relayed message, down from 4,914 to 4,926.** At 600 players its collector ran once in 18 measured minutes (before: about 61 a minute).
- **The collector no longer sets the delivery tail.** At 600 players, p99 delivery fell from 29.0 ms to 4.3 ms on the same droplet (sweep), and the relay used 22% less CPU per relayed message (68 µs against 88 µs).
- **Chosen settings: `server.gc_max_heap_mib: 192`, every other `server.gc_*` setting at its default.** The ceiling is there for safety, about four times the 600-player peak heap (50 MiB). A free space divisor of 1, a 32 MiB starting heap and incremental mode were all measured; each cost memory or added pauses and bought nothing, because the after relay barely collects. Incremental stays opt-in.
- Committed to kit#19 (`sample_game/relay/config/environments/production.yml`, `b516017`), with the figures in amber#1521's configuration guide.

Formal comparison (2 pairs, 3 runs each, alternating): at 600 players p99 delivery 6.9 ms against 31.7 ms, 10.6 bytes per relayed message against 4,914, one collection in 18 measured minutes against 61 a minute, 21% less relay CPU per message, 0 lost.

## Method

Harness: amber repo `benchmarks/digitalocean/round28/harness/` on branch `bench/round28-ac11-game` (PR #1519): `ac11_game.rb session cells/AC11-gc-sweep.json` and `cells/AC11-gc-compare.json`, `remote/run_ac11_cells.rb` (collector sessions), `analyze_ac11_gc.rb`.

- **Machines:** target `s-1vcpu-512mb-10gb` ($4/month), load generator `s-8vcpu-16gb-intel`, nyc1, one private VPC per session, Ubuntu 24.04, libgc 8.2.6 (Ubuntu's `libgc1`, pinned with sha256).
- **Builds:** both relays built in the session from `git archive`: before = kit main `200f029` (Amber `c49aa65`), after = kit#19 (Amber#1521 `8dd2202`). Compiler crystal-alpha `1.22.3-incremental-8_2` (the harness's pinned D-new chain), `--release --mcpu=x86-64-v2 -Dwithout_mt`. Both relays are compiled through the kit's `tooling/relay_load/relay_with_collector_record.cr` (copied into the before tree, which predates it), which records `GC.stats`, `gc_no`, CPU ticks, RSS and the collector's stop-the-world events once a second. relay_load is built once from the after tree (its main file is the same at both commits). The before relay's sha256 was identical in all three sessions (`443cd5ba…0b52`); the after relay at f488f93 and at b516017 is the same binary (`9f4e5ce9…3dd5`).
- **Load:** AC5's shape: rooms of 4, `--form compact --p2p off` (every message relayed), positions 6/s per phone, host worlds 2.61/s with a 2,500-byte pad; 4 generator processes of 2 workers each; WebSockets over HTTP/1.1 + TLS 1.3 (ALPN http/1.1 checked every phase).
- **Phases:** a fresh relay per phase, fixed count (75 or 150 rooms = 300 or 600 players), 10 s settle, then 3 measured 60-s steps. `GC_PRINT_STATS=1` on every relay.
- **Figures (`analyze_ac11_gc.rb`):** over the measured window, matched to the collector record by `unix_ms`. Bytes per relayed message = change in `GC.stats.total_bytes` / relayed messages (the after build's and the before build's own collector record: both builds carry it). Collections per minute from `gc_no`. Pauses from `pre_stop_world` to `post_start_world`. Delivery p99 = the worst minute's p99, each minute the highest of the 4 processes' p99s (AC5's upper bound). CPU per relayed message from utime + stime ticks. Memory projection: MemAvailable at rest minus 1,000 × the measured machine KiB per player.

## Sweep (session ac11gc-202612042205, 1 pair, 1 phase per cell and count)

How each setting was confirmed to take effect:
- divisor 1: collections per minute fell (before: 53 to 15 at 300 players, 61 to 20 at 600) and the heap grew (27 to 49 MiB, 49 to 82 MiB);
- 32 MiB starting heap: the collector record's first sample shows a 32.0 MiB heap (4.9 MiB without it);
- incremental: only those relays print GC_PRINT_STATS "Marked from N dirty pages" lines (23 and 32 without a pause target, 35 and 54 with 5 ms), and they collect about once a minute where the default after relay does not;
- `gc_max_heap_mib` 256: the relay booted with it and behaved as without it. A ceiling far above the heap is never reached, so it cannot show in these figures.

Medians of one phase per cell and count; lost is lost + undelivered summed; projected MemAvailable at 1,000 players is noisy at 300 players (the MemAvailable drop divided by fewer players).

| cell | phases | players | bytes_per_message | collections_per_min | pause_p50_ms | pause_p99_ms | pause_max_ms | stopped_share_percent | delivery_p99_ms | messages_lost | rss_max_mib | heap_max_mib | cpu_us_per_message | projected_mem_available_mib_at_1000_players |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| after-default | 1 | 300 | 20.7 | 0.3 | 5.86 | 5.86 | 5.86 | 0.0 | 1.3 | 0 | 49.5 | 37.1 | 67.15 | 175.7 |
| after-divisor1 | 1 | 300 | 20.7 | 0.3 | 10.59 | 10.59 | 10.59 | 0.01 | 1.7 | 0 | 57.2 | 52.0 | 68.95 | 151.3 |
| after-divisor1-heap32mib | 1 | 300 | 20.7 | 0.0 |  |  |  | 0.0 | 1.7 | 0 | 60.0 | 48.1 | 69.45 | 139.2 |
| after-divisor1-heap32mib-max256mib | 1 | 300 | 20.6 | 0.0 |  |  |  | 0.0 | 1.5 | 0 | 59.7 | 48.1 | 69.81 | 141.1 |
| after-incremental | 1 | 300 | 20.7 | 1.3 | 9.08 | 12.63 | 12.63 | 0.02 | 1.6 | 0 | 47.4 | 28.7 | 67.94 | 183.8 |
| after-incremental-pause5ms | 1 | 300 | 20.7 | 0.7 | 7.01 | 9.18 | 9.18 | 0.02 | 1.5 | 0 | 47.5 | 28.7 | 69.56 | 182.3 |
| before-default | 1 | 300 | 4925.8 | 53.3 | 10.17 | 28.14 | 29.28 | 1.16 | 11.8 | 0 | 59.9 | 27.2 | 85.08 | 141.7 |
| before-divisor1 | 1 | 300 | 4925.3 | 14.9 | 10.68 | 24.6 | 24.6 | 0.29 | 2.1 | 0 | 83.6 | 49.3 | 85.48 | 58.7 |
| after-default | 1 | 600 | 10.6 | 0.0 |  |  |  | 0.0 | 4.3 | 0 | 83.1 | 49.8 | 68.21 | 178.5 |
| after-divisor1 | 1 | 600 | 10.6 | 0.0 |  |  |  | 0.0 | 4.4 | 0 | 96.7 | 68.2 | 67.34 | 154.1 |
| after-divisor1-heap32mib | 1 | 600 | 10.6 | 0.0 |  |  |  | 0.0 | 4.1 | 0 | 92.9 | 64.4 | 67.8 | 160.6 |
| after-divisor1-heap32mib-max256mib | 1 | 600 | 10.6 | 0.0 |  |  |  | 0.0 | 4.3 | 0 | 92.4 | 64.2 | 68.72 | 160.5 |
| after-incremental | 1 | 600 | 10.5 | 1.0 | 16.8 | 16.89 | 16.89 | 0.03 | 4.7 | 0 | 81.0 | 51.8 | 67.88 | 180.7 |
| after-incremental-pause5ms | 1 | 600 | 10.5 | 0.3 | 11.03 | 17.03 | 17.03 | 0.03 | 3.8 | 0 | 83.1 | 51.5 | 68.19 | 177.3 |
| before-default | 1 | 600 | 4914.1 | 61.3 | 19.63 | 45.07 | 45.5 | 2.38 | 29.0 | 0 | 105.9 | 48.8 | 87.67 | 136.5 |
| before-divisor1 | 1 | 600 | 4913.9 | 19.5 | 21.17 | 46.05 | 46.05 | 0.79 | 16.5 | 0 | 141.0 | 81.6 | 84.64 | 78.4 |


## The first sweep attempt (session ac11gc-202612042143, superseded)

At kit#19 `a358aa4` every after relay failed the harness's health check. Amber `8dd2202`'s `Amber::TLS::Backend.bind_listener` offers `h2` first in ALPN by default, and the kit's TLS listener is a plain `HTTP::Server`, which speaks HTTP/1.1 only: curl offered h2, got it, and read HTTP/1.1 bytes. Every browser offers h2 too, so the deployed relay would have broken its own page over the TLS listener. Fixed in kit#19 `f488f93` (the listener passes `Amber::TLS::LIST_OF_HTTP1_ALPN_PROTOCOLS`), with a spec that fails without it (`got "h2"`). That session's four before phases are kept; they agree with the sweep's within the host spread.

## Formal comparison (session ac11gccmp-202612042320, 2 pairs)

before-default (kit main 200f029, Amber c49aa65, collector defaults) against after-tuned (kit#19 b516017, Amber#1521 8dd2202, `server.gc_max_heap_mib: 192` from the kit's production.yml, the other `server.gc_*` settings at their defaults). 3 runs at each count on each pair, before and after alternating (pair 1 starts with before, pair 2 with after), every run a fresh relay with 3 measured minutes: 6 runs and 18 measured minutes per row. Each figure is the median of the 6 runs, except where marked.

Allocation per relayed message is the change in `GC.stats.total_bytes` over the window divided by the relayed messages, from each build's own collector record (the before build carries the same recorder, copied in; no estimate from GC_PRINT_STATS heap growth was needed).

| Players | Build | Bytes allocated per relayed message | Collections per minute | Pauses in 18 min | Pause p50 / p99 / max, ms | Delivery p99, ms (median run; worst minute) | Lost or undelivered | Relay RSS peak, MiB | Heap peak, MiB | Relay CPU per relayed message, µs |
|---:|---|---:|---:|---:|---|---|---:|---:|---:|---:|
| 300 | before | 4,925 | 53.5 | 972 | 10.6 / 24.3 / 26.5 (largest 32.0) | 8.7; 13.8 | 0 | 59.7 | 27.1 | 91.9 |
| 300 | after | 20.7 | 0.3 | 6 | 8.7 (largest 12.2) | 2.1; 3.4 | 0 | 50.5 | 37.5 | 72.1 |
| 600 | before | 4,914 | 61.2 | 1,115 | 20.1 / 52.2 / 59.4 (largest 65.6) | 31.7; 48.2 | 0 | 105.6 | 48.8 | 89.1 |
| 600 | after | 10.6 | 0.0 | 1 | 21.5 (the one pause) | 6.9; 14.8 | 0 | 83.8 | 50.3 | 70.0 |

Per pair (median of 3 runs) the hosts differed, as AC5 found: pair 2's relay spent about 18% more CPU per message than pair 1's in both builds.

| Players | Pair | before p99, ms | after p99, ms | before CPU µs/msg | after CPU µs/msg |
|---:|---:|---:|---:|---:|---:|
| 300 | 1 | 7.2 | 1.5 | 82.7 | 64.6 |
| 300 | 2 | 10.0 | 3.3 | 98.0 | 77.8 |
| 600 | 1 | 28.9 | 3.8 | 83.5 | 63.9 |
| 600 | 2 | 35.7 | 12.6 | 95.0 | 75.2 |

Against the selection rules:
- **Delivery p99 lowest, nothing lost:** after is lower at every count on every pair, 0 lost, 0 undelivered, 0 phones gone in all 24 runs.
- **GC pause p99 under 10 ms, or collections too rare to set a minute's p99:** at 600 players the after relay collected once in 18 measured minutes (21.5 ms). One minute holds about 360,000 deliveries at 600 players (about 6,000 a second), and a 21.5 ms pause delays about 130 of them, 0.04%, far under the 1% a p99 needs; at 300 players the 6 pauses (5 to 12 ms) are the relay's early heap growth, one per run. No minute's p99 can be set by a collection.
- **Memory:** the relay's machine memory per player was 121 to 139 KiB (before: 168 to 177), so 1,000 players would leave about 168 to 183 MiB of MemAvailable (floor 32 MiB). The heap peaked at 50.4 MiB at 600 players; the 192 MiB ceiling is about 3.8 times that.
- **Incremental:** in the sweep it added about one collection a minute with 9 to 17 ms pauses and no delivery gain; it stays opt-in.


## Cost and cleanup

| Session | What | Droplets | Droplet hours | Estimated cost |
|---|---|---|---:|---:|
| ac11gc-202612042143 | first sweep, superseded (after relays failed the ALPN health check) | 1 x s-1vcpu-512mb-10gb, 1 x s-8vcpu-16gb-intel | 0.50 + 0.50 | $0.09 |
| ac11gc-202612042205 | collector sweep | 1 x s-1vcpu-512mb-10gb, 1 x s-8vcpu-16gb-intel | 1.03 + 1.03 | $0.18 |
| ac11gccmp-202612042320 | formal comparison | 2 x s-1vcpu-512mb-10gb, 2 x s-8vcpu-16gb-intel | 2 x 0.81 + 2 x 0.82 | $0.28 |
| **Total** | | | 5.4 | **$0.55** |

Prices from DigitalOcean at session start: s-1vcpu-512mb-10gb $0.00595/h ($4/month), s-8vcpu-16gb-intel $0.16667/h ($112/month). The sessions ran alongside other AC11 and AC6 sessions under the same `amber-capacity` tag (`--alongside`), each with its own session tag and VPC; each destroyed only its own tag.


Each session ends with `doctl compute droplet list --tag-name amber-capacity-<session>` empty (`<session>/cleanup/doctl-after.txt`).

## Evidence

- Sessions: `<session>/` beside this file (session record, builds, every phase directory; `relay_journal.txt` is left out: it repeated every earlier phase's journal, and `relay_gc_journal.txt` holds each relay's own), also in the vault at `agent_resources/reports/amber-capacity-2026-12-03/AC11/relay-alloc/sessions/`.
- Tables: `<session>/gc_*.md` and `.json` (from `analyze_ac11_gc.rb`).
- In-process allocation ranking (piece 4a): vault `AC11/relay-alloc/in-process-profile/README.txt`.
