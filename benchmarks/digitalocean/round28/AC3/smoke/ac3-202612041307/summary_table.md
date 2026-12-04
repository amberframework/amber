| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T1-Dnew-P1-C256-R1002-KXmlkem | 1/1 | 10,161 | 10,161-10,161 | 21.079 | 60.073 | 87.7 |  |  | 16,725 | 555/330 | 770.8 | n/a | 117.6 (117.6-117.6) |
| T1-Dnew-P1-C256-R1002-KXmlkem-LG3xs-2vcpu-4gb | 1/1 | 10,218 | 10,218-10,218 | 20.620 | 62.846 | 88.2 |  |  | 16,725 | 555/331 | 761.4 | n/a | 121.2 (121.2-121.2) |
| T2-Dnew-P1-C256-S10-R1002-KXmlkem | 1/1 | 10,915 | 10,915-10,915 | 200.839 | 432.122 | 81.1 |  |  | 21,461 | 334/186 | n/a | n/a | 127.4 (127.4-127.4) |
| T2-Dnew-P1-C256-S10-R1002-KXmlkem-LG3xs-2vcpu-4gb | 0/1 | n/a | n/a-n/a | n/a | n/a | n/a |  |  | n/a | n/a/n/a | n/a | n/a | n/a (n/a-n/a) |

| Cell (AC3) | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | Full TLS handshake CPU µs | Handshakes/s | Peak anon MiB | Steady anon MiB | Wire out B/reply (with framing) | Load-gen CPU max % | Group |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| T1-Dnew-P1-C256-R1002-KXmlkem | 1/1 | 10,161 | 10,161-10,161 | 21.079 | 60.073 | 87.7 | n/a | n/a | 105.0 | 94.7 | 329.7 (356.3) | 23.2 | ok: X25519MLKEM768 |
| T1-Dnew-P1-C256-R1002-KXmlkem-LG3xs-2vcpu-4gb | 1/1 | 10,218 | 10,218-10,218 | 20.620 | 62.846 | 88.2 | n/a | n/a | 108.6 | 92.8 | 330.7 (357.6) | 7.8 | INVALID:  |
| T2-Dnew-P1-C256-S10-R1002-KXmlkem | 1/1 | 10,915 | 10,915-10,915 | 200.839 | 432.122 | 81.1 | n/a | n/a | 116.3 | 116.3 | 186.0 (193.7) | 14.9 | ok: X25519MLKEM768 |
| T2-Dnew-P1-C256-S10-R1002-KXmlkem-LG3xs-2vcpu-4gb | 0/1 | n/a | n/a-n/a | n/a | n/a | n/a | n/a | n/a | n/a | n/a | n/a (n/a) | n/a | ok: X25519MLKEM768 |
