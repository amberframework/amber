| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T1-Dnew-P1-C256-R1002-KXmlkem | 1/1 | 9,728 | 9,728-9,728 | 21.472 | 65.526 | 90.5 |  |  | 16,731 | 556/336 | 790.4 | n/a | 144.7 (144.7-144.7) |
| T1-Dnew-P1-C256-R1002-KXmlkem-LG3xs-2vcpu-4gb | 1/1 | 9,898 | 9,898-9,898 | 21.747 | 70.345 | 89.2 |  |  | 16,730 | 555/331 | 784.5 | n/a | 148.7 (148.7-148.7) |
| T2-Dnew-P1-C256-S10-R1002-KXmlkem | 1/1 | 10,987 | 10,987-10,987 | 197.741 | 421.305 | 79.8 |  |  | 21,463 | 332/184 | n/a | n/a | 129.6 (129.6-129.6) |
| T2-Dnew-P1-C256-S10-R1002-KXmlkem-LG3xs-2vcpu-4gb | 1/1 | 11,522 | 11,522-11,522 | 188.416 | 417.792 | 75.4 |  |  | 21,424 | 332/184 | n/a | n/a | 145.7 (145.7-145.7) |

| Cell (AC3) | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | Full TLS handshake CPU µs | Handshakes/s | Peak anon MiB | Steady anon MiB | Wire out B/reply (with framing) | Load-gen CPU max % | Group |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| T1-Dnew-P1-C256-R1002-KXmlkem | 1/1 | 9,728 | 9,728-9,728 | 21.472 | 65.526 | 90.5 | n/a | n/a | 132.0 | 127.9 | 336.1 (364.9) | 19.5 | ok: X25519MLKEM768 |
| T1-Dnew-P1-C256-R1002-KXmlkem-LG3xs-2vcpu-4gb | 1/1 | 9,898 | 9,898-9,898 | 21.747 | 70.345 | 89.2 | n/a | n/a | 136.1 | 128.3 | 331.0 (358.2) | 6.6 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C256-S10-R1002-KXmlkem | 1/1 | 10,987 | 10,987-10,987 | 197.741 | 421.305 | 79.8 | n/a | n/a | 117.0 | 113.1 | 183.7 (191.2) | 13.7 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C256-S10-R1002-KXmlkem-LG3xs-2vcpu-4gb | 1/1 | 11,522 | 11,522-11,522 | 188.416 | 417.792 | 75.4 | n/a | n/a | 133.6 | 123.6 | 183.7 (191.1) | 7.1 | ok: X25519MLKEM768 |
