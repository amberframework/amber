## Session AC5-smoke-202612040025

Ceiling (players held 10 minutes with p99 at or under the limit and no message lost): 100 by pair; median 100, lowest 100.

### Pair 1: ramp

Stopped: steps ran out.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs/msg | Machine CPU µs/msg | Msgs/s in + out | Relay RSS MiB | KiB/room | KiB/player | Kernel TCP KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Passed |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 40 | 10 | 0.8 | 3.6 | 10.5 | 0 | 4.2% | 12.3% | 1.4% | 0.4% | 39.29 | 113.7 | 1,063 | 19.2 | 903.6 | 225.9 | 0.0 | 12,685 | 297.3 | 2.5% | yes |
| 100 | 25 | 0.8 | 5.1 | 11.4 | 0 | 8.3% | 18.2% | 2.3% | 0.6% | 31.36 | 67.47 | 2,660 | 30.1 | 811.0 | 202.8 | 0.0 | 12,725 | 279.8 | 3.9% | yes |

### Pair 1: hold `hold-1-25games` (held)

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs/msg | Machine CPU µs/msg | Msgs/s in + out | Relay RSS MiB | KiB/room | KiB/player | Kernel TCP KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Passed |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 100 | 25 | 0.8 | 4.1 | 11.6 | 0 | 8.6% | 21.5% | 3.3% | 0.2% | 32.38 | 79.7 | 2,661 | 29.9 | 809.4 | 202.4 | 0.0 | 12,736 | 270.8 | 4.2% | yes |
| 100 | 25 | 0.8 | 4.2 | 13.4 | 0 | 8.3% | 18.6% | 3.1% | 0.3% | 31.05 | 69.38 | 2,661 | 30.3 | 826.4 | 206.6 | 0.0 | 12,750 | 285.0 | 3.8% | yes |

Wire, target interface over the whole hold: 3,823 B/player/s in, 12,556 B/player/s out.

