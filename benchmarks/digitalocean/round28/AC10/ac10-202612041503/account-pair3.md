| Bytes per idle connection | plain (at 1000) | tls_before (at 1000) | tls_after (at 1000) | tls_before - plain | tls_after - plain |
|---|---:|---:|---:|---:|---:|
| fiber stacks (resident): main | 4 | 0 | 0 | -4 | -4 |
| fiber stacks (resident): unnamed | 10,256 | 40,354 | 12,747 | 30,097 | 2,490 |
| fiber stacks (resident): pooled | -25 | -41 | 0 | -16 | 25 |
| collector heap: other typed objects | 3 | 170 | 150 | 167 | 147 |
| collector heap: socket objects | 315 | 315 | 315 | 0 | 0 |
| collector heap: fibers, channels, timers | 176 | 323 | 194 | 146 | 18 |
| collector heap: HTTP server objects | 688 | 910 | 909 | 222 | 221 |
| collector heap: untyped blocks up to 16 KiB (byte buffers, array storage, closures) | 909 | 5,914 | 5,608 | 5,005 | 4,699 |
| collector heap: untyped blocks over 16 KiB other than IO buffers | 211 | 213 | 147 | 1 | -64 |
| IO::Buffered buffers (sockets, responses): resident pages | 13,513 | 5,349 | 5,333 | -8,163 | -8,180 |
| glibc malloc (in use) | 3 | 0 | 0 | -3 | -3 |
| remainder: collector pages resident without reachable objects (freed garbage), less untouched pages of other blocks | 18,535 | 12,352 | 13,266 | -6,183 | -5,269 |
| collector heap: Beryl objects | 0 | 1,010 | 1,152 | 1,010 | 1,152 |
| **process anonymous memory (sum of the rows)** | **44,589** | **66,867** | **39,821** | **22,278** | **-4,768** |
