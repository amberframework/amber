| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T2-Dnew-P1-C16-S10-R1002-base-KXmlkem | 15/15 | 21,933 | 19,682-26,485 | 7.414 | 15.812 | 44.5 |  |  | 14,092 | 326/177 | n/a | n/a | 26.6 (26.2-28.4) |
| T2-Dnew-P1-C16-S10-R1002-off-KXmlkem | 15/15 | 22,878 | 19,843-27,902 | 6.345 | 14.438 | 42.3 |  |  | 14,153 | 325/177 | n/a | n/a | 30.6 (26.4-30.8) |
| T2-Dnew-P1-C16-S10-R1002-on-KXmlkem | 15/15 | 23,563 | 20,779-27,477 | 6.069 | 13.608 | 41.2 |  |  | 14,377 | 326/177 | n/a | n/a | 30.7 (26.6-31.0) |
| T2-Dnew-P1-C256-S10-R1002-base-KXmlkem | 15/15 | 18,934 | 17,178-22,290 | 117.198 | 261.228 | 47.2 |  |  | 14,375 | 328/180 | n/a | n/a | 139.5 (125.4-145.4) |
| T2-Dnew-P1-C256-S10-R1002-off-KXmlkem | 15/15 | 19,922 | 18,470-23,378 | 114.718 | 247.512 | 45.1 |  |  | 14,292 | 328/180 | n/a | n/a | 147.3 (145.0-161.4) |
| T2-Dnew-P1-C256-S10-R1002-on-KXmlkem | 15/15 | 19,335 | 17,849-22,484 | 116.648 | 252.334 | 46.2 |  |  | 14,521 | 328/180 | n/a | n/a | 148.0 (142.9-148.9) |

| Idle cell | Level | Held (per pair) | On target | Process B/conn | Kernel TCP buffers B/conn | Kernel slab B/conn | Whole machine B/conn |
|---|---|---|---|---:|---:|---:|---:|
| T1-Dnew-idle-R1002-base-KXmlkem | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-base-KXmlkem | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 85,135 | 0 | 4,354 | 72,565 |
| T1-Dnew-idle-R1002-base-KXmlkem | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-off-KXmlkem | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-off-KXmlkem | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 84,713 | 0 | 4,186 | 122,229 |
| T1-Dnew-idle-R1002-off-KXmlkem | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-on-KXmlkem | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-on-KXmlkem | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 59,695 | 0 | 4,182 | 47,145 |
| T1-Dnew-idle-R1002-on-KXmlkem | after close | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |

| Cell (AC3) | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | Full TLS handshake CPU µs | Handshakes/s | Peak anon MiB | Steady anon MiB | Wire out B/reply (with framing) | Load-gen CPU max % | Group |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| T2-Dnew-P1-C16-S10-R1002-base-KXmlkem | 15/15 | 21,933 | 19,682-26,485 | 7.414 | 15.812 | 44.5 | n/a | n/a | 20.0 | 18.9 | 177.0 (183.2) | 12.6 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C16-S10-R1002-off-KXmlkem | 15/15 | 22,878 | 19,843-27,902 | 6.345 | 14.438 | 42.3 | n/a | n/a | 22.9 | 22.6 | 176.7 (182.7) | 12.6 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C16-S10-R1002-on-KXmlkem | 15/15 | 23,563 | 20,779-27,477 | 6.069 | 13.608 | 41.2 | n/a | n/a | 23.0 | 22.7 | 176.8 (182.8) | 12.6 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C256-S10-R1002-base-KXmlkem | 15/15 | 18,934 | 17,178-22,290 | 117.198 | 261.228 | 47.2 | n/a | n/a | 126.8 | 125.8 | 180.1 (187.1) | 12.6 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C256-S10-R1002-off-KXmlkem | 15/15 | 19,922 | 18,470-23,378 | 114.718 | 247.512 | 45.1 | n/a | n/a | 134.4 | 132.9 | 180.1 (187.0) | 12.6 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C256-S10-R1002-on-KXmlkem | 15/15 | 19,335 | 17,849-22,484 | 116.648 | 252.334 | 46.2 | n/a | n/a | 135.1 | 133.7 | 180.0 (187.0) | 12.6 | ok: X25519MLKEM768 |
