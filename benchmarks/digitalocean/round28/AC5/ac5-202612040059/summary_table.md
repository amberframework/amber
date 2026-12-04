## Session ac5-202612040059

Ceiling (players held through every minute of the hold, p99 at or under the limit and no message lost): 300, 300, 200 by pair; median 300, lowest 200.

### Pair 1: ramp

Stopped: delivery_p99.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 100 | 25 | 0.7 | 5.4 | 21.4 | 0 | 0 | 7.9% | 13.4% | 2.8% | 0.1% | 29.6 | 118.5 | 2,661 | 30.6 | 821.0 | 205.2 | 3.2 | -81.8 | 12,740 | 283.7 | 4.4% | pass |
| 200 | 50 | 1.5 | 10.6 | 92.1 | 0 | 0 | 13.9% | 21.1% | 3.1% | 0.1% | 26.1 | 104.5 | 5,315 | 43.3 | 671.5 | 167.9 | 3.3 | 29.3 | 12,754 | 269.7 | 5.6% | pass |
| 300 | 75 | 3.4 | 39.0 | 72.1 | 0 | 0 | 20.6% | 30.4% | 5.3% | 0.1% | 25.8 | 103.5 | 7,961 | 57.7 | 643.4 | 160.8 | 3.7 | 73.8 | 12,746 | 254.1 | 7.2% | pass |
| 400 | 100 | 7.1 | 59.0 | 97.4 | 0 | 0 | 26.0% | 37.7% | 6.3% | 0.1% | 24.6 | 98.7 | 10,561 | 74.6 | 656.4 | 164.1 | 4.0 | 109.1 | 12,706 | 233.7 | 8.5% | **fail**: p99 59.0 ms over 50 |

### Pair 1: hold `hold-1-75games` (held)

Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 300 | 75 | 6.1 | 49.2 | 85.1 | 0 | 0 | 20.0% | 29.8% | 5.1% | 0.1% | 25.2 | 100.8 | 7,966 | 57.3 | 644.2 | 161.1 | 2.6 | 158.1 | 12,710 | 253.6 | 7.2% | pass |
| 300 | 75 | 3.6 | 22.8 | 109.2 | 0 | 0 | 19.9% | 30.1% | 5.4% | 0.1% | 25.0 | 100.3 | 7,965 | 57.3 | 644.2 | 161.1 | 2.6 | 160.8 | 12,728 | 253.7 | 8.4% | pass |
| 300 | 75 | 3.5 | 25.4 | 177.8 | 0 | 0 | 20.0% | 29.6% | 5.0% | 0.1% | 25.1 | 100.4 | 7,977 | 57.3 | 644.2 | 161.1 | 2.6 | 160.2 | 12,783 | 253.6 | 6.6% | pass |
| 300 | 75 | 3.2 | 24.1 | 176.1 | 0 | 0 | 20.3% | 30.2% | 5.0% | 0.1% | 25.5 | 102.0 | 7,960 | 57.2 | 642.7 | 160.7 | 2.6 | 158.3 | 12,764 | 254.5 | 8.0% | pass |
| 300 | 75 | 3.4 | 31.2 | 131.0 | 0 | 0 | 20.5% | 30.6% | 5.6% | 0.1% | 25.8 | 103.1 | 7,976 | 57.2 | 642.8 | 160.7 | 2.6 | 160.0 | 12,782 | 253.5 | 7.2% | pass |
| 300 | 75 | 4.7 | 40.0 | 159.5 | 0 | 0 | 20.4% | 29.9% | 4.9% | 0.1% | 25.7 | 102.9 | 7,958 | 57.3 | 644.2 | 161.1 | 2.6 | 161.5 | 12,784 | 253.3 | 6.9% | pass |
| 300 | 75 | 4.3 | 28.5 | 171.3 | 0 | 0 | 20.4% | 30.4% | 5.1% | 0.1% | 25.7 | 102.7 | 7,968 | 57.3 | 644.2 | 161.1 | 2.6 | 159.1 | 12,779 | 253.7 | 7.2% | pass |
| 300 | 75 | 4.2 | 26.4 | 124.1 | 0 | 0 | 20.2% | 30.1% | 5.1% | 0.1% | 25.4 | 101.7 | 7,961 | 57.3 | 644.2 | 161.1 | 2.6 | 159.4 | 12,779 | 253.6 | 7.8% | pass |
| 300 | 75 | 4.4 | 34.4 | 155.2 | 0 | 0 | 20.3% | 29.8% | 5.0% | 0.1% | 25.5 | 102.0 | 7,966 | 57.3 | 643.3 | 160.8 | 2.6 | 160.2 | 12,780 | 253.7 | 6.4% | pass |
| 300 | 75 | 4.2 | 26.2 | 152.5 | 0 | 0 | 20.4% | 30.4% | 5.1% | 0.1% | 25.6 | 102.4 | 7,967 | 57.3 | 644.2 | 161.1 | 2.6 | 160.4 | 12,791 | 253.8 | 7.3% | pass |

