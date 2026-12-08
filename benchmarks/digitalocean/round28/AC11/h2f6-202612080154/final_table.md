# AC11 final figures, session h2f6-202612080154

## Players held for 10 minutes (p99 <= 50 ms, 0 lost)

| Cell | Lowest pair | Median | Best | generator_errors (all phases) |
|---|---:|---:|---:|---:|
| before | 800 | 800 | 800 | 0 |
| after-h1 | 800 | 800 | 900 | 0 |
| after-h2 | 600 | 800 | 800 | 0 |

## Per pair and cell (the held hold)

| Pair | Cell | Order | Held players | Holds | Worst minute p99 ms | Relay CPU µs per relayed message | per message handled | Relay CPU share | Relay RSS MiB | KiB per player (above rest) | KiB per player (gross RSS) | GC pause p99 ms | GC max ms | Collections per minute | Steal max | Loadgen busy max | generator_errors | Transport (h1/h2 sockets max) |
|---|---|---:|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | before | 1 | 800 | hold-1-225games failed, hold-2-200games held | 39.1 | 81.6 | 20.4 | 43.4% | 133.6 | 155.3 | 171.0 | 73.9 | 73.9 | 3.5 | 0.03% | 11.0% | 0 | h1 (252/0), verified |
| 1 | after-h1 | 2 | 800 | hold-1-250games failed, hold-2-225games failed, hold-3-200games held | 41.0 | 80.0 | 20.0 | 42.5% | 134.6 | 156.5 | 172.3 | 85.0 | 85.0 | 2.9 | 0.03% | 11.5% | 0 | h1 (276/0), verified |
| 1 | after-h2 | 3 | 600 | hold-1-200games failed, hold-2-175games failed, hold-3-150games held | 44.7 | 81.5 | 20.3 | 32.3% | 121.7 | 186.5 | 207.7 | 72.3 | 72.3 | 2.6 | 0.03% | 28.6% | 0 | h2 (0/228), verified |
| 2 | before | 3 | 800 | hold-1-225games failed, hold-2-200games held | 39.5 | 83.8 | 20.9 | 44.5% | 133.4 | 155.3 | 170.8 | 70.0 | 70.0 | 2.9 | 0.05% | 11.2% | 0 | h1 (252/0), verified |
| 2 | after-h1 | 1 | 800 | hold-1-225games failed, hold-2-200games held | 43.7 | 82.1 | 20.5 | 43.7% | 141.2 | 165.5 | 180.8 | 74.7 | 74.7 | 1.7 | 0.05% | 12.0% | 0 | h1 (252/0), verified |
| 2 | after-h2 | 2 | 800 | hold-1-200games held | 42.5 | 89.3 | 22.3 | 47.5% | 153.4 | 180.7 | 196.4 | 77.0 | 77.0 | 2.2 | 0.05% | 11.3% | 0 | h2 (0/228), verified |
| 3 | before | 2 | 800 | hold-1-225games failed, hold-2-200games held | 33.4 | 77.7 | 19.4 | 41.3% | 132.5 | 154.1 | 169.6 | 74.1 | 74.1 | 3.6 | 0.03% | 10.9% | 0 | h1 (252/0), verified |
| 3 | after-h1 | 3 | 900 | hold-1-225games held | 49.7 | 76.2 | 19.0 | 45.6% | 159.0 | 167.2 | 180.9 | 75.7 | 75.7 | 1.7 | 0.03% | 23.6% | 0 | h1 (252/0), verified |
| 3 | after-h2 | 1 | 800 | hold-1-225games failed, hold-2-200games held | 37.9 | 83.3 | 20.8 | 44.3% | 152.7 | 179.9 | 195.5 | 77.4 | 77.4 | 2.5 | 0.03% | 12.5% | 0 | h2 (0/252), verified |

## Memory stops per pair and cell (heap ceiling abort, kernel OOM kill and MemAvailable floor, each apart)

| Pair | Cell | Phases stopped by memory |
|---|---|---|
| 1 | before | none |
| 1 | after-h1 | none |
| 1 | after-h2 | none |
| 2 | before | none |
| 2 | after-h1 | none |
| 2 | after-h2 | none |
| 3 | before | none |
| 3 | after-h1 | none |
| 3 | after-h2 | none |

## Medians over pairs (held holds)

| Cell | Relay CPU µs per relayed message | per message handled | KiB per player (above rest) | KiB per player (gross) | GC pause p99 ms | Collections per minute | Worst minute p99 ms |
|---|---:|---:|---:|---:|---:|---:|---:|
| before | 81.6 | 20.4 | 155.3 | 170.8 | 73.9 | 3.5 | 39.1 |
| after-h1 | 80.0 | 20.0 | 165.5 | 180.8 | 75.7 | 1.7 | 43.7 |
| after-h2 | 83.3 | 20.8 | 180.7 | 196.4 | 77.0 | 2.5 | 42.5 |

## Host class (CPU model and BogoMIPS of every droplet)

gate: BogoMIPS 5387 ± 1.0%, at most 6 droplets per target; 1 target replaced, $0.0001 for the replaced droplets

| Role | Attempt | Droplet id | CPU model | BogoMIPS | Verdict |
|---|---:|---:|---|---:|---|
| p1-loadgen | 1 | 627492812 | DO-Premium-Intel | 4200.0 | recorded (not gated) |
| p1-target | 1 | 627492810 | DO-Regular | 5387.34 | accepted |
| p2-loadgen | 1 | 627492818 | DO-Premium-Intel | 3990.62 | recorded (not gated) |
| p2-target | 1 | 627492809 | DO-Regular | 4988.28 | rejected |
| p2-target | 2 | 627493339 | DO-Regular | 5387.34 | accepted |
| p3-loadgen | 1 | 627492813 | DO-Premium-Intel | 3990.62 | recorded (not gated) |
| p3-target | 1 | 627492819 | DO-Regular | 5387.34 | accepted |
