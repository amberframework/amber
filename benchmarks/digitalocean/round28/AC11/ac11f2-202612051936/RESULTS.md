# AC11 final comparison 2: co-op players per $4 droplet, before against after (HTTP/1.1 and HTTP/2) on amber_game_kit#23

Card AC11 of the Amber capacity program. Session `ac11f2-202612051936`, 2026-12-05, 19:36 to 21:07 UTC. Three droplet pairs ran all three cells on every pair. The method is the last session's (`../final/RESULTS.md`), with the changes listed in `PLAN.md` in this folder.

## Answer

Players held for 10 measured minutes in a row. Every minute needed p99 delivery ≤ 50 ms, 0 lost, 0 undelivered, 0 phones gone, and MemAvailable ≥ 32 MiB.

| Cell | Lowest pair | Median | Best | generator_errors | Last session (lowest / median / best) |
|---|---:|---:|---:|---:|---|
| **before** (AC5's relay, HTTP/1.1) | 0 * | 600 | 600 | 0 | 500 / 600 / 600 |
| **after-h1** (kit#23, HTTP/1.1, as shipped) | 700 * | **900** | 900 | 0 | 600 / 900 / 900 |
| **after-h2** (kit#23, `AMBER_SERVER_HTTP2_ENABLED=true`) | **600** | **600** | 600 | 0 | 0 / 0 / 600 |

\* A host event lowered these pairs' scores; the relay did not cause it (see "Host memory events").
- Pair 3's before cell held 600 in a 10-minute hold elsewhere in the cell's range on pairs 1 and 2. On pair 3 its 500-player hold failed in minute 7 on the memory floor, while the relay sat at 96 MiB.
- Pair 1's after-h1 800-player hold was OOM-killed in minute 4 by the same kind of event.

Findings:
- **after-h1 keeps its lead: 900 at the median against before's 600.** It also uses about 15% less relay CPU per message handled (18.8 against 22.2 µs). It runs about 1.8 full collections a minute against before's 33.
- **after-h2 went from memory-bound to delivery-bound.**
  - Each pair held 600 (last session: 0, 0, 600).
  - Memory per player fell from 349 to 252 KiB above the relay at rest (#1534/#1535/#1537).
  - No after-h2 phase hit the memory floor, the heap ceiling or the OOM killer. Every after-h2 ramp stopped on p99, at 800 to 900 players.
  - HTTP/2 still trails HTTP/1.1. It holds 600 against 900, costs 24.8 against 18.8 µs per message handled, and uses 252 against 180 KiB per player.
- **after-h1 now uses more memory per player than last session's after build.** It measured 180.5 against 130.6 KiB above rest, about 190 against 144 KiB gross at the held count. It also collects less often (1.8 against 4.0 a minute).
  - The relay's resident memory reached 180 to 199 MiB at 900 to 1,000 players. That is just under `gc_max_heap_mib 192`, although resident memory is not the same as the collector's heap.
  - No phase recorded a heap-ceiling abort. Still, on a $4 droplet the shipped ceiling is close to after-h1's working set at 1,000 players.
- **The extended ramp to 1,500 players was never reached.** The highest step any ramp passed was 1,000 (after-h1, pair 2).

## Cells

| Cell | Relay | Amber | Compiler | Transport | Binary sha256 |
|---|---|---|---|---|---|
| before | amber_game_kit 6062d7f (AC5's) | c49aa654 | D-new (1.22.3-incremental-8_2) | h1 | `game_relay_before` 85a049af…9a66, identical to the last session's |
| after-h1 | amber_game_kit 0ba7d72 (#23 merge on main) | v2-dev 52cd265c, Mica 0.7.0, Beryl 0.2.8 | D-new-9 (1.22.3-incremental-9) | h1 | `game_relay_after` d489ae6b…d5f9e |
| after-h2 | the same binary, `AMBER_SERVER_HTTP2_ENABLED=true` | the same | the same | h2 (RFC 8441), `--phones-per-connection 1` | the same |

`relay_load` (d2fa0055…f1af) was built from kit 0ba7d72 and drove every cell.

Relay settings:
- Each cell used the kit's production.yml at its own commit, with AC5's caps lifted and the whole `tls_listener` block lifted (`max_open_connections` 1,000,000).
- For the after builds, `server.max_connections` was raised from 2,000 to 100,000. Production's connection limit stays on the code path but never binds.
- Every other server key was as shipped: keep-alive 905 s, under-pressure 5 s, head 10 s, body 30 s, write 30 s, `gc_max_heap_mib` 192, http2 off.
- Each target's written YAML is in `session/relay-production-p<k>-target-<build>.yml`.
- The after build adds Amber's connection reaper and a write deadline that the last session's after build lacked (kit#23 review, item 6). CPU per message handled for after-h1 was 18.8 µs against 18.0 last session, within pair-to-pair spread.

Transport proof:
- Every after-h2 phase verified h2 (ALPN and every generator process), and every h1 phase verified h1, with one exception: pair 3's before hold 1 at 700. That hold failed on p99 during warmup, before two generator processes wrote their transport line.

## Per pair (the hold that passed)

| Pair | Cell | Order | Held | Holds | Worst minute p99 ms | Relay CPU µs per relayed message | per message handled | Relay CPU | Relay RSS MiB | KiB per player (above rest) | KiB per player (gross) | GC pause p99 ms | Full collections per minute | Steal max | Load gen busy max |
|---|---|---:|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | before | 1 | 600 | 700 failed, 600 held | 39.7 | 95.6 | 23.9 | 38.1% | 117.5 | 182.5 | 200.6 | 65.8 | 33.3 | 0.03% | 17.7% |
| 1 | after-h1 | 2 | 700 | 900 failed (p99), 800 OOM-killed (host), 700 held | 20.0 | 75.4 | 18.8 | 35.1% | 142.9 | 191.5 | 209.1 | 62.8 | 1.3 | 0.02% | 22.8% |
| 1 | after-h2 | 3 | 600 | 800, 700 failed (p99), 600 held | 31.9 | 99.2 | 24.8 | 39.5% | 160.2 | 252.6 | 273.4 | 71.8 | 7.1 | 0.03% | 17.6% |
| 2 | before | 3 | 600 | 700 failed, 600 held | 35.2 | 82.3 | 20.5 | 32.8% | 118.0 | 183.3 | 201.4 | 53.1 | 32.9 | 0.02% | 16.7% |
| 2 | after-h1 | 1 | 900 | 1,000 OOM-killed (host), 900 held | 38.7 | 69.1 | 17.3 | 41.2% | 170.6 | 180.5 | 194.1 | 69.9 | 1.9 | 0.02% | 26.6% |
| 2 | after-h2 | 2 | 600 | 700 failed (p99, minute 8), 600 held | 28.1 | 88.4 | 22.1 | 35.2% | 159.7 | 252.1 | 272.6 | 69.0 | 7.9 | 0.02% | 18.0% |
| 3 | before | 2 | 0 | 700, 600 failed (p99), 500 failed (memory floor, host) | n/a | n/a | n/a | n/a | n/a | n/a | n/a | n/a | n/a | n/a | n/a |
| 3 | after-h1 | 3 | 900 | 900 held | 47.2 | 79.2 | 19.8 | 47.3% | 169.4 | 179.2 | 192.7 | 76.1 | 1.8 | 0.03% | 22.7% |
| 3 | after-h2 | 1 | 600 | 700 failed (p99), 600 held | 44.3 | 102.2 | 25.5 | 40.6% | 159.9 | 252.5 | 272.9 | 76.5 | 7.3 | 0.05% | 28.3% |

The after cells have only 13 to 79 collections in a held 10 minutes, so their "p99" pause is close to the largest pause. generator_errors was 0 in every phase of every cell. No minute was excluded for load-generator CPU (busy ≤ 28.3%).

### Medians over the pairs (held holds)

| Cell | Relay CPU µs per relayed message | per message handled | KiB per player (above rest) | KiB per player (gross) | GC pause p99 ms | Full collections per minute | Worst minute p99 ms |
|---|---:|---:|---:|---:|---:|---:|---:|
| before | 88.9 | 22.2 | 182.9 | 201.0 | 59.5 | 33.1 | 37.5 |
| after-h1 | 75.4 | 18.8 | 180.5 | 194.1 | 69.9 | 1.8 | 38.7 |
| after-h2 | 99.2 | 24.8 | 252.5 | 272.9 | 71.8 | 7.3 | 31.9 |

The before medians come from pairs 1 and 2 only, because pair 3 held nothing.

## Ramp curves, after cells (players: p99 ms / MemAvailable MiB / relay RSS MiB)

| Cell, pair | 500 | 600 | 700 | 800 | 900 | 1,000 | Stopped at |
|---|---|---|---|---|---|---|---|
| after-h1 p1 | 12.7 / 205 / 105 | 13.8 / 179 / 129 | 23.7 / 168 / 138 | 26.8 / 142 / 163 | 38.7 / 117 / 187 | | 1,000 (p99) |
| after-h1 p2 | 7.8 / 190 / 105 | 9.4 / 179 / 130 | 17.0 / 155 / 138 | 17.5 / 144 / 163 | 21.7 / 117 / 180 | 36.2 / 108 / 196 | 1,100 (p99) |
| after-h1 p3 | 10.5 / 191 / 106 | 14.7 / 183 / 116 | 24.4 / 156 / 141 | 23.2 / 130 / 166 | 37.8 / 119 / 174 | 62.9 / 94 / 199 X | 1,000 (p99) |
| after-h2 p1 | 18.1 / 157 / 144 | 19.8 / 130 / 170 | 34.0 / 103 / 195 | 49.4 / 76 / 216 | | | 900 (p99) |
| after-h2 p2 | 15.7 / 158 / 143 | 36.1 / 131 / 168 | 31.0 / 103 / 195 | 60.9 / 93 / 203 X | | | 800 (p99) |
| after-h2 p3 | 16.1 / 166 / 144 | 37.3 / 155 / 153 | 48.8 / 132 / 175 | 90.3 / 105 / 196 X | | | 800 (p99) |

The before ramps stopped at 800 on p99 on every pair (700 passed), as in the last session.

## Memory stops (heap ceiling, kernel OOM kill and MemAvailable floor, recorded apart)

| Pair | Cell | Phase | Cause recorded | Relay at the time |
|---|---|---|---|---|
| 1 | after-h1 | hold 2 (800) | `oom_kill`: unit Result oom-kill; kernel "Killed process 7352 (game_relay_afte) … anon-rss:141920kB", 20:26:21 | RSS flat at 150 MiB while MemAvailable fell from 165 to 81 MiB in 6 s |
| 2 | after-h1 | hold 1 (1,000) | `oom_kill`: kernel "Killed process 5200 … anon-rss:182388kB", 20:02:01 | RSS flat at 190 MiB while MemAvailable fell from 122 to 81 MiB in 6 s |
| 3 | before | hold 3 (500) | `memory_floor`: 21,856 KiB at 20:29:27 | RSS flat at 96 MiB while MemAvailable fell from 221 to 25 MiB in 6 s |

There were no heap-ceiling aborts (`gc_max_heap_mib 192`) in any phase, and no after-h2 memory stop.

### Host memory events

All three memory stops share one signature: the relay's resident memory stays flat, while MemAvailable on the target falls by 100 to 200 MiB in about 6 seconds.
- **Pair 3 cause, proven:** its target was still running, and its journal shows `fwupd-refresh.service` starting `fwupd` at 20:29:20. fwupd was "ready for requests" at 20:29:24, and the floor tripped at 20:29:27. This is Ubuntu 24.04's stock `fwupd-refresh.timer`, which fires once at a random time after boot.
- **Pairs 1 and 2, inferred:** their targets were destroyed before I could read their journals. The kernel then killed the largest process, the relay.
- **The last session too:** its pair 3 after-h1 700-player hold failed on the floor at 09:20:13 with the same signature (relay at 104 MiB while MemAvailable fell from 198 to 17 MiB in 3 s). That published "700 failed (memory floor)" was likely host-caused as well.
- **Effect on the scores:**
  - Pair 3's before score is 0 instead of probably 500.
  - after-h1's lowest pair is 700 instead of probably 800.
  - after-h1 on pair 2 might have held 1,000 instead of 900.
- **Harness gap (reported, not changed):** `remote/setup_target.sh` leaves Ubuntu's background timers running (fwupd-refresh, apt-daily, apt-daily-upgrade, motd-news, man-db, unattended-upgrades).

## Cost and cleanup

| Item | Value |
|---|---|
| Droplets | 3 × `s-1vcpu-512mb-10gb` ($0.00595/h), 3 × `s-8vcpu-16gb-intel` ($0.16667/h), nyc1, one VPC |
| Droplet hours | 1.499 to 1.502 each, 9.0 in all (created 19:36, destroyed 21:06:46 UTC) |
| Estimated cost | **$0.78** (`session/session.json` `estimated_cost_usd` 0.7778) |
| First attempt | `ac11f2-202612051930` stopped at 19:35:20, after setup and before the build, on the minecart pin (below). The same ensure step destroyed its droplets, for $0.04 (0.0438). |
| Total | **$0.82** |
| Cleanup proof | `cleanup/doctl-after.txt` is the session's own check at 21:06:46 (no droplet tagged with the session, no VPC). `cleanup/doctl-account-before.txt` and `cleanup/doctl-account-after.txt` list the account at 19:29 and 21:06:51: no droplet tagged `amber-capacity` before or after, no `amber-capacity` VPC after, and only AgentC's three standing droplets left. |

## Paper trail

| Item | Where |
|---|---|
| Raw session | vault `agent_resources/benchmarks/digitalocean/round28/AC11/ac11f2-202612051936/`, and amber `bench/round28-ac11-game` `benchmarks/digitalocean/round28/AC11/ac11f2-202612051936/` |
| Aborted first attempt | the same folders, `ac11f2-202612051930/` |
| Harness | amber `bench/round28-ac11-game`; session run at 3c8777eb9902543284e287295027165b3ccf9a22 |
| Tables | `final_table.md` and `final_figures.json` in the session folder (`analyze_ac11_final.rb`) |
| Plan and dry-runs | `PLAN.md`, `dry-run.txt` (PR head stand-in), `dry-run-final.txt` (merge commit, pinned minecart) |
| Reproduce | `PATH=<minecart 2025.11.25.10_5 bin>:$PATH /usr/bin/ruby ac11_game.rb session cells/AC11-final2.json <kit clone>`, then `/usr/bin/ruby analyze_ac11_final.rb ../AC11/<session>` |
