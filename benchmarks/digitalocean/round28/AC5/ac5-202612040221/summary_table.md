## Session ac5-202612040221

Ceiling (players held through every minute of the hold, p99 at or under the limit and no message lost): 300, 300, 500 by pair; median 300, lowest 300.

### Pair 1: ramp

Stopped: g1: delivery_p99.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 100 | 25 | 1.0 | 6.5 | 28.2 | 0 | 0 | 9.3% | 14.3% | 3.2% | 0.3% | 35.1 | 140.5 | 2,662 | 30.5 | 816.8 | 204.2 | 3.4 | 82.5 | 12,820 | 283.5 | 8.6% | pass |
| 200 | 50 | 1.6 | 12.3 | 169.4 | 0 | 0 | 17.2% | 25.9% | 5.3% | 0.8% | 32.4 | 129.7 | 5,322 | 43.2 | 668.4 | 167.1 | 3.5 | 109.2 | 12,853 | 270.0 | 14.1% | pass |
| 300 | 75 | 2.2 | 21.3 | 64.2 | 0 | 0 | 24.8% | 35.8% | 6.9% | 0.7% | 31.2 | 124.8 | 7,972 | 57.5 | 640.7 | 160.2 | 3.8 | 124.0 | 12,849 | 255.4 | 20.5% | pass |
| 400 | 100 | 3.2 | 25.0 | 188.6 | 0 | 0 | 30.7% | 43.8% | 8.2% | 0.4% | 28.9 | 115.8 | 10,603 | 74.4 | 653.5 | 163.4 | 4.0 | 168.7 | 12,828 | 225.4 | 25.0% | pass |

### Pair 1: hold `hold-1-100games` (failed)

Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 400 | 100 | 3.0 | 72.6 | 264.3 | 0 | 0 | 34.8% | 49.4% | 9.0% | 2.4% | 32.8 | 131.2 | 10,625 | 73.9 | 653.2 | 163.3 | 3.2 | 173.3 | 12,799 | 236.4 | 23.7% | **fail**: p99 72.6 ms over 50 |

Wire, target interface over the whole hold: 3,793 B/player/s in, 12,507 B/player/s out.

### Pair 1: hold `hold-2-75games` (held)

Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 300 | 75 | 2.1 | 19.5 | 171.2 | 0 | 0 | 27.6% | 40.4% | 9.0% | 0.8% | 34.6 | 138.7 | 7,973 | 57.2 | 641.4 | 160.4 | 2.8 | 159.2 | 12,802 | 254.5 | 20.1% | pass |
| 300 | 75 | 2.0 | 30.9 | 170.0 | 0 | 0 | 26.5% | 37.3% | 6.4% | 0.8% | 33.2 | 133.1 | 7,972 | 57.2 | 641.4 | 160.4 | 2.8 | 159.3 | 12,815 | 254.4 | 19.5% | pass |
| 300 | 75 | 2.2 | 17.8 | 167.9 | 0 | 0 | 25.6% | 37.0% | 8.2% | 0.4% | 32.1 | 128.7 | 7,975 | 57.2 | 641.7 | 160.4 | 2.8 | 160.1 | 12,844 | 255.1 | 18.9% | pass |
| 300 | 75 | 2.3 | 24.1 | 175.6 | 0 | 0 | 26.2% | 37.8% | 6.9% | 0.7% | 32.9 | 131.6 | 7,971 | 57.2 | 641.7 | 160.4 | 2.8 | 159.5 | 12,855 | 254.5 | 18.7% | pass |
| 300 | 75 | 2.3 | 23.8 | 66.9 | 0 | 0 | 26.9% | 38.8% | 6.6% | 1.2% | 33.7 | 135.1 | 7,974 | 57.2 | 641.7 | 160.4 | 2.8 | 159.9 | 12,871 | 254.4 | 20.3% | pass |
| 300 | 75 | 2.3 | 23.1 | 67.0 | 0 | 0 | 26.1% | 38.0% | 8.2% | 0.6% | 32.7 | 131.1 | 7,971 | 57.2 | 641.7 | 160.4 | 2.8 | 159.9 | 12,864 | 254.7 | 20.4% | pass |
| 300 | 75 | 2.3 | 24.6 | 176.2 | 0 | 0 | 26.2% | 37.8% | 6.7% | 0.5% | 32.8 | 131.5 | 7,971 | 57.2 | 641.7 | 160.4 | 2.8 | 159.7 | 12,866 | 254.3 | 19.9% | pass |
| 300 | 75 | 2.1 | 19.6 | 170.0 | 0 | 0 | 26.2% | 38.1% | 7.9% | 0.7% | 32.8 | 131.4 | 7,972 | 57.2 | 641.7 | 160.4 | 2.8 | 159.6 | 12,864 | 254.8 | 19.6% | pass |
| 300 | 75 | 2.3 | 20.6 | 59.5 | 0 | 0 | 26.8% | 38.7% | 6.6% | 0.8% | 33.6 | 134.6 | 7,970 | 57.1 | 640.5 | 160.1 | 2.8 | 159.7 | 12,857 | 254.4 | 20.1% | pass |
| 300 | 75 | 2.2 | 24.4 | 89.1 | 0 | 0 | 27.8% | 41.1% | 8.3% | 1.6% | 34.9 | 139.9 | 7,972 | 57.1 | 640.4 | 160.1 | 2.8 | 159.6 | 12,861 | 254.6 | 19.4% | pass |

