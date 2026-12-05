# AC11 final figures, session ac11-202612050815

## Players held for 10 minutes (p99 <= 50 ms, 0 lost)

| Cell | Lowest pair | Median | Best | generator_errors (all phases) |
|---|---:|---:|---:|---:|
| before | 500 | 600 | 600 | 0 |
| after-h1 | 600 | 900 | 900 | 0 |
| after-h2 | 0 | 0 | 600 | 0 |

## Per pair and cell (the held hold)

| Pair | Cell | Order | Held players | Holds | Worst minute p99 ms | Relay CPU µs per relayed message | per message handled | Relay CPU share | Relay RSS MiB | KiB per player (above rest) | KiB per player (gross RSS) | GC pause p99 ms | GC max ms | Collections per minute | Steal max | Loadgen busy max | generator_errors | Transport (h1/h2 sockets max) |
|---|---|---:|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | before | 1 | 500 | hold-1-150games failed, hold-2-125games held | 24.4 | 89.2 | 22.3 | 29.7% | 94.2 | 170.7 | 192.9 | 56.3 | 67.5 | 45.1 | 0.02% | 8.5% | 0 | h1 (176/0), verified |
| 1 | after-h1 | 2 | 900 | hold-1-250games failed, hold-2-225games held | 47.1 | 69.0 | 17.2 | 41.1% | 126.9 | 130.6 | 144.4 | 50.0 | 50.0 | 4.4 | 0.03% | 32.1% | 0 | h1 (272/0), verified |
| 1 | after-h2 | 3 | 0 |  | n/a | n/a | n/a | n/a% | n/a | n/a | n/a | n/a | n/a | n/a | n/a% | n/a% | 0 | h2 (0/152), NOT verified |
| 2 | before | 3 | 600 | hold-1-150games held | 29.8 | 88.6 | 22.1 | 35.3% | 118.1 | 183.3 | 201.6 | 57.8 | 61.3 | 33.4 | 0.02% | 9.9% | 0 | h1 (176/0), verified |
| 2 | after-h1 | 1 | 900 | hold-1-250games failed, hold-2-225games held | 42.9 | 73.3 | 18.3 | 43.8% | 126.4 | 130.1 | 143.8 | 51.8 | 51.8 | 4.0 | 0.02% | 13.5% | 0 | h1 (276/0), verified |
| 2 | after-h2 | 2 | 0 | hold-1-175games failed, hold-2-150games failed, hold-3-125games failed | n/a | n/a | n/a | n/a% | n/a | n/a | n/a | n/a | n/a | n/a | n/a% | n/a% | 0 | h2 (0/176), verified |
| 3 | before | 2 | 600 | hold-1-150games held | 33.7 | 90.6 | 22.6 | 36.1% | 118.1 | 183.2 | 201.6 | 59.2 | 68.6 | 33.3 | 0.03% | 17.2% | 0 | h1 (176/0), verified |
| 3 | after-h1 | 3 | 600 | hold-1-175games failed, hold-2-150games held | 13.1 | 72.2 | 18.0 | 28.8% | 94.6 | 140.9 | 161.4 | 35.1 | 35.1 | 2.7 | 0.03% | 14.6% | 0 | h1 (200/0), verified |
| 3 | after-h2 | 1 | 600 | hold-1-175games failed, hold-2-150games held | 25.9 | 87.4 | 21.8 | 34.8% | 216.8 | 349.4 | 370.1 | 75.5 | 75.5 | 4.6 | 0.03% | 14.1% | 0 | h2 (0/176), verified |

## Medians over pairs (held holds)

| Cell | Relay CPU µs per relayed message | per message handled | KiB per player (above rest) | KiB per player (gross) | GC pause p99 ms | Collections per minute | Worst minute p99 ms |
|---|---:|---:|---:|---:|---:|---:|---:|
| before | 89.2 | 22.3 | 183.2 | 201.6 | 57.8 | 33.4 | 29.8 |
| after-h1 | 72.2 | 18.0 | 130.6 | 144.4 | 50.0 | 4.0 | 42.9 |
| after-h2 | 87.4 | 21.8 | 349.4 | 370.1 | 75.5 | 4.6 | 25.9 |
