# AC11 final figures, session ac11f2-202612051936

## Players held for 10 minutes (p99 <= 50 ms, 0 lost)

| Cell | Lowest pair | Median | Best | generator_errors (all phases) |
|---|---:|---:|---:|---:|
| before | 0 | 600 | 600 | 0 |
| after-h1 | 700 | 900 | 900 | 0 |
| after-h2 | 600 | 600 | 600 | 0 |

## Per pair and cell (the held hold)

| Pair | Cell | Order | Held players | Holds | Worst minute p99 ms | Relay CPU µs per relayed message | per message handled | Relay CPU share | Relay RSS MiB | KiB per player (above rest) | KiB per player (gross RSS) | GC pause p99 ms | GC max ms | Collections per minute | Steal max | Loadgen busy max | generator_errors | Transport (h1/h2 sockets max) |
|---|---|---:|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | before | 1 | 600 | hold-1-175games failed, hold-2-150games held | 39.7 | 95.6 | 23.9 | 38.1% | 117.5 | 182.5 | 200.6 | 65.8 | 70.5 | 33.3 | 0.03% | 17.7% | 0 | h1 (200/0), verified |
| 1 | after-h1 | 2 | 700 | hold-1-225games failed, hold-2-200games failed, hold-3-175games held | 20.0 | 75.4 | 18.8 | 35.1% | 142.9 | 191.5 | 209.1 | 62.8 | 62.8 | 1.3 | 0.02% | 22.8% | 0 | h1 (252/0), verified |
| 1 | after-h2 | 3 | 600 | hold-1-200games failed, hold-2-175games failed, hold-3-150games held | 31.9 | 99.2 | 24.8 | 39.5% | 160.2 | 252.6 | 273.4 | 71.8 | 71.8 | 7.1 | 0.03% | 17.6% | 0 | h2 (0/228), verified |
| 2 | before | 3 | 600 | hold-1-175games failed, hold-2-150games held | 35.2 | 82.3 | 20.5 | 32.8% | 118.0 | 183.3 | 201.4 | 53.1 | 70.8 | 32.9 | 0.02% | 16.7% | 0 | h1 (200/0), verified |
| 2 | after-h1 | 1 | 900 | hold-1-250games failed, hold-2-225games held | 38.7 | 69.1 | 17.3 | 41.2% | 170.6 | 180.5 | 194.1 | 69.9 | 69.9 | 1.9 | 0.02% | 26.6% | 0 | h1 (272/0), verified |
| 2 | after-h2 | 2 | 600 | hold-1-175games failed, hold-2-150games held | 28.1 | 88.4 | 22.1 | 35.2% | 159.7 | 252.1 | 272.6 | 69.0 | 69.0 | 7.9 | 0.02% | 18.0% | 0 | h2 (0/200), verified |
| 3 | before | 2 | 0 | hold-1-175games failed, hold-2-150games failed, hold-3-125games failed | n/a | n/a | n/a | n/a% | n/a | n/a | n/a | n/a | n/a | n/a | n/a% | n/a% | 0 | h1 (200/0), NOT verified |
| 3 | after-h1 | 3 | 900 | hold-1-225games held | 47.2 | 79.2 | 19.8 | 47.3% | 169.4 | 179.2 | 192.7 | 76.1 | 76.1 | 1.8 | 0.03% | 22.7% | 0 | h1 (252/0), verified |
| 3 | after-h2 | 1 | 600 | hold-1-175games failed, hold-2-150games held | 44.3 | 102.2 | 25.5 | 40.6% | 159.9 | 252.5 | 272.9 | 76.5 | 76.5 | 7.3 | 0.05% | 28.3% | 0 | h2 (0/200), verified |

## Memory stops per pair and cell (heap ceiling abort, kernel OOM kill and MemAvailable floor, each apart)

| Pair | Cell | Phases stopped by memory |
|---|---|---|
| 1 | before | none |
| 1 | after-h1 | hold-2-200games: oom_kill |
| 1 | after-h2 | none |
| 2 | before | none |
| 2 | after-h1 | hold-1-250games: oom_kill |
| 2 | after-h2 | none |
| 3 | before | hold-3-125games: memory_floor |
| 3 | after-h1 | none |
| 3 | after-h2 | none |

## Medians over pairs (held holds)

| Cell | Relay CPU µs per relayed message | per message handled | KiB per player (above rest) | KiB per player (gross) | GC pause p99 ms | Collections per minute | Worst minute p99 ms |
|---|---:|---:|---:|---:|---:|---:|---:|
| before | 88.9 | 22.2 | 182.9 | 201.0 | 59.5 | 33.1 | 37.5 |
| after-h1 | 75.4 | 18.8 | 180.5 | 194.1 | 69.9 | 1.8 | 38.7 |
| after-h2 | 99.2 | 24.8 | 252.5 | 272.9 | 71.8 | 7.3 | 31.9 |