Wire, target interface over the whole hold: 3,827 B/player/s in, 12,746 B/player/s out.

### Pair 2: ramp

Stopped: g0: delivery_p99.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 100 | 25 | 1.1 | 8.8 | 68.8 | 0 | 0 | 10.4% | 17.9% | 4.0% | 1.2% | 39.0 | 156.2 | 2,661 | 30.7 | 823.5 | 205.9 | 3.6 | 44.8 | 12,826 | 284.0 | 8.5% | pass |
| 200 | 50 | 1.9 | 17.4 | 76.0 | 0 | 0 | 19.7% | 31.8% | 5.5% | 2.8% | 37.0 | 148.3 | 5,319 | 43.3 | 670.7 | 167.7 | 3.4 | 93.9 | 12,833 | 270.3 | 14.7% | pass |
| 300 | 75 | 3.4 | 23.0 | 69.3 | 0 | 0 | 28.8% | 43.7% | 8.2% | 2.4% | 36.1 | 144.6 | 7,970 | 57.6 | 641.8 | 160.4 | 3.8 | 115.2 | 12,842 | 254.3 | 20.7% | pass |
| 400 | 100 | 5.4 | 38.2 | 83.7 | 0 | 0 | 35.8% | 52.5% | 8.9% | 2.5% | 33.8 | 135.3 | 10,612 | 74.5 | 654.4 | 163.6 | 4.1 | 132.2 | 12,829 | 237.2 | 23.7% | pass |
| 500 | 125 | 7.0 | 76.0 | 179.2 | 0 | 0 | 42.7% | 61.4% | 11.5% | 2.2% | 32.2 | 129.0 | 13,254 | 94.1 | 684.3 | 171.1 | 4.1 | 148.2 | 12,828 | 215.4 | 26.0% | **fail**: p99 76.0 ms over 50 |

### Pair 2: hold `hold-1-100games` (failed)

Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 400 | 100 | 4.8 | 41.5 | 92.8 | 0 | 0 | 37.3% | 54.5% | 9.7% | 3.5% | 35.1 | 140.7 | 10,618 | 74.2 | 657.1 | 164.3 | 3.3 | 174.9 | 12,787 | 236.1 | 21.9% | pass |
| 400 | 100 | 5.3 | 40.0 | 87.7 | 0 | 0 | 36.0% | 52.9% | 9.5% | 2.8% | 33.9 | 135.8 | 10,619 | 74.2 | 657.2 | 164.3 | 3.3 | 176.1 | 12,809 | 235.6 | 21.9% | pass |
| 400 | 100 | 5.1 | 36.3 | 84.3 | 0 | 0 | 34.3% | 49.9% | 8.2% | 1.4% | 32.3 | 129.4 | 10,625 | 74.1 | 656.2 | 164.0 | 3.3 | 175.8 | 12,845 | 236.3 | 21.3% | pass |
| 400 | 100 | 5.5 | 44.3 | 208.9 | 0 | 0 | 34.7% | 50.6% | 8.4% | 1.3% | 32.7 | 131.0 | 10,614 | 74.1 | 656.3 | 164.1 | 3.3 | 174.5 | 12,849 | 236.0 | 21.9% | pass |
| 400 | 100 | 7.1 | 49.3 | 190.1 | 0 | 0 | 34.2% | 50.3% | 8.2% | 1.6% | 32.2 | 129.0 | 10,602 | 74.2 | 657.2 | 164.3 | 3.3 | 175.3 | 12,828 | 236.2 | 23.8% | pass |

