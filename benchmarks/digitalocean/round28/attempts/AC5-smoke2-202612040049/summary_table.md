## Session ac5smoke-202612040049

Ceiling (players held through every minute of the hold, p99 at or under the limit and no message lost): 40 by pair; median 40, lowest 40.

### Pair 1: ramp

Stopped: delivery_p99.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 40 | 10 | 0.8 | 3.7 | 12.2 | 0 | 0 | 4.2% | 7.3% | 1.4% | 0.4% | 39.4 | 157.6 | 1,064 | 19.3 | 902.8 | 225.7 | 3.0 | 191.3 | 12,690 | 295.6 | 1.5% | pass |
| 1,200 | 300 | 139.4 | 728.5 | 1,061.2 | 0 | 0 | 72.9% | 94.1% | 18.4% | 0.4% | 24.0 | 95.8 | 30,436 | 192.1 | 619.9 | 155.0 | 4.4 | 171.4 | 12,337 | 98.5 | 19.4% | **fail**: p99 728.5 ms over 50 |

### Pair 1: hold `hold-1-10games` (held)

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 40 | 10 | 0.9 | 4.9 | 16.8 | 0 | 0 | 5.4% | 9.6% | 1.4% | 1.7% | 50.9 | 203.5 | 1,063 | 18.7 | 902.4 | 225.6 | 0.1 | 183.5 | 12,698 | 294.3 | 2.6% | pass |
| 40 | 10 | 0.8 | 4.4 | 9.9 | 0 | 0 | 4.4% | 7.6% | 1.5% | 0.4% | 41.1 | 164.8 | 1,066 | 18.9 | 918.8 | 229.7 | -0.1 | 164.2 | 12,749 | 295.7 | 2.1% | pass |

Wire, target interface over the whole hold: 3,765 B/player/s in, 12,411 B/player/s out.

