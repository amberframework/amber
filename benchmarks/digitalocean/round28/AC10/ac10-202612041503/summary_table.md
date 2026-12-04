| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T1-Dnew-P0-C16-R1002-after | 9/9 | 26,396 | 15,359-45,423 | 0.445 | 3.472 | 26.4 |  |  | 1,571 | 229/182 | 714.2 | 548.0 | 17.1 (16.9-17.4) |
| T1-Dnew-P0-C16-R1002-before | 9/9 | 26,131 | 20,359-46,694 | 0.458 | 3.396 | 27.2 |  |  | 1,523 | 229/182 | 720.2 | 556.8 | 17.9 (17.3-18.6) |

| Idle cell | Level | Held (per pair) | On target | Process B/conn | Kernel TCP buffers B/conn | Kernel slab B/conn | Whole machine B/conn |
|---|---|---|---|---:|---:|---:|---:|
| T0-Dnew-idle-R1002-before | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T0-Dnew-idle-R1002-before | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 37,061 | 0 | 4,260 | 41,927 |
| T0-Dnew-idle-R1002-before | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-after | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-after | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 39,899 | 0 | 4,178 | 55,345 |
| T1-Dnew-idle-R1002-after | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-after-N5500-hold300s | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-after-N5500-hold300s | AT 5500 | 5500 / 5500 / 5500 | 5500 / 5500 / 5500 | 34,701 | 0 | 4,507 | 43,007 |
| T1-Dnew-idle-R1002-after-N5500-hold300s | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-after-N6000-hold300s | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-after-N6000-hold300s | AT 6000 | 6000 / 6000 / 6000 | 6000 / 6000 / 6000 | 34,113 | 0 | 4,501 | 42,212 |
| T1-Dnew-idle-R1002-after-N6000-hold300s | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-after-N6500-hold300s | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-after-N6500-hold300s | AT 6500 | 6500 / 6500 / 6500 | 6500 / 6500 / 6500 | 34,666 | 0 | 4,461 | 43,376 |
| T1-Dnew-idle-R1002-before | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-before | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 65,823 | 0 | 3,564 | 74,416 |
| T1-Dnew-idle-R1002-before | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-before-N3750-hold300s | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-before-N3750-hold300s | AT 3750 | 3750 / 3750 / 3750 | 3750 / 3750 / 3750 | 61,831 | 0 | 144 | 70,968 |
| T1-Dnew-idle-R1002-before-N3750-hold300s | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-before-N4000-hold300s | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-before-N4000-hold300s | AT 4000 | 4000 / 4000 | 4000 / 4000 | 61,192 | 0 | 4,435 | 70,035 |
| T1-Dnew-idle-R1002-before-N4250-hold300s | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-before-N4250-hold300s | AT 4250 | 4250 / 4250 | 4250 / 4250 | 62,465 | 0 | 4,313 | 50,022 |