Wire, target interface over the whole hold: 3,805 B/player/s in, 12,711 B/player/s out.

### Pair 2: hold `hold-2-75games` (held)

Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 300 | 75 | 6.2 | 35.8 | 176.5 | 0 | 0 | 27.1% | 42.0% | 7.5% | 3.2% | 34.0 | 136.3 | 7,959 | 56.8 | 638.7 | 159.7 | 2.7 | 164.3 | 12,790 | 254.6 | 22.0% | pass |
| 300 | 75 | 5.9 | 33.5 | 174.7 | 0 | 0 | 27.8% | 42.7% | 6.9% | 3.0% | 34.9 | 139.6 | 7,962 | 56.8 | 638.7 | 159.7 | 2.7 | 164.2 | 12,814 | 254.8 | 22.3% | pass |
| 300 | 75 | 6.5 | 37.9 | 88.2 | 0 | 0 | 26.5% | 40.5% | 6.8% | 2.0% | 33.2 | 133.2 | 7,957 | 56.8 | 638.7 | 159.7 | 2.7 | 163.4 | 12,827 | 254.5 | 23.3% | pass |
| 300 | 75 | 6.3 | 36.1 | 179.0 | 0 | 0 | 26.2% | 40.3% | 7.0% | 1.7% | 32.9 | 132.0 | 7,954 | 56.8 | 637.3 | 159.3 | 2.7 | 164.1 | 12,840 | 252.9 | 23.1% | pass |
| 300 | 75 | 5.9 | 35.3 | 191.1 | 0 | 0 | 27.3% | 41.9% | 6.9% | 2.8% | 34.3 | 137.4 | 7,964 | 56.7 | 637.2 | 159.3 | 2.7 | 164.2 | 12,857 | 254.7 | 22.0% | pass |
| 300 | 75 | 5.0 | 31.6 | 181.1 | 0 | 0 | 27.9% | 42.8% | 7.5% | 2.7% | 35.0 | 140.4 | 7,962 | 56.7 | 637.2 | 159.3 | 2.7 | 163.5 | 12,847 | 254.8 | 20.7% | pass |
| 300 | 75 | 5.3 | 27.9 | 182.2 | 0 | 0 | 25.9% | 39.5% | 6.7% | 1.0% | 32.5 | 130.2 | 7,966 | 56.8 | 637.4 | 159.4 | 2.6 | 164.3 | 12,853 | 254.7 | 20.7% | pass |
| 300 | 75 | 5.4 | 29.9 | 180.2 | 0 | 0 | 26.8% | 40.6% | 7.0% | 1.7% | 33.7 | 135.0 | 7,962 | 56.7 | 637.3 | 159.3 | 2.6 | 163.4 | 12,852 | 254.8 | 22.1% | pass |
| 300 | 75 | 5.5 | 31.5 | 95.8 | 0 | 0 | 25.7% | 39.4% | 6.6% | 1.3% | 32.2 | 129.1 | 7,967 | 56.8 | 638.4 | 159.6 | 2.7 | 164.3 | 12,860 | 253.8 | 21.1% | pass |
| 300 | 75 | 5.7 | 33.6 | 175.7 | 0 | 0 | 27.1% | 41.3% | 6.7% | 2.2% | 34.1 | 136.5 | 7,961 | 56.8 | 638.7 | 159.7 | 2.7 | 164.4 | 12,857 | 253.8 | 21.5% | pass |

Wire, target interface over the whole hold: 3,792 B/player/s in, 12,759 B/player/s out.

### Pair 3: ramp

