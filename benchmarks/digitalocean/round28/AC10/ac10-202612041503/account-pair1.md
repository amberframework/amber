| Bytes per idle connection | plain (at 1000) | tls_before (at 1000) | tls_after (at 1000) | tls_before - plain | tls_after - plain |
|---|---:|---:|---:|---:|---:|
| fiber stacks (resident): unnamed | 10,260 | 40,378 | 12,747 | 30,118 | 2,486 |
| fiber stacks (resident): pooled | -25 | -29 | 12 | -4 | 37 |
| collector heap: other typed objects | 3 | 173 | 147 | 170 | 144 |
| collector heap: socket objects | 315 | 315 | 315 | 0 | 0 |
| collector heap: fibers, channels, timers | 176 | 326 | 193 | 150 | 17 |
| collector heap: HTTP server objects | 688 | 909 | 910 | 221 | 222 |
| collector heap: untyped blocks up to 16 KiB (byte buffers, array storage, closures) | 883 | 5,935 | 5,583 | 5,052 | 4,700 |
| collector heap: untyped blocks over 16 KiB other than IO buffers | 179 | 114 | 180 | -64 | 1 |
| IO::Buffered buffers (sockets, responses): resident pages | 13,513 | 5,485 | 5,353 | -8,028 | -8,159 |
| remainder: collector pages resident without reachable objects (freed garbage), less untouched pages of other blocks | 18,471 | 12,434 | 13,390 | -6,036 | -5,080 |
| collector heap: Beryl objects | 0 | 1,011 | 1,139 | 1,011 | 1,139 |
| **process anonymous memory (sum of the rows)** | **44,462** | **67,052** | **39,969** | **22,589** | **-4,493** |