Wire, target interface over the whole hold: 3,867 B/player/s in, 12,594 B/player/s out.

### Pair 2: ramp

Stopped: delivery_p99.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 100 | 25 | 0.7 | 1.8 | 7.6 | 0 | 0 | 6.5% | 10.3% | 1.7% | 0.0% | 24.3 | 97.2 | 2,663 | 30.7 | 822.6 | 205.6 | 2.7 | 5.0 | 12,744 | 283.9 | 2.1% | pass |
| 200 | 50 | 1.2 | 6.1 | 33.2 | 0 | 0 | 12.3% | 17.7% | 2.9% | 0.0% | 23.1 | 92.6 | 5,325 | 43.4 | 671.7 | 167.9 | 2.8 | 70.9 | 12,767 | 270.1 | 3.1% | pass |
| 300 | 75 | 3.4 | 19.6 | 54.5 | 0 | 0 | 18.3% | 25.5% | 4.2% | 0.0% | 23.0 | 91.9 | 7,989 | 57.7 | 643.4 | 160.9 | 3.2 | 100.9 | 12,786 | 254.2 | 4.2% | pass |
| 400 | 100 | 5.9 | 45.5 | 90.3 | 0 | 0 | 23.7% | 32.7% | 6.0% | 0.0% | 22.3 | 89.2 | 10,641 | 74.5 | 654.8 | 163.7 | 3.6 | 121.2 | 12,785 | 236.1 | 5.9% | pass |
| 500 | 125 | 10.9 | 69.9 | 113.5 | 0 | 0 | 28.8% | 39.6% | 6.5% | 0.0% | 21.6 | 86.6 | 13,296 | 94.2 | 684.5 | 171.1 | 3.7 | 140.4 | 12,778 | 215.3 | 6.5% | **fail**: p99 69.9 ms over 50 |

### Pair 2: hold `hold-1-100games` (failed)

Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 400 | 100 | 4.2 | 39.1 | 72.1 | 0 | 0 | 24.4% | 33.6% | 5.8% | 0.0% | 22.9 | 91.9 | 10,645 | 74.3 | 656.5 | 164.1 | 2.9 | 173.7 | 12,731 | 235.8 | 5.3% | pass |
| 400 | 100 | 7.9 | 59.5 | 89.9 | 0 | 0 | 23.3% | 32.0% | 5.1% | 0.0% | 21.9 | 87.9 | 10,634 | 74.3 | 656.5 | 164.1 | 2.9 | 175.2 | 12,755 | 235.7 | 5.0% | **fail**: p99 59.5 ms over 50 |

Wire, target interface over the whole hold: 3,970 B/player/s in, 12,445 B/player/s out.

