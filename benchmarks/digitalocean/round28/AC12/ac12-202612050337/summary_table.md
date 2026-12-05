| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T1-Dnew-P1-C16-R1002-base-KXmlkem | 1/1 | 21,998 | 21,998-21,998 | 0.605 | 2.333 | 44.8 |  |  | 9,947 | 552/320 | 675.3 | n/a | 18.1 (18.1-18.1) |
| T1-Dnew-P1-C16-R1002-off-KXmlkem | 1/1 | 19,491 | 19,491-19,491 | 0.659 | 2.733 | 49.8 |  |  | 10,524 | 552/320 | 689.3 | n/a | 17.4 (17.4-17.4) |
| T1-Dnew-P1-C16-R1002-on-KXmlkem | 1/1 | 21,976 | 21,976-21,976 | 0.614 | 2.539 | 44.8 |  |  | 10,521 | 552/320 | 652.9 | n/a | 18.4 (18.4-18.4) |
| T2-Dnew-P1-C16-S10-R1002-base-KXmlkem | 1/1 | 29,553 | 29,553-29,553 | 5.082 | 10.225 | 33.3 |  |  | 14,107 | 321/173 | n/a | n/a | 27.9 (27.9-27.9) |
| T2-Dnew-P1-C16-S10-R1002-off-KXmlkem | 1/1 | 29,696 | 29,696-29,696 | 4.691 | 10.207 | 33.0 |  |  | 14,115 | 322/173 | n/a | n/a | 30.5 (30.5-30.5) |
| T2-Dnew-P1-C16-S10-R1002-on-KXmlkem | 1/1 | 26,758 | 26,758-26,758 | 5.852 | 12.339 | 36.5 |  |  | 14,311 | 322/173 | n/a | n/a | 30.8 (30.8-30.8) |

| Idle cell | Level | Held (per pair) | On target | Process B/conn | Kernel TCP buffers B/conn | Kernel slab B/conn | Whole machine B/conn |
|---|---|---|---|---:|---:|---:|---:|
| T1-Dnew-idle-R1002-base-KXmlkem | level 0 | 0 | 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-base-KXmlkem | AT 1000 | 1000 | 1000 | 84,586 | 0 | 3,682 | 93,139 |
| T1-Dnew-idle-R1002-base-KXmlkem | after close | 0 | 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-off-KXmlkem | level 0 | 0 | 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-off-KXmlkem | AT 1000 | 1000 | 1000 | 85,135 | 0 | 3,478 | 91,341 |
| T1-Dnew-idle-R1002-off-KXmlkem | after close | 0 | 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-on-KXmlkem | level 0 | 0 | 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-on-KXmlkem | AT 1000 | 1000 | 1000 | 62,960 | 0 | 4,231 | 45,044 |
| T1-Dnew-idle-R1002-on-KXmlkem | after close | 0 | 0 | n/a | n/a | n/a | n/a |

| Cell (AC3) | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | Full TLS handshake CPU µs | Handshakes/s | Peak anon MiB | Steady anon MiB | Wire out B/reply (with framing) | Load-gen CPU max % | Group |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| T1-Dnew-P1-C16-R1002-base-KXmlkem | 1/1 | 21,998 | 21,998-21,998 | 0.605 | 2.333 | 44.8 | n/a | n/a | 10.4 | 9.8 | 320.3 (344.3) | 16.6 | ok: X25519MLKEM768 |
| T1-Dnew-P1-C16-R1002-off-KXmlkem | 1/1 | 19,491 | 19,491-19,491 | 0.659 | 2.733 | 49.8 | n/a | n/a | 9.8 | 9.2 | 320.3 (344.3) | 21.9 | ok: X25519MLKEM768 |
| T1-Dnew-P1-C16-R1002-on-KXmlkem | 1/1 | 21,976 | 21,976-21,976 | 0.614 | 2.539 | 44.8 | n/a | n/a | 10.7 | 10.1 | 320.3 (344.3) | 18.5 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C16-S10-R1002-base-KXmlkem | 1/1 | 29,553 | 29,553-29,553 | 5.082 | 10.225 | 33.3 | n/a | n/a | 20.4 | 17.6 | 172.7 (177.5) | 9.2 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C16-S10-R1002-off-KXmlkem | 1/1 | 29,696 | 29,696-29,696 | 4.691 | 10.207 | 33.0 | n/a | n/a | 22.8 | 19.7 | 172.6 (177.5) | 8.8 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C16-S10-R1002-on-KXmlkem | 1/1 | 26,758 | 26,758-26,758 | 5.852 | 12.339 | 36.5 | n/a | n/a | 23.0 | 19.8 | 172.7 (177.5) | 8.6 | ok: X25519MLKEM768 |
