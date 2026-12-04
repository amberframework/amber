| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|

| Idle cell | Level | Held (per pair) | On target | Process B/conn | Kernel TCP buffers B/conn | Kernel slab B/conn | Whole machine B/conn |
|---|---|---|---|---:|---:|---:|---:|
| T1-Dnew-idle-R1002-KXmlkem | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T1-Dnew-idle-R1002-KXmlkem | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 80,912 | 0 | 4,071 | 88,785 |
| T1-Dnew-idle-R1002-KXmlkem | STOPPED 3500 | 3500 / 3500 / 3500 | 3500 / 3500 / 3500 | 72,417 | 0 | 4,221 | 81,706 |
| T1-Dnew-idle-R1002-KXmlkem | after close | 0 / 0 | 0 / 0 | n/a | n/a | n/a | n/a |
| T2-Dnew-idle-R1002-KXmlkem | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T2-Dnew-idle-R1002-KXmlkem | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 165,794 | 0 | 4,223 | 184,742 |
| T2-Dnew-idle-R1002-KXx25519 | level 0 | 0 / 0 / 0 | 0 / 0 / 0 | n/a | n/a | n/a | n/a |
| T2-Dnew-idle-R1002-KXx25519 | AT 1000 | 1000 / 1000 / 1000 | 1000 / 1000 / 1000 | 161,792 | 0 | 5,497 | 179,532 |
| T2-Dnew-idle-R1002-KXx25519 | STOPPED 1500 | 1500 / 1500 | 1500 / 1500 | 158,779 | 0 | 4,693 | 178,886 |
| T2-Dnew-idle-R1002-KXx25519 | after close | 0 / 0 | 0 / 0 | n/a | n/a | n/a | n/a |
