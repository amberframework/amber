# AC11 final figures, session ac11f4-202612060536

## Players held for 10 minutes (p99 <= 50 ms, 0 lost)

| Cell | Lowest pair | Median | Best | generator_errors (all phases) |
|---|---:|---:|---:|---:|
| before | 400 | 500 | 600 | 0 |
| after-h1 | 700 | 800 | 900 | 0 |
| after-h2 | 600 | 600 | 600 | 0 |

## Per pair and cell (the held hold)

| Pair | Cell | Order | Held players | Holds | Worst minute p99 ms | Relay CPU µs per relayed message | per message handled | Relay CPU share | Relay RSS MiB | KiB per player (above rest) | KiB per player (gross RSS) | GC pause p99 ms | GC max ms | Collections per minute | Steal max | Loadgen busy max | generator_errors | Transport (h1/h2 sockets max) |
|---|---|---:|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | before | 1 | 400 | hold-1-125games failed, hold-2-100games held | 22.4 | 108.4 | 27.1 | 28.8% | 74.2 | 162.8 | 189.9 | 42.4 | 55.1 | 55.3 | 0.03% | 7.3% | 0 | h1 (152/0), verified |
| 1 | after-h1 | 2 | 700 | hold-1-225games failed, hold-2-200games failed, hold-3-175games held | 33.8 | 86.0 | 21.5 | 40.0% | 127.5 | 169.2 | 186.5 | 62.0 | 62.0 | 1.6 | 0.03% | 10.0% | 0 | h1 (248/0), verified |
| 1 | after-h2 | 3 | 600 | hold-1-175games failed, hold-2-150games held | 45.7 | 110.0 | 27.5 | 43.9% | 159.6 | 251.9 | 272.4 | 82.4 | 82.4 | 6.9 | 0.03% | 10.4% | 0 | h2 (0/200), verified |
| 2 | before | 3 | 500 | hold-1-175games failed, hold-2-150games failed, hold-3-125games held | 32.5 | 100.2 | 25.0 | 33.3% | 94.3 | 171.4 | 193.1 | 54.0 | 68.9 | 45.4 | 0.05% | 8.4% | 0 | h1 (200/0), verified |
| 2 | after-h1 | 1 | 800 | hold-1-225games failed, hold-2-200games held | 38.0 | 81.7 | 20.4 | 43.5% | 131.7 | 153.4 | 168.6 | 67.1 | 67.1 | 3.2 | 0.03% | 26.2% | 0 | h1 (248/0), verified |
| 2 | after-h2 | 2 | 600 | hold-1-150games held | 33.2 | 105.1 | 26.2 | 41.9% | 160.3 | 253.1 | 273.6 | 74.8 | 74.8 | 7.1 | 0.05% | 10.5% | 0 | h2 (0/176), verified |
| 3 | before | 2 | 600 | hold-1-150games held | 31.9 | 86.8 | 21.7 | 34.6% | 117.8 | 183.0 | 201.1 | 57.7 | 79.7 | 32.9 | 0.03% | 20.3% | 0 | h1 (176/0), verified |
| 3 | after-h1 | 3 | 900 | hold-1-250games failed, hold-2-225games held | 36.9 | 72.9 | 18.2 | 43.6% | 160.2 | 168.6 | 182.3 | 77.7 | 77.7 | 1.7 | 0.03% | 11.5% | 0 | h1 (276/0), verified |
| 3 | after-h2 | 1 | 600 | hold-1-175games failed, hold-2-150games held | 28.4 | 93.7 | 23.4 | 37.4% | 160.5 | 253.1 | 273.9 | 87.7 | 87.7 | 7.3 | 0.02% | 9.6% | 0 | h2 (0/200), verified |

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
| before | 100.2 | 25.0 | 171.4 | 193.1 | 54.0 | 45.4 | 31.9 |
| after-h1 | 81.7 | 20.4 | 168.6 | 182.3 | 67.1 | 1.7 | 36.9 |
| after-h2 | 105.1 | 26.2 | 253.1 | 273.6 | 82.4 | 7.1 | 33.2 |

## Host class (CPU model and BogoMIPS of every droplet)

gate: BogoMIPS 5387 ± 1.0%, at most 6 droplets per target; 0 targets replaced, $0 for the replaced droplets

| Role | Attempt | Droplet id | CPU model | BogoMIPS | Verdict |
|---|---:|---:|---|---:|---|
| p1-loadgen | 1 | 626888360 | DO-Premium-Intel | 3990.62 | recorded (not gated) |
| p1-target | 1 | 626888361 | DO-Regular | 5387.34 | accepted |
| p2-loadgen | 1 | 626888358 | DO-Premium-Intel | 3990.62 | recorded (not gated) |
| p2-target | 1 | 626888362 | DO-Regular | 5387.34 | accepted |
| p3-loadgen | 1 | 626888359 | DO-Premium-Intel | 4200.0 | recorded (not gated) |
| p3-target | 1 | 626888357 | DO-Regular | 5387.32 | accepted |
