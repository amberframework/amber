### Players held for 10 minutes, per pair

| Pair | Order | after-h1 held | after-h2 held | before held | after-h1 transport proven | after-h2 transport proven | before transport proven |
|---|---|---:|---:|---:|---|---|---|
| ac11-202612050815/pair1 | before then after-h1 then after-h2 | 900 | none | 500 | yes | **no** | yes |
| ac11-202612050815/pair2 | after-h1 then after-h2 then before | 900 | none | 600 | yes | yes | yes |
| ac11-202612050815/pair3 | after-h2 then before then after-h1 | 600 | 600 | 600 | yes | yes | yes |

### Per transport (held minutes of passed holds)

| Figure | after-h1 | after-h2 | before |
|---|---:|---:|---:|
| Pairs measured | 3 | 3 | 3 |
| Players held, lowest pair | 600 | 0 | 500 |
| Players held, median | 900 | 0 | 600 |
| Players held, best pair | 900 | 600 | 600 |
| Median when run first | 900 | 600 | 500 |
| Median when run second | 900 | 0 | 600 |
| Relay CPU µs per message handled | 17.99 | 21.83 | 22.32 |
| Relay KiB per player (RSS growth) | 130.8 | 349.4 | 183.2 |
| Machine KiB per player (MemAvailable drop) | 141.4 | 371.2 | 190.6 |
| GC collections per minute | 4.0 | 5.0 | 33.9 |
| GC pause p99 ms (median minute) | 33.85 | 64.33 | 55.93 |
| GC pause p99 ms (worst minute) | 51.78 | 75.48 | 68.59 |
| GC pause max ms | 51.78 | 75.48 | 68.59 |
| Wire bytes per player per second | 16660 | 16903 | 16670 |
| Payload bytes per player per second | 12868 | 12869 | 12874 |
| Delivery p99 ms (worst held minute) | 47.1 | 25.9 | 33.7 |
| Held minutes | 30.1 | 10.0 | 30.1 |
| Load generator busy (max) | 0.321 | 0.141 | 0.172 |

A measured pair whose holds all failed counts as 0 players; an unavailable transport is not counted. Transport proven: every phase's ALPN probe and every generator process's report agree with the cell's transport.

Cost: ac11-202612050815 $0.6523; total $0.6523.
