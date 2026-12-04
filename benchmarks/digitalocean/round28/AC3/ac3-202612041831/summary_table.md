| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T1-Dnew-P1-C256-R1002-KXmlkem | 3/3 | 16,627 | 16,522-17,239 | 13.010 | 33.682 | 56.3 |  |  | 16,608 | 553/321 | 619.2 | n/a | 146.8 (144.5-147.5) |
| T1-Dnew-P1-C256-R1002-KXmlkem-LG3xs-2vcpu-4gb | 3/3 | 16,821 | 16,772-17,277 | 13.015 | 34.089 | 55.7 |  |  | 16,608 | 553/321 | 593.8 | n/a | 145.6 (140.9-151.1) |
| T2-Dnew-P1-C256-S10-R1002-KXmlkem | 3/3 | 22,296 | 21,068-22,434 | 100.976 | 228.114 | 40.5 |  |  | 20,848 | 323/175 | n/a | n/a | 167.9 (164.5-169.1) |
| T2-Dnew-P1-C256-S10-R1002-KXmlkem-LG3xs-2vcpu-4gb | 3/3 | 21,949 | 21,585-22,185 | 100.352 | 233.472 | 41.1 |  |  | 20,850 | 323/176 | n/a | n/a | 163.6 (163.0-169.9) |

| Cell (AC3) | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | Full TLS handshake CPU µs | Handshakes/s | Peak anon MiB | Steady anon MiB | Wire out B/reply (with framing) | Load-gen CPU max % | Group |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| T1-Dnew-P1-C256-R1002-KXmlkem | 3/3 | 16,627 | 16,522-17,239 | 13.010 | 33.682 | 56.3 | n/a | n/a | 136.4 | 123.6 | 321.4 (345.6) | 27.1 | ok: X25519MLKEM768 |
| T1-Dnew-P1-C256-R1002-KXmlkem-LG3xs-2vcpu-4gb | 3/3 | 16,821 | 16,772-17,277 | 13.015 | 34.089 | 55.7 | n/a | n/a | 135.1 | 122.9 | 321.2 (345.4) | 10.4 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C256-S10-R1002-KXmlkem | 3/3 | 22,296 | 21,068-22,434 | 100.976 | 228.114 | 40.5 | n/a | n/a | 157.9 | 157.3 | 175.4 (181.0) | 12.6 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C256-S10-R1002-KXmlkem-LG3xs-2vcpu-4gb | 3/3 | 21,949 | 21,585-22,185 | 100.352 | 233.472 | 41.1 | n/a | n/a | 153.5 | 153.1 | 175.7 (181.2) | 6.5 | ok: X25519MLKEM768 |
