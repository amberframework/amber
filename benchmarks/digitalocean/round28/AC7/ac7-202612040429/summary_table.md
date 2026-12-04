| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T1-Dnew-P2-C16-R1002-dnew | 14/15 | 13,288 | 10,073-16,418 | 0.987 | 4.027 | 71.7 |  |  | 13,749 | 518/302 | 712.5 | n/a | 18.9 (16.0-19.2) |
| T1-Dnew-P3-C16-R1002-dnew | 15/15 | 12,100 | 10,605-15,769 | 1.118 | 4.272 | 79.4 |  |  | 14,453 | 577/438 | 697.0 | n/a | 18.9 (18.6-19.2) |
