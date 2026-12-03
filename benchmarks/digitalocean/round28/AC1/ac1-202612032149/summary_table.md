| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T1-Dnew-P1-C256-R1002-dnew-soak1800s | 3/3 | 12,360 | 11,698-13,889 | 20.155 | 45.163 | 77.2 |  |  | 16,580 | 552/322 | n/a | n/a | 39.8 (38.9-54.7) |

| Idle cell | Level | Held (per pair) | On target | Process B/conn | Kernel TCP buffers B/conn | Kernel slab B/conn | Whole machine B/conn |
|---|---|---|---|---:|---:|---:|---:|
| T0-Dnew-idle-R1002-dnew | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T0-Dnew-idle-R1002-dnew | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 37,593 | 0 | 3,912 | 45,679 |
| T0-Dnew-idle-R1002-dnew | STOPPED 6250 | 6250 / 6250 / 6250 | 6250 / 6250 / 6250 | 38,017 | 0 | 4,528 | 46,704 |
| T0-Dnew-idle-R1002-dnew | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T0-Dold-idle-R1002-dold | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T0-Dold-idle-R1002-dold | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 40,346 | 0 | 4,559 | 48,755 |
| T0-Dold-idle-R1002-dold | STOPPED 5750 | 5750 / 5750 / 5750 | 5750 / 5750 / 5750 | 40,498 | 0 | 1,450 | 49,350 |
| T0-Dold-idle-R1002-dold | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-dnew | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-dnew | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 62,296 | 0 | 3,940 | 46,297 |
| T1-Dold-idle-R1002-dold | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dold-idle-R1002-dold | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 89,760 | 0 | 3,994 | 74,613 |
| T1-Dold-idle-R1002-dold | STOPPED 3000 | 3000 / 3000 / 3000 | 3000 / 3000 / 3000 | 88,154 | 0 | 3,939 | 90,860 |
| T1-Dold-idle-R1002-dold | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
