| Bytes per idle connection | plain (at 1000) | tls_before (at 1000) | tls_after (at 1000) | tls_before - plain | tls_after - plain |
|---|---:|---:|---:|---:|---:|
| fiber stacks (resident): unnamed | 10,473 | 40,321 | 12,878 | 29,848 | 2,404 |
| fiber stacks (resident): pooled | -25 | -29 | -4 | -4 | 20 |
| collector heap: other typed objects | 3 | 179 | 151 | 177 | 148 |
| collector heap: socket objects | 315 | 315 | 315 | 0 | 0 |
| collector heap: HTTP server objects | 687 | 910 | 910 | 223 | 223 |
| collector heap: fibers, channels, timers | 176 | 340 | 193 | 164 | 18 |
| collector heap: untyped blocks up to 16 KiB (byte buffers, array storage, closures) | 888 | 5,944 | 5,596 | 5,055 | 4,707 |
| collector heap: untyped blocks over 16 KiB other than IO buffers | 179 | 213 | 180 | 34 | 1 |
| IO::Buffered buffers (sockets, responses): resident pages | 13,509 | 5,325 | 5,231 | -8,184 | -8,278 |
| remainder: collector pages resident without reachable objects (freed garbage), less untouched pages of other blocks | 18,470 | 12,556 | 13,420 | -5,914 | -5,050 |
| collector heap: Beryl objects | 0 | 1,011 | 1,148 | 1,011 | 1,148 |
| **process anonymous memory (sum of the rows)** | **44,675** | **67,084** | **40,018** | **22,409** | **-4,657** |
