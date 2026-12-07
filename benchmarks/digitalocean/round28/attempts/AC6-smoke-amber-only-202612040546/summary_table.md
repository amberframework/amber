| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T1-amber-own-P0-C16-R1002 | 1/1 | 37,653 | 37,653-37,653 | 0.373 | 1.966 | 25.4 |  |  | 1,524 | 229/182 | 509.3 | 618.7 | 15.7 (15.7-15.7) |
| T1-amber-own-P0-C256-R1002 | 1/1 | 23,688 | 23,688-23,688 | 9.270 | 27.770 | 38.8 |  |  | 1,590 | 231/184 | 506.6 | 578.1 | 35.3 (35.3-35.3) |
| T1-amber-own-P1-C16-R1002 | 1/1 | 14,575 | 14,575-14,575 | 0.938 | 4.085 | 65.1 |  |  | 16,586 | 552/320 | 628.1 | n/a | 34.7 (34.7-34.7) |
| T1-amber-own-P1-C256-R1002 | 1/1 | 12,072 | 12,072-12,072 | 19.323 | 47.425 | 76.8 |  |  | 16,714 | 555/325 | 560.1 | n/a | 46.8 (46.8-46.8) |

| Idle cell | Level | Held (per pair) | On target | Process B/conn | Kernel TCP buffers B/conn | Kernel slab B/conn | Whole machine B/conn |
|---|---|---|---|---:|---:|---:|---:|
| T1-amber-own-idle-R1002 | level 0 | 0 | 0 | n/a | n/a | n/a | n/a |
| T1-amber-own-idle-R1002 | AT 1000 | 1000 | 1000 | 62,476 | 0 | 3,977 | 74,789 |
| T1-amber-own-idle-R1002 | after close | 0 | 0 | n/a | n/a | n/a | n/a |
