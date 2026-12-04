| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T1-Dnew-P2-C16-R1002-dnew | 13/15 | 7,360 | 2,943-9,401 | 1.718 | 7.965 | 81.0 |  |  | 13,753 | 518/302 | 733.3 | n/a | 19.0 (15.9-19.5) |
| T1-Dnew-P3-C16-R1002-dnew | 13/15 | 7,134 | 2,897-9,143 | 1.808 | 8.098 | 90.6 |  |  | 15,753 | 577/438 | 762.0 | n/a | 18.7 (17.4-19.2) |
