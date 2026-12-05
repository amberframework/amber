| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T2-Dnew-P1-C16-S10-R1002-base-KXmlkem | 15/15 | 22,247 | 20,060-25,545 | 7.247 | 15.887 | 43.6 |  |  | 14,092 | 326/177 | n/a | n/a | 26.6 (26.1-30.3) |
| T2-Dnew-P1-C16-S10-R1002-off-KXmlkem | 15/15 | 22,910 | 20,773-28,892 | 6.369 | 14.166 | 42.4 |  |  | 14,153 | 326/177 | n/a | n/a | 30.2 (26.1-30.6) |
| T2-Dnew-P1-C16-S10-R1002-on-KXmlkem | 15/15 | 6,109 | 5,555-7,743 | 25.018 | 51.533 | 86.6 |  |  | 15,155 | 330/177 | n/a | n/a | 36.1 (32.2-91.2) |
| T2-Dnew-P1-C256-S10-R1002-base-KXmlkem | 15/15 | 18,669 | 17,182-23,589 | 119.388 | 263.618 | 47.7 |  |  | 14,377 | 328/180 | n/a | n/a | 137.7 (130.6-144.4) |
| T2-Dnew-P1-C256-S10-R1002-off-KXmlkem | 15/15 | 19,065 | 18,574-24,483 | 118.378 | 255.156 | 46.5 |  |  | 14,297 | 328/180 | n/a | n/a | 145.5 (144.9-148.3) |
| T2-Dnew-P1-C256-S10-R1002-on-KXmlkem | 15/15 | 5,363 | 5,022-7,334 | 437.837 | 782.161 | 93.2 |  |  | 15,620 | 334/184 | n/a | n/a | 128.6 (124.6-147.1) |

| Idle cell | Level | Held (per pair) | On target | Process B/conn | Kernel TCP buffers B/conn | Kernel slab B/conn | Whole machine B/conn |
|---|---|---|---|---:|---:|---:|---:|
| T1-Dnew-idle-R1002-base-KXmlkem | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-base-KXmlkem | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 84,697 | 0 | 4,035 | 55,755 |
| T1-Dnew-idle-R1002-base-KXmlkem | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-off-KXmlkem | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-off-KXmlkem | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 85,258 | 0 | 4,014 | 94,941 |
| T1-Dnew-idle-R1002-off-KXmlkem | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-on-KXmlkem | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-on-KXmlkem | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 59,662 | 0 | 4,084 | 44,265 |
| T1-Dnew-idle-R1002-on-KXmlkem | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |

| Cell (AC3) | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | Full TLS handshake CPU µs | Handshakes/s | Peak anon MiB | Steady anon MiB | Wire out B/reply (with framing) | Load-gen CPU max % | Group |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| T2-Dnew-P1-C16-S10-R1002-base-KXmlkem | 15/15 | 22,247 | 20,060-25,545 | 7.247 | 15.887 | 43.6 | n/a | n/a | 19.2 | 18.6 | 176.9 (183.1) | 17.8 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C16-S10-R1002-off-KXmlkem | 15/15 | 22,910 | 20,773-28,892 | 6.369 | 14.166 | 42.4 | n/a | n/a | 22.8 | 22.5 | 176.7 (182.7) | 19.8 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C16-S10-R1002-on-KXmlkem | 15/15 | 6,109 | 5,555-7,743 | 25.018 | 51.533 | 86.6 | n/a | n/a | 23.4 | 23.2 | 177.0 (183.0) | 12.5 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C256-S10-R1002-base-KXmlkem | 15/15 | 18,669 | 17,182-23,589 | 119.388 | 263.618 | 47.7 | n/a | n/a | 124.6 | 123.3 | 179.7 (186.4) | 17.9 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C256-S10-R1002-off-KXmlkem | 15/15 | 19,065 | 18,574-24,483 | 118.378 | 255.156 | 46.5 | n/a | n/a | 132.6 | 131.7 | 180.0 (186.7) | 18.2 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C256-S10-R1002-on-KXmlkem | 15/15 | 5,363 | 5,022-7,334 | 437.837 | 782.161 | 93.2 | n/a | n/a | 117.0 | 115.5 | 183.5 (190.7) | 15.8 | ok: X25519MLKEM768 |