### Pair 2: hold `hold-2-75games` (held)

Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 300 | 75 | 2.5 | 13.8 | 48.6 | 0 | 0 | 18.2% | 25.3% | 4.5% | 0.0% | 22.8 | 91.2 | 7,985 | 57.3 | 643.1 | 160.8 | 2.2 | 172.7 | 12,742 | 254.5 | 4.2% | pass |
| 300 | 75 | 2.7 | 14.6 | 44.1 | 0 | 0 | 18.2% | 25.0% | 4.0% | 0.0% | 22.7 | 91.0 | 7,986 | 57.3 | 643.1 | 160.8 | 2.2 | 173.7 | 12,752 | 254.4 | 4.2% | pass |
| 300 | 75 | 3.8 | 28.4 | 59.7 | 0 | 0 | 18.2% | 25.3% | 4.3% | 0.0% | 22.8 | 91.2 | 7,990 | 57.2 | 641.8 | 160.5 | 2.2 | 173.9 | 12,783 | 252.8 | 4.1% | pass |
| 300 | 75 | 4.8 | 24.3 | 59.7 | 0 | 0 | 17.8% | 24.4% | 3.9% | 0.0% | 22.3 | 89.4 | 7,984 | 57.2 | 641.7 | 160.4 | 2.2 | 173.7 | 12,794 | 254.4 | 4.1% | pass |
| 300 | 75 | 6.6 | 31.9 | 70.7 | 0 | 0 | 17.5% | 24.2% | 3.8% | 0.0% | 21.9 | 87.6 | 7,977 | 57.2 | 641.9 | 160.5 | 2.2 | 173.9 | 12,795 | 254.2 | 4.0% | pass |
| 300 | 75 | 7.8 | 32.3 | 97.3 | 0 | 0 | 17.5% | 24.1% | 4.0% | 0.0% | 21.8 | 87.5 | 7,993 | 57.3 | 642.2 | 160.6 | 2.2 | 173.9 | 12,809 | 254.2 | 4.1% | pass |
| 300 | 75 | 8.6 | 37.3 | 91.0 | 0 | 0 | 17.7% | 24.3% | 4.0% | 0.0% | 22.1 | 88.6 | 7,986 | 57.2 | 641.5 | 160.4 | 2.2 | 173.8 | 12,787 | 254.5 | 4.1% | pass |
| 300 | 75 | 8.6 | 35.6 | 77.9 | 0 | 0 | 17.6% | 24.2% | 3.9% | 0.0% | 22.0 | 88.1 | 7,992 | 57.2 | 642.0 | 160.5 | 2.2 | 173.5 | 12,800 | 254.6 | 3.9% | pass |
| 300 | 75 | 10.6 | 38.3 | 186.0 | 0 | 0 | 17.3% | 24.1% | 3.8% | 0.0% | 21.7 | 86.8 | 7,990 | 57.2 | 642.1 | 160.5 | 2.2 | 173.6 | 12,805 | 254.4 | 4.0% | pass |
| 300 | 75 | 11.2 | 47.6 | 78.0 | 0 | 0 | 17.3% | 23.7% | 3.9% | 0.0% | 21.6 | 86.4 | 7,994 | 57.3 | 643.1 | 160.8 | 2.2 | 175.3 | 12,820 | 253.9 | 4.0% | pass |

Wire, target interface over the whole hold: 4,051 B/player/s in, 12,626 B/player/s out.

### Pair 3: ramp

Stopped: delivery_p99.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 100 | 25 | 0.7 | 2.0 | 14.8 | 0 | 0 | 7.8% | 12.6% | 2.2% | 0.0% | 29.4 | 117.8 | 2,664 | 30.8 | 823.8 | 206.0 | 3.0 | -37.2 | 12,747 | 274.4 | 2.1% | pass |
| 200 | 50 | 2.0 | 10.9 | 39.3 | 0 | 0 | 14.0% | 20.6% | 3.2% | 0.0% | 26.4 | 105.6 | 5,325 | 43.5 | 672.8 | 168.2 | 3.0 | 55.2 | 12,768 | 261.3 | 3.8% | pass |
| 300 | 75 | 3.8 | 32.2 | 64.4 | 0 | 0 | 20.3% | 29.0% | 4.2% | 0.0% | 25.4 | 101.8 | 7,976 | 57.7 | 642.5 | 160.6 | 3.3 | 87.6 | 12,764 | 245.6 | 5.4% | pass |
| 400 | 100 | 7.8 | 62.7 | 118.1 | 0 | 0 | 25.5% | 36.1% | 5.9% | 0.0% | 24.1 | 96.3 | 10,610 | 74.6 | 654.2 | 163.6 | 3.6 | 112.6 | 12,741 | 227.5 | 6.9% | **fail**: p99 62.7 ms over 50 |

### Pair 3: hold `hold-1-75games` (failed)

Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 300 | 75 | 3.4 | 28.8 | 69.3 | 0 | 0 | 20.0% | 28.9% | 4.7% | 0.0% | 25.1 | 100.7 | 7,973 | 57.1 | 639.3 | 159.8 | 2.3 | 170.6 | 12,731 | 245.7 | 5.4% | pass |
| 300 | 75 | 5.0 | 34.5 | 85.3 | 0 | 0 | 19.9% | 28.9% | 4.6% | 0.0% | 24.9 | 99.8 | 7,973 | 57.1 | 639.3 | 159.8 | 2.3 | 172.5 | 12,746 | 245.8 | 5.4% | pass |
| 300 | 75 | 6.2 | 43.4 | 88.3 | 0 | 0 | 19.8% | 28.5% | 4.5% | 0.0% | 24.8 | 99.5 | 7,991 | 57.1 | 640.4 | 160.1 | 2.2 | 172.0 | 12,795 | 246.1 | 5.1% | pass |
| 300 | 75 | 5.5 | 27.0 | 70.7 | 0 | 0 | 19.8% | 28.1% | 4.4% | 0.0% | 24.8 | 99.4 | 7,979 | 57.1 | 639.5 | 159.9 | 2.2 | 171.2 | 12,786 | 246.1 | 4.5% | pass |
| 300 | 75 | 6.6 | 29.3 | 80.4 | 0 | 0 | 19.9% | 28.3% | 4.2% | 0.0% | 24.9 | 99.5 | 7,993 | 57.0 | 639.2 | 159.8 | 2.2 | 171.5 | 12,811 | 243.5 | 4.8% | pass |
| 300 | 75 | 7.2 | 36.5 | 84.3 | 0 | 0 | 19.6% | 28.1% | 4.4% | 0.0% | 24.6 | 98.4 | 7,995 | 57.1 | 640.4 | 160.1 | 2.2 | 173.1 | 12,826 | 244.6 | 4.8% | pass |
| 300 | 75 | 9.6 | 51.9 | 95.0 | 0 | 0 | 19.5% | 27.8% | 4.3% | 0.0% | 24.4 | 97.9 | 7,972 | 57.1 | 640.4 | 160.1 | 2.3 | 172.1 | 12,782 | 245.4 | 4.8% | **fail**: p99 51.9 ms over 50 |