Stopped: g2: delivery_p99.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 100 | 25 | 1.0 | 7.1 | 22.6 | 0 | 0 | 6.1% | 10.1% | 1.8% | 0.0% | 23.0 | 91.9 | 2,662 | 30.8 | 824.2 | 206.0 | 3.3 | 85.6 | 12,822 | 283.5 | 7.8% | pass |
| 200 | 50 | 1.4 | 10.7 | 31.1 | 0 | 0 | 11.7% | 18.4% | 3.1% | 0.0% | 21.9 | 87.7 | 5,319 | 43.4 | 671.1 | 167.8 | 3.4 | 112.6 | 12,845 | 270.2 | 14.3% | pass |
| 300 | 75 | 2.4 | 18.4 | 54.8 | 0 | 0 | 16.9% | 25.1% | 4.3% | 0.0% | 21.2 | 84.8 | 7,969 | 57.7 | 642.5 | 160.6 | 3.7 | 128.6 | 12,849 | 254.7 | 19.4% | pass |
| 400 | 100 | 3.7 | 30.0 | 75.6 | 0 | 0 | 22.0% | 32.4% | 5.3% | 0.0% | 20.8 | 83.1 | 10,617 | 74.7 | 655.4 | 163.8 | 4.0 | 143.6 | 12,845 | 236.2 | 23.0% | pass |
| 500 | 125 | 5.2 | 38.6 | 177.8 | 0 | 0 | 26.9% | 39.9% | 6.9% | 0.0% | 20.3 | 81.4 | 13,234 | 94.2 | 684.3 | 171.1 | 4.1 | 157.4 | 12,808 | 214.9 | 24.9% | pass |
| 600 | 150 | 7.2 | 50.4 | 176.7 | 0 | 0 | 32.7% | 47.3% | 7.8% | 0.0% | 20.7 | 82.9 | 15,825 | 101.8 | 622.1 | 155.5 | 4.3 | 145.1 | 12,780 | 206.7 | 26.5% | **fail**: p99 50.4 ms over 50 |

### Pair 3: hold `hold-1-125games` (held)

Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 500 | 125 | 5.2 | 29.2 | 78.2 | 0 | 0 | 27.3% | 40.3% | 6.8% | 0.0% | 20.6 | 82.4 | 13,254 | 93.6 | 685.9 | 171.5 | 3.4 | 176.9 | 12,780 | 215.7 | 25.4% | pass |
| 500 | 125 | 4.7 | 26.1 | 84.3 | 0 | 0 | 27.3% | 40.7% | 6.7% | 0.0% | 20.6 | 82.3 | 13,265 | 93.6 | 685.9 | 171.5 | 3.3 | 178.5 | 12,817 | 215.9 | 24.2% | pass |
| 500 | 125 | 5.3 | 28.2 | 190.9 | 0 | 0 | 27.2% | 40.8% | 7.2% | 0.0% | 20.6 | 82.3 | 13,244 | 93.5 | 684.4 | 171.1 | 3.3 | 178.6 | 12,822 | 215.1 | 24.9% | pass |
| 500 | 125 | 7.4 | 36.6 | 199.5 | 0 | 0 | 26.7% | 40.2% | 7.7% | 0.0% | 20.2 | 81.0 | 13,229 | 93.5 | 684.4 | 171.1 | 3.4 | 177.4 | 12,822 | 215.2 | 28.5% | pass |
| 500 | 125 | 8.4 | 38.4 | 190.6 | 0 | 0 | 26.5% | 39.8% | 6.9% | 0.0% | 20.0 | 80.1 | 13,228 | 93.5 | 684.4 | 171.1 | 3.4 | 176.8 | 12,820 | 214.9 | 28.3% | pass |
| 500 | 125 | 8.2 | 42.5 | 185.2 | 0 | 0 | 26.7% | 39.8% | 6.4% | 0.0% | 20.2 | 80.9 | 13,230 | 93.5 | 684.6 | 171.2 | 3.4 | 176.7 | 12,825 | 215.2 | 28.3% | pass |
| 500 | 125 | 8.6 | 42.4 | 188.3 | 0 | 0 | 26.7% | 39.7% | 6.3% | 0.0% | 20.2 | 80.8 | 13,213 | 93.5 | 684.6 | 171.2 | 3.4 | 176.8 | 12,813 | 215.4 | 29.3% | pass |
| 500 | 125 | 9.1 | 40.5 | 200.2 | 0 | 0 | 26.4% | 39.8% | 7.0% | 0.0% | 20.0 | 80.1 | 13,203 | 93.5 | 684.4 | 171.1 | 3.4 | 176.6 | 12,814 | 215.6 | 30.3% | pass |
| 500 | 125 | 9.4 | 42.0 | 217.2 | 0 | 0 | 26.4% | 38.9% | 6.2% | 0.0% | 20.0 | 80.1 | 13,197 | 93.5 | 684.4 | 171.1 | 3.4 | 176.7 | 12,805 | 215.3 | 29.9% | pass |
| 500 | 125 | 9.1 | 45.4 | 191.3 | 0 | 0 | 26.6% | 39.8% | 6.6% | 0.0% | 20.1 | 80.7 | 13,202 | 93.5 | 684.4 | 171.1 | 3.4 | 176.7 | 12,807 | 215.0 | 29.7% | pass |

Wire, target interface over the whole hold: 3,832 B/player/s in, 12,792 B/player/s out.

