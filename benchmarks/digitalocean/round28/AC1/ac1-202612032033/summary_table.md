| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T1-Dnew-P0-C256-R1002-dnew | 15/15 | 30,905 | 24,869-33,683 | 7.651 | 17.335 | 30.5 |  |  | 1,534 | 229/182 | 481.1 | n/a | 43.9 (38.1-48.0) |
| T1-Dnew-P0-C256-R1002D1000-dnew | 14/15 | 30,503 | 23,534-33,461 | 7.709 | 17.501 | 30.3 |  |  | 1,534 | 229/182 | 467.7 | n/a | 44.6 (42.5-48.3) |
| T1-Dnew-P0-C256-R10k-dnew | 15/15 | 29,276 | 24,137-33,455 | 7.758 | 22.650 | 31.3 |  |  | 1,535 | 229/182 | 506.6 | n/a | 71.9 (67.6-76.1) |
| T1-Dnew-P1-C256-R1002-dnew | 14/15 | 13,366 | 11,254-15,154 | 17.450 | 43.157 | 71.0 |  |  | 16,609 | 553/322 | 562.0 | n/a | 52.8 (40.0-64.3) |
| T1-Dnew-P1-C256-R1002D1000-dnew | 15/15 | 13,335 | 10,730-14,791 | 17.082 | 43.117 | 71.0 |  |  | 16,609 | 553/322 | 552.6 | n/a | 59.2 (47.3-67.4) |
| T1-Dnew-P1-C256-R10k-dnew | 15/15 | 11,704 | 9,951-13,401 | 17.013 | 60.485 | 80.6 |  |  | 16,614 | 553/323 | 592.5 | n/a | 79.7 (77.2-86.4) |

| Idle cell | Level | Held (per pair) | On target | Process B/conn | Kernel TCP buffers B/conn | Kernel slab B/conn | Whole machine B/conn |
|---|---|---|---|---:|---:|---:|---:|
| T0-Dold-idle-R1002-dold | level 0 | 0 | 0 | n/a | n/a | n/a | n/a |
| T0-Dold-idle-R1002-dold | AT 1000 | 1000 | 1000 | 40,108 | 0 | 4,051 | 24,588 |
| T0-Dold-idle-R1002-dold | STOPPED 5587 | 5587 | 5587 | 40,390 | 0 | 3,342 | 44,945 |
| T0-Dold-idle-R1002-dold | after close | 0 | 0 | n/a | n/a | n/a | n/a |
