| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T1-amber-own-P0-C16-R1002 | 14/15 | 35,569 | 29,102-40,281 | 0.403 | 2.154 | 27.1 |  |  | 1,522 | 229/182 | 567.0 | 634.3 | 15.7 (15.4-16.1) |
| T1-amber-own-P0-C256-R1002 | 15/15 | 24,724 | 22,161-26,600 | 9.223 | 23.963 | 37.0 |  |  | 1,538 | 229/182 | 626.8 | 593.2 | 34.9 (34.4-35.6) |
| T1-amber-own-P1-C16-R1002 | 15/15 | 14,786 | 11,717-15,965 | 0.945 | 4.377 | 65.1 |  |  | 16,580 | 552/320 | 628.1 | n/a | 33.0 (31.6-35.2) |
| T1-amber-own-P1-C256-R1002 | 15/15 | 11,116 | 10,040-12,092 | 20.451 | 57.203 | 81.1 |  |  | 16,616 | 553/326 | 694.1 | n/a | 47.2 (45.8-48.3) |
| T1-phoenix-bandit-caddy-P0-C16-R1002 | 15/15 | 1,703 | 1,663-2,088 | 7.576 | 32.362 | 503.8 |  |  | n/a | 229/368 | 1215.7 | 1283.3 | 209.6 (208.6-210.6) |
| T1-phoenix-bandit-caddy-P0-C256-R1002 | 15/15 | 1,343 | 1,033-1,548 | 163.991 | 498.874 | 632.6 |  |  | n/a | 235/438 | 1427.9 | 1355.8 | 263.1 (254.7-272.1) |
| T1-phoenix-bandit-caddy-P1-C16-R1002 | 15/15 | 1,160 | 983-1,456 | 11.012 | 45.135 | 739.9 |  |  | n/a | 553/507 | 1529.9 | n/a | 225.7 (174.7-231.9) |
| T1-phoenix-bandit-caddy-P1-C256-R1002 | 15/15 | 1,125 | 922-1,218 | 181.333 | 750.965 | 752.0 |  |  | n/a | 560/576 | 1635.3 | n/a | 268.4 (240.9-278.0) |
| T1-phoenix-bandit-own-P0-C16-R1002 | 15/15 | 4,784 | 4,048-5,457 | 2.848 | 9.850 | 183.1 |  |  | n/a | 229/351 | 2661.9 | 2735.4 | 164.0 (162.5-164.8) |
| T1-phoenix-bandit-own-P0-C256-R1002 | 0/15 | n/a | n/a-n/a | n/a | n/a | n/a |  |  | n/a | n/a/n/a | n/a | n/a | n/a (n/a-n/a) |
| T1-phoenix-bandit-own-P1-C16-R1002 | 15/15 | 2,997 | 2,455-3,584 | 4.509 | 15.646 | 291.1 |  |  | n/a | 552/489 | 2862.9 | n/a | 178.0 (166.2-216.9) |
| T1-phoenix-bandit-own-P1-C256-R1002 | 0/15 | n/a | n/a-n/a | n/a | n/a | n/a |  |  | n/a | n/a/n/a | n/a | n/a | n/a (n/a-n/a) |

| Idle cell | Level | Held (per pair) | On target | Process B/conn | Kernel TCP buffers B/conn | Kernel slab B/conn | Whole machine B/conn |
|---|---|---|---|---:|---:|---:|---:|
| T1-phoenix-bandit-own-idle-R1002 | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-phoenix-bandit-own-idle-R1002 | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 84,394 | 0 | 3,478 | 61,456 |
| T1-phoenix-bandit-own-idle-R1002 | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
