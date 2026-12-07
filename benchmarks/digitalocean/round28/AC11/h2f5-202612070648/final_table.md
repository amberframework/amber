# AC11 final figures, session h2f5-202612070648

## Players held for 10 minutes (p99 <= 50 ms, 0 lost)

| Cell | Lowest pair | Median | Best | generator_errors (all phases) |
|---|---:|---:|---:|---:|
| before | 700 | 800 | 800 | 0 |
| after-h1 | 700 | 800 | 800 | 0 |
| after-h2 | 600 | 700 | 700 | 0 |

## Per pair and cell (the held hold)

| Pair | Cell | Order | Held players | Holds | Worst minute p99 ms | Relay CPU µs per relayed message | per message handled | Relay CPU share | Relay RSS MiB | KiB per player (above rest) | KiB per player (gross RSS) | GC pause p99 ms | GC max ms | Collections per minute | Steal max | Loadgen busy max | generator_errors | Transport (h1/h2 sockets max) |
|---|---|---:|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | before | 1 | 800 | hold-1-200games held | 33.1 | 84.8 | 21.2 | 45.1% | 131.0 | 153.0 | 167.7 | 68.4 | 68.4 | 3.1 | 0.05% | 11.6% | 0 | h1 (228/0), verified |
| 1 | after-h1 | 2 | 800 | hold-1-200games held | 37.2 | 84.8 | 21.2 | 45.1% | 134.3 | 156.4 | 171.9 | 84.0 | 84.0 | 3.0 | 0.07% | 11.2% | 0 | h1 (228/0), verified |
| 1 | after-h2 | 3 | 700 | hold-1-200games failed, hold-2-175games held | 41.0 | 92.0 | 23.0 | 42.8% | 147.2 | 197.8 | 215.4 | 75.3 | 75.3 | 1.9 | 0.08% | 12.9% | 0 | h2 (0/228), NOT verified |
| 2 | before | 3 | 700 | hold-1-200games failed, hold-2-175games held | 28.0 | 79.3 | 19.8 | 36.9% | 127.1 | 168.3 | 185.9 | 62.3 | 62.3 | 1.7 | 0.03% | 10.2% | 0 | h1 (228/0), verified |
| 2 | after-h1 | 1 | 700 | hold-1-200games failed, hold-2-175games held | 30.8 | 79.8 | 19.9 | 37.1% | 127.9 | 169.6 | 187.0 | 62.9 | 62.9 | 1.8 | 0.03% | 10.4% | 0 | h1 (228/0), verified |
| 2 | after-h2 | 2 | 600 | hold-1-175games failed, hold-2-150games held | 28.4 | 86.7 | 21.7 | 34.6% | 119.5 | 183.4 | 203.9 | 79.1 | 79.1 | 2.6 | 0.03% | 10.6% | 0 | h2 (0/200), verified |
| 3 | before | 2 | 800 | hold-1-225games failed, hold-2-200games held | 35.7 | 73.8 | 18.4 | 39.2% | 133.2 | 155.0 | 170.4 | 72.2 | 72.2 | 3.3 | 0.03% | 11.7% | 0 | h1 (252/0), verified |
| 3 | after-h1 | 3 | 800 | hold-1-225games failed, hold-2-200games held | 45.9 | 74.1 | 18.5 | 39.4% | 152.0 | 179.4 | 194.5 | 76.2 | 76.2 | 1.4 | 0.02% | 12.0% | 0 | h1 (252/0), verified |
| 3 | after-h2 | 1 | 700 | hold-1-200games failed, hold-2-175games held | 37.9 | 81.7 | 20.4 | 38.0% | 133.0 | 177.3 | 194.6 | 67.0 | 67.0 | 3.9 | 0.02% | 12.2% | 0 | h2 (0/228), verified |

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
| before | 79.3 | 19.8 | 155.0 | 170.4 | 68.4 | 3.1 | 33.1 |
| after-h1 | 79.8 | 19.9 | 169.6 | 187.0 | 76.2 | 1.8 | 37.2 |
| after-h2 | 86.7 | 21.7 | 183.4 | 203.9 | 75.3 | 2.6 | 37.9 |

## Host class (CPU model and BogoMIPS of every droplet)

gate: BogoMIPS 5387 ± 1.0%, at most 6 droplets per target; 6 targets replaced, $0.001 for the replaced droplets

| Role | Attempt | Droplet id | CPU model | BogoMIPS | Verdict |
|---|---:|---:|---|---:|---|
| p1-loadgen | 1 | 627174514 | DO-Premium-Intel | 4200.0 | recorded (not gated) |
| p1-target | 1 | 627174515 | DO-Regular | 5387.34 | accepted |
| p2-loadgen | 1 | 627174513 | DO-Premium-Intel | 4200.0 | recorded (not gated) |
| p2-target | 1 | 627174520 | DO-Regular | 4988.27 | rejected |
| p2-target | 2 | 627175058 | DO-Regular | 4988.34 | rejected |
| p2-target | 3 | 627175658 | DO-Regular | 4988.26 | rejected |
| p2-target | 4 | 627176131 | DO-Regular | 4988.28 | rejected |
| p2-target | 5 | 627176528 | DO-Regular | 4589.21 | rejected |
| p2-target | 6 | 627177132 | DO-Regular | 5387.33 | accepted |
| p3-loadgen | 1 | 627174519 | DO-Premium-Intel | 3990.62 | recorded (not gated) |
| p3-target | 1 | 627174518 | DO-Regular | 4988.28 | rejected |
| p3-target | 2 | 627175056 | DO-Regular | 5387.33 | accepted |