Wire, target interface over the whole hold: 4,034 B/player/s in, 12,630 B/player/s out.

### Pair 3: hold `hold-2-50games` (held)

Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 200 | 50 | 2.0 | 11.4 | 37.4 | 0 | 0 | 13.8% | 20.1% | 3.2% | 0.0% | 26.0 | 104.1 | 5,323 | 43.1 | 674.8 | 168.7 | 1.2 | 180.1 | 12,737 | 261.1 | 3.4% | pass |
| 200 | 50 | 2.8 | 13.8 | 52.6 | 0 | 0 | 13.5% | 19.8% | 3.2% | 0.0% | 25.3 | 101.2 | 5,321 | 43.1 | 674.8 | 168.7 | 1.2 | 184.6 | 12,758 | 261.0 | 3.5% | pass |
| 200 | 50 | 2.9 | 12.7 | 55.0 | 0 | 0 | 13.2% | 19.4% | 3.0% | 0.0% | 24.9 | 99.6 | 5,323 | 43.2 | 675.2 | 168.8 | 1.0 | 180.8 | 12,775 | 261.2 | 3.7% | pass |
| 200 | 50 | 2.7 | 13.0 | 55.8 | 0 | 0 | 13.2% | 19.5% | 2.9% | 0.0% | 24.9 | 99.6 | 5,320 | 43.2 | 675.2 | 168.8 | 1.1 | 181.9 | 12,787 | 261.1 | 3.8% | pass |
| 200 | 50 | 2.4 | 12.1 | 64.1 | 0 | 0 | 13.6% | 20.0% | 3.1% | 0.0% | 25.6 | 102.7 | 5,321 | 43.2 | 675.2 | 168.8 | 1.0 | 181.9 | 12,782 | 261.0 | 3.9% | pass |
| 200 | 50 | 3.2 | 13.9 | 58.7 | 0 | 0 | 13.3% | 19.5% | 3.0% | 0.0% | 24.9 | 99.9 | 5,322 | 43.2 | 675.2 | 168.8 | 1.0 | 180.5 | 12,790 | 261.1 | 3.7% | pass |
| 200 | 50 | 4.2 | 23.5 | 57.5 | 0 | 0 | 13.2% | 19.5% | 3.0% | 0.0% | 24.7 | 99.0 | 5,321 | 43.2 | 675.2 | 168.8 | 1.0 | 180.1 | 12,790 | 261.5 | 3.1% | pass |
| 200 | 50 | 3.0 | 17.5 | 53.3 | 0 | 0 | 13.2% | 19.2% | 2.9% | 0.0% | 24.8 | 99.2 | 5,326 | 43.2 | 675.2 | 168.8 | 0.9 | 180.6 | 12,799 | 261.0 | 3.5% | pass |
| 200 | 50 | 2.3 | 14.6 | 56.6 | 0 | 0 | 13.3% | 19.8% | 3.0% | 0.0% | 25.0 | 100.0 | 5,321 | 43.2 | 675.2 | 168.8 | 1.0 | 184.4 | 12,791 | 260.8 | 3.5% | pass |
| 200 | 50 | 2.8 | 20.3 | 67.6 | 0 | 0 | 13.2% | 19.5% | 3.0% | 0.0% | 24.8 | 99.3 | 5,321 | 43.2 | 675.2 | 168.8 | 0.9 | 181.6 | 12,788 | 259.0 | 3.3% | pass |

Wire, target interface over the whole hold: 3,997 B/player/s in, 12,638 B/player/s out.

