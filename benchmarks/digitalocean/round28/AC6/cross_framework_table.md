# AC6 cross-framework table

Generated 2026-12-04T11:55:59Z by `harness/analyze_ac6.rb` from 7 session(s): `ac6-202612040626`, `ac6-202612040634`, `ac6-202612040730`, `ac6-202612040740`, `ac6-202612040815`, `ac6-202612040917`, `ac6-202612040925`. Raw figures and per-unit breakdowns: `combined.json`.

Every row is TLS 1.3 on the 1 vCPU, 512 MB droplet (`s-1vcpu-512mb-10gb`, nyc1), the 1,002-route table, keep-alive connections. Front `own`: the framework's own TLS server; `caddy`: Caddy terminates TLS and proxies HTTP/1.1 on loopback (its CPU and memory are included). CPU and memory cover the server's whole process tree. Busy memory per connection is the median peak during the runs above the median of the same server freshly started and at rest, divided by the connections; the table shows it at 256 connections, and the position table gives the 16-connection figure, which is not the bar (the collector's heap swings there are larger than 16 connections' share, and one peer's figure is negative). It depends on run order: a variant's process serves the cells in a rotating order, so a 256-connection peak includes whatever earlier runs left in the heap. Idle memory per connection is at 1,000 held TLS connections. Amber has two rows: `amber-generated`, the app `amber new --tls` generates (the row of record for the bar, a full stack like each peer's), and `amber`, Amber core: the benchmark server (`benchmarks/schema_contract_http_server.cr`), router and schema path with no pipes and a raw P0 handler. GC heap allocation per request is measured for the Crystal workload server only (amber rows); n/a elsewhere.

## P0: GET on a filler route (AC1's P0)

| Framework | Front | Conns | Runs kept (pairs) | Excluded for client timeouts only | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | Busy KiB/conn (peak) | Peak MiB | Idle KiB/conn (1,000) | Wire in/out B/req | GC alloc B/req |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Amber, as generated (`amber new --tls`) | own | 16 | 13 (3) |  | 27,103 | 20,990-35,051 | 0.499 | 2.117 | 34.2 | n/a | 28.0 | 58.1 | 229/382 | n/a |
| Amber, as generated (`amber new --tls`) | own | 256 | 13 (3) |  | 20,308 | 15,855-24,382 | 10.849 | 31.832 | 44.9 | 110.8 | 45.2 | 58.1 | 229/383 | n/a |
| Amber, as generated (`amber new --tls`) | caddy | 16 | 15 (3) |  | 3,672 | 2,456-4,939 | 3.709 | 14.524 | 255.7 | n/a | 77.0 | n/a | 229/411 | n/a |
| Amber, as generated (`amber new --tls`) | caddy | 256 | 14 (3) |  | 1,883 | 1,531-2,395 | 123.942 | 354.572 | 457.2 | 379.2 | 155.9 | n/a | 234/480 | n/a |
| Amber core (benchmark server, no pipes) | own | 16 | 95 (21) |  | 33,659 | 24,459-45,327 | 0.422 | 2.175 | 28.2 | n/a | 13.5 | 61.3 | 229/182 | 1,522 |
| Amber core (benchmark server, no pipes) | own | 256 | 102 (21) |  | 24,100 | 18,802-34,003 | 9.491 | 24.575 | 38.0 | 95.5 | 32.9 | 61.3 | 229/182 | 1,538 |
| Amber core (benchmark server, no pipes) | caddy | 16 | 15 (3) |  | 4,720 | 3,555-6,449 | 2.945 | 10.871 | 203.3 | n/a | 63.4 | n/a | 229/211 | 1,992 |
| Amber core (benchmark server, no pipes) | caddy | 256 | 15 (3) |  | 2,255 | 1,928-3,128 | 103.374 | 300.049 | 387.0 | 332.0 | 136.0 | n/a | 233/279 | 47,440 |
| go-nethttp | own | 16 | 14 (3) |  | 21,577 | 18,933-23,585 | 0.669 | 2.420 | 44.5 | n/a | 12.7 | 31.4 | 229/195 | n/a |
| go-nethttp | own | 256 | 15 (3) |  | 19,233 | 17,830-21,029 | 12.699 | 29.160 | 50.8 | 60.0 | 22.7 | 31.4 | 229/195 | n/a |
| go-nethttp | caddy | 16 | 15 (3) |  | 3,628 | 3,263-4,230 | 3.778 | 13.641 | 263.9 | n/a | 63.2 | n/a | 229/211 | n/a |
| go-nethttp | caddy | 256 | 15 (3) |  | 2,085 | 1,841-2,328 | 117.731 | 257.876 | 447.5 | 250.5 | 113.0 | n/a | 233/280 | n/a |
| node-fastify | own | 16 | 15 (3) |  | 11,135 | 9,045-12,683 | 1.150 | 4.419 | 78.0 | n/a | 107.0 | 28.1 | 229/244 | n/a |
| node-fastify | own | 256 | 14 (3) |  | 9,355 | 7,322-10,300 | 23.399 | 67.518 | 94.2 | 73.5 | 115.3 | 28.1 | 230/253 | n/a |
| node-fastify | caddy | 16 | 15 (3) |  | 2,730 | 2,431-3,098 | 4.659 | 20.517 | 320.1 | n/a | 156.5 | n/a | 229/211 | n/a |
| node-fastify | caddy | 256 | 15 (3) |  | 1,625 | 1,323-1,758 | 142.807 | 416.826 | 524.9 | 239.0 | 200.0 | n/a | 235/281 | n/a |
| rails-puma | own | 16 | 15 (3) |  | 1,169 | 912-1,550 | 11.770 | 42.465 | 764.3 | n/a | 103.9 | 39.9 | 231/600 | n/a |
| rails-puma | own | 256 | 15 (3) |  | 1,148 | 946-1,391 | 196.233 | 440.835 | 770.1 | 247.9 | 139.0 | 39.9 | 236/669 | n/a |
| rails-puma | caddy | 16 | 15 (3) |  | 751 | 618-897 | 18.198 | 66.982 | 1172.9 | n/a | 150.1 | n/a | 230/658 | n/a |
| rails-puma | caddy | 256 | 15 (3) |  | 670 | 526-846 | 346.476 | 693.793 | 1292.9 | 331.3 | 202.2 | n/a | 242/725 | n/a |
| phoenix-bandit | own | 16 | 15 (3) |  | 4,784 | 4,048-5,457 | 2.848 | 9.850 | 183.1 | n/a | 131.1 | 82.4 | 229/351 | n/a |
| phoenix-bandit | own | 256 | 0 (0) | 15 (136, 212, 102, 133, 160, 103, 263, 347, 226, 378, 198, 172, 512, 252, 513 timeouts) | n/a | n/a-n/a | n/a | n/a | n/a | n/a | n/a | 82.4 | n/a/n/a | n/a |
| phoenix-bandit | caddy | 16 | 15 (3) |  | 1,703 | 1,663-2,088 | 7.576 | 32.362 | 503.8 | n/a | 176.7 | n/a | 229/368 | n/a |
| phoenix-bandit | caddy | 256 | 15 (3) |  | 1,343 | 1,033-1,548 | 163.991 | 498.874 | 632.6 | 236.3 | 230.2 | n/a | 235/438 | n/a |
| kemal | own | 16 | 13 (3) |  | 27,548 | 24,216-34,070 | 0.513 | 1.804 | 34.1 | n/a | 15.0 | 84.0 | 229/219 | n/a |
| kemal | own | 256 | 12 (3) |  | 18,902 | 17,575-24,614 | 11.824 | 33.580 | 48.0 | 174.5 | 53.2 | 84.0 | 229/220 | n/a |
| kemal | caddy | 16 | 14 (3) |  | 3,797 | 3,189-5,040 | 3.637 | 13.628 | 251.0 | n/a | 60.2 | n/a | 229/211 | n/a |
| kemal | caddy | 256 | 15 (3) |  | 1,720 | 1,432-2,379 | 137.084 | 370.024 | 503.6 | 319.0 | 129.3 | n/a | 234/281 | n/a |
| **median of the peers** (5 of 5) | own | 16 |  |  | 11,135 |  | 1.150 | 4.419 | 78.0 | n/a | 103.9 | 39.9 | 229/244 | n/a |
| **median of the peers** (4 of 5) | own | 256 |  |  | 14,128 |  | 18.049 | 50.549 | 72.5 | 124.0 | 84.2 | 39.9 | 230/236 | n/a |
| **median of the peers** (5 of 5) | caddy | 16 |  |  | 2,730 |  | 4.659 | 20.517 | 320.1 | n/a | 150.1 | n/a | 229/211 | n/a |
| **median of the peers** (5 of 5) | caddy | 256 |  |  | 1,625 |  | 142.807 | 416.826 | 524.9 | 250.5 | 200.0 | n/a | 235/281 | n/a |

## P1: schema JSON POST (typed decode and validation)

| Framework | Front | Conns | Runs kept (pairs) | Excluded for client timeouts only | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | Busy KiB/conn (peak) | Peak MiB | Idle KiB/conn (1,000) | Wire in/out B/req | GC alloc B/req |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Amber, as generated (`amber new --tls`) | own | 16 | 15 (3) |  | 12,223 | 9,293-15,590 | 1.030 | 6.743 | 73.4 | n/a | 56.2 | 58.1 | 552/520 | n/a |
| Amber, as generated (`amber new --tls`) | own | 256 | 14 (3) |  | 9,689 | 7,469-12,690 | 21.737 | 72.149 | 91.7 | 181.6 | 62.9 | 58.1 | 553/528 | n/a |
| Amber, as generated (`amber new --tls`) | caddy | 16 | 15 (3) |  | 2,450 | 1,874-3,093 | 5.339 | 22.602 | 377.1 | n/a | 118.7 | n/a | 552/549 | n/a |
| Amber, as generated (`amber new --tls`) | caddy | 256 | 15 (3) |  | 1,491 | 1,150-1,867 | 157.538 | 428.918 | 571.4 | 422.7 | 166.8 | n/a | 558/619 | n/a |
| Amber core (benchmark server, no pipes) | own | 16 | 95 (21) |  | 13,785 | 8,887-20,474 | 1.001 | 4.427 | 69.0 | n/a | 30.6 | 61.3 | 552/320 | 16,581 |
| Amber core (benchmark server, no pipes) | own | 256 | 102 (21) |  | 10,601 | 7,709-15,263 | 21.510 | 62.039 | 85.2 | 143.7 | 44.9 | 61.3 | 553/326 | 16,618 |
| Amber core (benchmark server, no pipes) | caddy | 16 | 15 (3) |  | 2,905 | 2,141-4,120 | 4.632 | 17.728 | 324.9 | n/a | 93.3 | n/a | 552/349 | 17,293 |
| Amber core (benchmark server, no pipes) | caddy | 256 | 15 (3) |  | 1,730 | 1,358-2,409 | 138.545 | 353.006 | 504.7 | 371.0 | 145.8 | n/a | 557/419 | 63,646 |
| go-nethttp | own | 16 | 14 (3) |  | 14,629 | 13,010-16,685 | 0.992 | 3.651 | 66.3 | n/a | 13.6 | 31.4 | 552/333 | n/a |
| go-nethttp | own | 256 | 15 (3) |  | 13,101 | 12,110-14,220 | 18.827 | 44.981 | 74.7 | 60.0 | 22.7 | 31.4 | 553/336 | n/a |
| go-nethttp | caddy | 16 | 15 (3) |  | 2,715 | 2,341-3,144 | 5.024 | 18.203 | 351.1 | n/a | 69.6 | n/a | 552/349 | n/a |
| go-nethttp | caddy | 256 | 15 (3) |  | 1,718 | 1,516-1,892 | 145.520 | 297.743 | 544.0 | 251.9 | 113.4 | n/a | 557/418 | n/a |
| node-fastify | own | 16 | 15 (3) |  | 5,774 | 4,806-6,595 | 2.215 | 8.628 | 149.7 | n/a | 119.2 | 28.1 | 552/382 | n/a |
| node-fastify | own | 256 | 10 (3) | 5 (12, 29, 41, 20, 5 timeouts) | 5,383 | 4,679-6,031 | 40.740 | 111.400 | 162.5 | 140.5 | 132.0 | 28.1 | 554/421 | n/a |
| node-fastify | caddy | 16 | 15 (3) |  | 1,964 | 1,606-2,246 | 6.696 | 30.358 | 451.0 | n/a | 163.9 | n/a | 552/350 | n/a |
| node-fastify | caddy | 256 | 15 (3) |  | 1,326 | 1,178-1,487 | 176.011 | 468.115 | 643.6 | 252.8 | 203.4 | n/a | 558/420 | n/a |
| rails-puma | own | 16 | 15 (3) |  | 918 | 692-1,052 | 14.492 | 51.957 | 977.8 | n/a | 134.9 | 39.9 | 554/741 | n/a |
| rails-puma | own | 256 | 15 (3) |  | 842 | 619-1,002 | 266.717 | 543.508 | 1049.5 | 274.3 | 145.6 | 39.9 | 562/810 | n/a |
| rails-puma | caddy | 16 | 15 (3) |  | 540 | 431-636 | 24.909 | 87.472 | 1606.2 | n/a | 169.5 | n/a | 554/801 | n/a |
| rails-puma | caddy | 256 | 15 (3) |  | 527 | 382-594 | 446.426 | 838.281 | 1631.6 | 332.9 | 202.6 | n/a | 569/865 | n/a |
| phoenix-bandit | own | 16 | 15 (3) |  | 2,997 | 2,455-3,584 | 4.509 | 15.646 | 291.1 | n/a | 145.5 | 82.4 | 552/489 | n/a |
| phoenix-bandit | own | 256 | 0 (0) | 15 (1080, 1152, 1176, 1176, 1248, 1320, 1284, 1320, 1308, 1332, 1356, 1308, 1368, 1284, 1452 timeouts) | n/a | n/a-n/a | n/a | n/a | n/a | n/a | n/a | 82.4 | n/a/n/a | n/a |
| phoenix-bandit | caddy | 16 | 15 (3) |  | 1,160 | 983-1,456 | 11.012 | 45.135 | 739.9 | n/a | 192.9 | n/a | 553/507 | n/a |
| phoenix-bandit | caddy | 256 | 15 (3) |  | 1,125 | 922-1,218 | 181.333 | 750.965 | 752.0 | 257.7 | 235.6 | n/a | 560/576 | n/a |
| kemal | own | 16 | 13 (3) |  | 14,030 | 11,183-16,776 | 0.965 | 3.486 | 67.2 | n/a | 51.6 | 84.0 | 552/357 | n/a |
| kemal | own | 256 | 13 (3) |  | 11,347 | 9,706-13,524 | 19.713 | 57.984 | 79.6 | 215.2 | 63.3 | 84.0 | 553/363 | n/a |
| kemal | caddy | 16 | 13 (3) |  | 2,684 | 2,303-3,791 | 5.012 | 19.328 | 348.2 | n/a | 70.1 | n/a | 552/349 | n/a |
| kemal | caddy | 256 | 15 (3) |  | 1,516 | 1,153-2,083 | 159.104 | 405.115 | 572.2 | 326.2 | 131.1 | n/a | 558/419 | n/a |
| **median of the peers** (5 of 5) | own | 16 |  |  | 5,774 |  | 2.215 | 8.628 | 149.7 | n/a | 119.2 | 39.9 | 552/382 | n/a |
| **median of the peers** (4 of 5) | own | 256 |  |  | 8,365 |  | 30.226 | 84.692 | 121.0 | 177.8 | 97.7 | 39.9 | 553/392 | n/a |
| **median of the peers** (5 of 5) | caddy | 16 |  |  | 1,964 |  | 6.696 | 30.358 | 451.0 | n/a | 163.9 | n/a | 552/350 | n/a |
| **median of the peers** (5 of 5) | caddy | 256 |  |  | 1,326 |  | 176.011 | 468.115 | 643.6 | 257.7 | 202.6 | n/a | 558/420 | n/a |

## Amber against the median of the five peers

Percent is (Amber - peer median) / peer median: negative means Amber uses less. The bar (PLAN section 8) is CPU µs per request and memory per connection at T1, at 16 and 256 connections; busy memory counts at 256 connections. The second median also counts Phoenix at 256 connections on its own server by its runs, all of which the harness excluded for client timeouts; the verdict takes the stricter of the two percentages. Client timeouts are excluded under the harness's client-error rule, which PLAN 4 does not list; their cause is not investigated.

| Row | Front | Measure | Amber | Peer median (peers) | Amber vs median | Peer median with Phoenix's timeout runs (peers) | Amber vs that median | Verdict |
|---|---|---|---:|---:|---:|---:|---:|---|
| Amber, as generated (`amber new --tls`) | own | P0-C16 CPU per request | 34.2 µs | 78.0 µs (5) | -56.2% | 78.0 µs (5) | -56.2% | pass |
| Amber, as generated (`amber new --tls`) | own | P0-C16 busy memory per connection | 670.8 KiB | 347.1 KiB (5) | +93.3% | 347.1 KiB (5) | +93.3% | not the bar |
| Amber, as generated (`amber new --tls`) | own | P0-C256 CPU per request | 44.9 µs | 72.5 µs (4) | -38.1% | 94.2 µs (5) | -52.3% | pass |
| Amber, as generated (`amber new --tls`) | own | P0-C256 busy memory per connection | 110.8 KiB | 124.0 KiB (4) | -10.7% | 139.4 KiB (5) | -20.5% | pass |
| Amber, as generated (`amber new --tls`) | own | P1-C16 CPU per request | 73.4 µs | 149.7 µs (5) | -51.0% | 149.7 µs (5) | -51.0% | pass |
| Amber, as generated (`amber new --tls`) | own | P1-C16 busy memory per connection | 2473.3 KiB | 1430.4 KiB (5) | +72.9% | 1430.4 KiB (5) | +72.9% | not the bar |
| Amber, as generated (`amber new --tls`) | own | P1-C256 CPU per request | 91.7 µs | 121.0 µs (4) | -24.2% | 162.5 µs (5) | -43.6% | pass |
| Amber, as generated (`amber new --tls`) | own | P1-C256 busy memory per connection | 181.6 KiB | 177.8 KiB (4) | +2.1% | 140.5 KiB (5) | +29.2% | miss |
| Amber, as generated (`amber new --tls`) | own | idle_1000 idle memory per connection | 58.1 KiB | 39.9 KiB (5) | +45.7% | same | same | miss |
| Amber core (benchmark server, no pipes) | own | P0-C16 CPU per request | 28.2 µs | 78.0 µs (5) | -63.9% | 78.0 µs (5) | -63.9% | pass |
| Amber core (benchmark server, no pipes) | own | P0-C16 busy memory per connection | 288.8 KiB | 347.1 KiB (5) | -16.8% | 347.1 KiB (5) | -16.8% | not the bar |
| Amber core (benchmark server, no pipes) | own | P0-C256 CPU per request | 38.0 µs | 72.5 µs (4) | -47.6% | 94.2 µs (5) | -59.7% | pass |
| Amber core (benchmark server, no pipes) | own | P0-C256 busy memory per connection | 95.5 KiB | 124.0 KiB (4) | -23.0% | 139.4 KiB (5) | -31.5% | pass |
| Amber core (benchmark server, no pipes) | own | P1-C16 CPU per request | 69.0 µs | 149.7 µs (5) | -53.9% | 149.7 µs (5) | -53.9% | pass |
| Amber core (benchmark server, no pipes) | own | P1-C16 busy memory per connection | 1379.6 KiB | 1430.4 KiB (5) | -3.6% | 1430.4 KiB (5) | -3.6% | not the bar |
| Amber core (benchmark server, no pipes) | own | P1-C256 CPU per request | 85.2 µs | 121.0 µs (4) | -29.6% | 162.5 µs (5) | -47.6% | pass |
| Amber core (benchmark server, no pipes) | own | P1-C256 busy memory per connection | 143.7 KiB | 177.8 KiB (4) | -19.2% | 140.5 KiB (5) | +2.3% | miss |
| Amber core (benchmark server, no pipes) | own | idle_1000 idle memory per connection | 61.3 KiB | 39.9 KiB (5) | +53.9% | same | same | miss |
| Amber, as generated (`amber new --tls`) | caddy | P0-C16 CPU per request | 255.7 µs | 320.1 µs (5) | -20.1% | 320.1 µs (5) | -20.1% | pass |
| Amber, as generated (`amber new --tls`) | caddy | P0-C16 busy memory per connection | 1016.9 KiB | 821.8 KiB (5) | +23.8% | 821.8 KiB (5) | +23.8% | not the bar |
| Amber, as generated (`amber new --tls`) | caddy | P0-C256 CPU per request | 457.2 µs | 524.9 µs (5) | -12.9% | 524.9 µs (5) | -12.9% | pass |
| Amber, as generated (`amber new --tls`) | caddy | P0-C256 busy memory per connection | 379.2 KiB | 250.5 KiB (5) | +51.4% | 250.5 KiB (5) | +51.4% | miss |
| Amber, as generated (`amber new --tls`) | caddy | P1-C16 CPU per request | 377.1 µs | 451.0 µs (5) | -16.4% | 451.0 µs (5) | -16.4% | pass |
| Amber, as generated (`amber new --tls`) | caddy | P1-C16 busy memory per connection | 3687.7 KiB | 1389.8 KiB (5) | +165.3% | 1389.8 KiB (5) | +165.3% | not the bar |
| Amber, as generated (`amber new --tls`) | caddy | P1-C256 CPU per request | 571.4 µs | 643.6 µs (5) | -11.2% | 643.6 µs (5) | -11.2% | pass |
| Amber, as generated (`amber new --tls`) | caddy | P1-C256 busy memory per connection | 422.7 KiB | 257.7 KiB (5) | +64.0% | 257.7 KiB (5) | +64.0% | miss |
| Amber core (benchmark server, no pipes) | caddy | P0-C16 CPU per request | 203.3 µs | 320.1 µs (5) | -36.5% | 320.1 µs (5) | -36.5% | pass |
| Amber core (benchmark server, no pipes) | caddy | P0-C16 busy memory per connection | 663.6 KiB | 821.8 KiB (5) | -19.3% | 821.8 KiB (5) | -19.3% | not the bar |
| Amber core (benchmark server, no pipes) | caddy | P0-C256 CPU per request | 387.0 µs | 524.9 µs (5) | -26.3% | 524.9 µs (5) | -26.3% | pass |
| Amber core (benchmark server, no pipes) | caddy | P0-C256 busy memory per connection | 332.0 KiB | 250.5 KiB (5) | +32.6% | 250.5 KiB (5) | +32.6% | miss |
| Amber core (benchmark server, no pipes) | caddy | P1-C16 CPU per request | 324.9 µs | 451.0 µs (5) | -27.9% | 451.0 µs (5) | -27.9% | pass |
| Amber core (benchmark server, no pipes) | caddy | P1-C16 busy memory per connection | 2579.2 KiB | 1389.8 KiB (5) | +85.6% | 1389.8 KiB (5) | +85.6% | not the bar |
| Amber core (benchmark server, no pipes) | caddy | P1-C256 CPU per request | 504.7 µs | 643.6 µs (5) | -21.6% | 643.6 µs (5) | -21.6% | pass |
| Amber core (benchmark server, no pipes) | caddy | P1-C256 busy memory per connection | 371.0 KiB | 257.7 KiB (5) | +43.9% | 257.7 KiB (5) | +43.9% | miss |

## Same droplets: Amber core's reference cells against each peer in that peer's session (CPU µs per request, own front)

Amber core (the benchmark server) ran beside every peer; the generated app ran in its own session only, where it is the peer.

| Peer (session) | Cell | Amber | Peer | Amber vs peer |
|---|---|---:|---:|---:|
| amber-generated (ac6-202612040925) | P0-C16 | 29.0 | 34.2 | -15.2% |
| amber-generated (ac6-202612040925) | P0-C256 | 37.6 | 44.9 | -16.3% |
| amber-generated (ac6-202612040925) | P1-C16 | 66.6 | 73.4 | -9.3% |
| amber-generated (ac6-202612040925) | P1-C256 | 87.1 | 91.7 | -5.0% |
| go-nethttp (ac6-202612040634) | P0-C16 | 28.2 | 44.5 | -36.7% |
| go-nethttp (ac6-202612040634) | P0-C256 | 38.1 | 50.8 | -25.1% |
| go-nethttp (ac6-202612040634) | P1-C16 | 67.6 | 66.3 | +2.0% |
| go-nethttp (ac6-202612040634) | P1-C256 | 85.1 | 74.7 | +13.9% |
| kemal (ac6-202612040740) | P0-C16 | 27.8 | 34.1 | -18.4% |
| kemal (ac6-202612040740) | P0-C256 | 38.5 | 48.0 | -19.8% |
| kemal (ac6-202612040740) | P1-C16 | 70.2 | 67.2 | +4.5% |
| kemal (ac6-202612040740) | P1-C256 | 93.0 | 79.6 | +16.9% |
| node-fastify (ac6-202612040730) | P0-C16 | 32.0 | 78.0 | -59.0% |
| node-fastify (ac6-202612040730) | P0-C256 | 39.0 | 94.2 | -58.6% |
| node-fastify (ac6-202612040730) | P1-C16 | 78.0 | 149.7 | -47.9% |
| node-fastify (ac6-202612040730) | P1-C256 | 92.0 | 162.5 | -43.4% |
| phoenix-bandit (ac6-202612040917) | P0-C16 | 27.1 | 183.1 | -85.2% |
| phoenix-bandit (ac6-202612040917) | P0-C256 | 37.0 | n/a | n/a |
| phoenix-bandit (ac6-202612040917) | P1-C16 | 65.1 | 291.1 | -77.7% |
| phoenix-bandit (ac6-202612040917) | P1-C256 | 81.1 | n/a | n/a |
| rails-puma (ac6-202612040815) | P0-C16 | 28.1 | 764.3 | -96.3% |
| rails-puma (ac6-202612040815) | P0-C256 | 38.6 | 770.1 | -95.0% |
| rails-puma (ac6-202612040815) | P1-C16 | 68.7 | 977.8 | -93.0% |
| rails-puma (ac6-202612040815) | P1-C256 | 86.8 | 1049.5 | -91.7% |

## Load-generator calibration (PLAN 11a.3c)

Per pair: the load generator's best requests per second against a 4-vCPU static responder (16 or 64 connections, plain HTTP), over the highest kept requests per second the $4 target reached on that pair. PLAN 11a.3c asks for at least 3.

| Session | Pair | Responder req/s | Target best req/s | Ratio | At least 3x |
|---|---|---:|---:|---:|---|
| `ac6-202612040626` | pair1 | 111,187 | 37,731 | 2.95 | no |
| `ac6-202612040626` | pair2 | 111,368 | 37,338 | 2.98 | no |
| `ac6-202612040626` | pair3 | 110,782 | 45,327 | 2.44 | no |
| `ac6-202612040634` | pair1 | 90,433 | 33,304 | 2.72 | no |
| `ac6-202612040634` | pair2 | 91,214 | 37,416 | 2.44 | no |
| `ac6-202612040634` | pair3 | 94,312 | 36,760 | 2.57 | no |
| `ac6-202612040730` | pair1 | 94,825 | 30,428 | 3.12 | yes |
| `ac6-202612040730` | pair2 | 105,987 | 29,786 | 3.56 | yes |
| `ac6-202612040730` | pair3 | 100,098 | 28,979 | 3.45 | yes |
| `ac6-202612040740` | pair1 | 100,385 | 35,656 | 2.82 | no |
| `ac6-202612040740` | pair2 | 109,652 | 38,703 | 2.83 | no |
| `ac6-202612040740` | pair3 | 105,540 | 32,163 | 3.28 | yes |
| `ac6-202612040815` | pair1 | 111,471 | 35,843 | 3.11 | yes |
| `ac6-202612040815` | pair2 | 103,796 | 35,701 | 2.91 | no |
| `ac6-202612040815` | pair3 | 105,027 | 31,792 | 3.30 | yes |
| `ac6-202612040917` | pair1 | 111,974 | 40,281 | 2.78 | no |
| `ac6-202612040917` | pair2 | 109,976 | 34,891 | 3.15 | yes |
| `ac6-202612040917` | pair3 | 103,981 | 37,625 | 2.76 | no |
| `ac6-202612040925` | pair1 | 102,722 | 37,305 | 2.75 | no |
| `ac6-202612040925` | pair2 | 112,346 | 33,994 | 3.30 | yes |
| `ac6-202612040925` | pair3 | 107,388 | 29,736 | 3.61 | yes |

12 of 21 pairs are under 3x.

## Sessions

| Session | Cells file | Frameworks built | Failed | Droplet cost | Cleanup verified (doctl listing empty) |
|---|---|---|---|---:|---|
| `ac6-202612040626` | AC6-amber.json | caddy |  | $1.04 | yes |
| `ac6-202612040634` | AC6-go-nethttp.json | caddy, go-nethttp |  | $1.45 | yes |
| `ac6-202612040730` | AC6-node-fastify.json | caddy, node-fastify |  | $1.50 | yes |
| `ac6-202612040740` | AC6-kemal.json | caddy, kemal |  | $1.49 | yes |
| `ac6-202612040815` | AC6-rails-puma.json | caddy, rails-puma |  | $1.52 | yes |
| `ac6-202612040917` | AC6-phoenix-bandit.json | caddy, phoenix-bandit |  | $1.55 | yes |
| `ac6-202612040925` | AC6-amber-generated.json | caddy, amber-generated |  | $1.57 | yes |

Total estimated droplet cost: $10.12.
