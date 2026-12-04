## Session ac5-202612040148

Ceiling (players held through every minute of the hold, p99 at or under the limit and no message lost): 600, 200, 200 by pair; median 200, lowest 200.

### Pair 1: ramp

Stopped: g0: delivery_p99.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 100 | 25 | 0.7 | 1.8 | 9.8 | 0 | 0 | 6.4% | 10.4% | 1.8% | 0.0% | 24.0 | 96.0 | 2,662 | 30.7 | 826.6 | 206.6 | 3.5 | -34.2 | 12,792 | 284.2 | 2.4% | pass |
| 200 | 50 | 0.6 | 3.0 | 15.0 | 0 | 0 | 12.3% | 18.9% | 3.7% | 0.0% | 23.0 | 92.1 | 5,327 | 43.6 | 676.6 | 169.2 | 3.5 | 53.0 | 12,839 | 270.8 | 4.3% | pass |
| 300 | 75 | 0.6 | 6.8 | 30.4 | 0 | 0 | 18.4% | 29.3% | 7.9% | 0.0% | 23.0 | 92.1 | 7,989 | 57.7 | 644.2 | 161.1 | 3.9 | 88.5 | 12,861 | 254.8 | 7.0% | pass |
| 400 | 100 | 0.7 | 11.4 | 37.1 | 0 | 0 | 24.0% | 35.7% | 6.6% | 0.0% | 22.5 | 90.3 | 10,652 | 74.6 | 655.5 | 163.9 | 4.1 | 109.7 | 12,860 | 237.5 | 8.5% | pass |
| 500 | 125 | 0.8 | 15.7 | 46.7 | 0 | 0 | 29.7% | 43.2% | 8.2% | 0.0% | 22.3 | 89.3 | 13,312 | 94.1 | 684.4 | 171.1 | 4.1 | 132.1 | 12,863 | 216.3 | 8.8% | pass |
| 600 | 150 | 1.1 | 33.6 | 60.9 | 0 | 0 | 36.9% | 51.4% | 9.3% | 0.0% | 23.1 | 92.5 | 15,974 | 101.4 | 620.2 | 155.0 | 4.3 | 125.8 | 12,869 | 206.3 | 10.4% | pass |
| 700 | 175 | 1.7 | 54.4 | 72.3 | 0 | 0 | 41.8% | 57.8% | 10.5% | 0.0% | 22.4 | 89.8 | 18,633 | 125.2 | 670.7 | 167.7 | 4.3 | 143.9 | 12,866 | 181.4 | 11.7% | **fail**: p99 54.4 ms over 50 |

### Pair 1: hold `hold-1-150games` (held)

Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 600 | 150 | 1.2 | 17.8 | 51.7 | 0 | 0 | 35.8% | 51.2% | 9.3% | 0.0% | 22.4 | 89.8 | 15,973 | 117.1 | 731.0 | 182.8 | 3.7 | 188.7 | 12,820 | 190.7 | 9.8% | pass |
| 600 | 150 | 1.4 | 24.9 | 53.4 | 0 | 0 | 35.9% | 50.8% | 9.7% | 0.0% | 22.5 | 90.1 | 15,975 | 117.1 | 731.0 | 182.8 | 3.7 | 190.4 | 12,837 | 190.8 | 9.8% | pass |
| 600 | 150 | 2.8 | 26.4 | 73.5 | 0 | 0 | 35.7% | 50.0% | 8.7% | 0.0% | 22.4 | 89.5 | 15,975 | 117.1 | 731.1 | 182.8 | 3.6 | 191.1 | 12,860 | 190.0 | 8.7% | pass |
| 600 | 150 | 2.0 | 26.3 | 63.7 | 0 | 0 | 35.3% | 49.9% | 8.8% | 0.0% | 22.1 | 88.4 | 15,969 | 117.1 | 731.1 | 182.8 | 3.7 | 191.9 | 12,876 | 189.4 | 8.9% | pass |
| 600 | 150 | 1.5 | 22.5 | 57.7 | 0 | 0 | 35.6% | 50.4% | 9.5% | 0.0% | 22.3 | 89.4 | 15,962 | 117.1 | 731.1 | 182.8 | 3.7 | 188.7 | 12,873 | 190.9 | 10.0% | pass |
| 600 | 150 | 1.7 | 23.5 | 64.8 | 0 | 0 | 35.4% | 49.4% | 8.3% | 0.0% | 22.2 | 88.7 | 15,973 | 117.1 | 731.1 | 182.8 | 3.6 | 190.2 | 12,874 | 190.7 | 9.0% | pass |
| 600 | 150 | 1.8 | 24.2 | 74.6 | 0 | 0 | 36.0% | 50.2% | 8.1% | 0.0% | 22.5 | 90.3 | 15,974 | 117.1 | 731.1 | 182.8 | 3.6 | 188.9 | 12,880 | 191.0 | 8.4% | pass |
| 600 | 150 | 1.8 | 24.4 | 78.9 | 0 | 0 | 36.0% | 50.4% | 9.7% | 0.0% | 22.5 | 90.2 | 15,974 | 117.1 | 731.1 | 182.8 | 3.6 | 188.8 | 12,881 | 190.9 | 8.6% | pass |
| 600 | 150 | 2.2 | 23.9 | 90.5 | 0 | 0 | 35.6% | 49.7% | 9.2% | 0.0% | 22.3 | 89.2 | 15,974 | 117.1 | 731.1 | 182.8 | 3.6 | 188.9 | 12,880 | 191.4 | 8.6% | pass |
| 600 | 150 | 2.7 | 27.8 | 72.9 | 0 | 0 | 35.9% | 50.3% | 9.4% | 0.0% | 22.5 | 90.0 | 15,970 | 117.1 | 731.1 | 182.8 | 3.7 | 188.8 | 12,880 | 190.7 | 9.0% | pass |

Wire, target interface over the whole hold: 3,928 B/player/s in, 12,756 B/player/s out.

### Pair 2: ramp

Stopped: g0: delivery_p99.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 100 | 25 | 0.7 | 3.0 | 26.5 | 0 | 0 | 9.5% | 14.1% | 2.7% | 0.3% | 35.6 | 142.6 | 2,662 | 30.5 | 823.5 | 205.9 | 3.4 | -38.0 | 12,792 | 283.8 | 2.5% | pass |
| 200 | 50 | 0.8 | 7.7 | 26.8 | 0 | 0 | 18.1% | 27.1% | 5.9% | 0.4% | 34.0 | 136.0 | 5,325 | 43.2 | 671.1 | 167.8 | 3.4 | 52.3 | 12,847 | 270.5 | 7.0% | pass |
| 300 | 75 | 2.3 | 34.5 | 90.0 | 0 | 0 | 28.1% | 40.5% | 7.7% | 3.7% | 35.2 | 141.1 | 7,975 | 57.4 | 641.0 | 160.3 | 3.8 | 87.7 | 12,847 | 255.1 | 16.9% | pass |
| 400 | 100 | 3.8 | 31.4 | 75.7 | 0 | 0 | 37.2% | 51.8% | 10.0% | 2.7% | 35.0 | 140.3 | 10,623 | 74.2 | 652.9 | 163.2 | 4.0 | 111.3 | 12,838 | 237.5 | 20.8% | pass |
| 500 | 125 | 7.5 | 64.9 | 129.1 | 0 | 0 | 39.0% | 53.8% | 10.2% | 0.8% | 29.5 | 118.0 | 13,230 | 93.8 | 683.1 | 170.8 | 4.1 | 131.4 | 12,812 | 215.5 | 25.4% | **fail**: p99 64.9 ms over 50 |

### Pair 2: hold `hold-1-100games` (failed)

Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 400 | 100 | 5.3 | 33.2 | 77.0 | 0 | 0 | 32.6% | 45.7% | 8.6% | 0.8% | 30.8 | 123.2 | 10,613 | 74.1 | 654.8 | 163.7 | 3.1 | 173.4 | 12,791 | 236.5 | 23.0% | pass |
| 400 | 100 | 6.2 | 46.1 | 95.5 | 0 | 0 | 32.6% | 46.1% | 8.3% | 1.0% | 30.7 | 123.0 | 10,613 | 74.1 | 654.8 | 163.7 | 3.1 | 176.2 | 12,808 | 236.5 | 23.3% | pass |
| 400 | 100 | 7.8 | 44.5 | 204.4 | 0 | 0 | 34.8% | 49.3% | 8.4% | 2.5% | 32.8 | 131.3 | 10,609 | 74.1 | 654.8 | 163.7 | 3.2 | 174.5 | 12,831 | 237.0 | 24.3% | pass |
| 400 | 100 | 7.9 | 47.5 | 181.4 | 0 | 0 | 32.8% | 46.3% | 7.9% | 1.3% | 30.9 | 123.9 | 10,603 | 74.0 | 653.6 | 163.4 | 3.2 | 173.9 | 12,837 | 236.6 | 26.0% | pass |

Wire, target interface over the whole hold: 3,793 B/player/s in, 12,728 B/player/s out.

### Pair 2: hold `hold-2-75games` (failed)

Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 300 | 75 | 6.0 | 31.1 | 209.0 | 0 | 0 | 24.1% | 34.7% | 5.9% | 1.1% | 30.3 | 121.2 | 7,966 | 57.1 | 641.4 | 160.4 | 2.7 | 151.6 | 12,802 | 255.5 | 22.6% | pass |

Wire, target interface over the whole hold: 3,763 B/player/s in, 12,557 B/player/s out.

### Pair 2: hold `hold-3-50games` (held)

Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 200 | 50 | 3.4 | 22.9 | 58.0 | 0 | 0 | 17.4% | 26.0% | 5.0% | 0.9% | 32.8 | 131.3 | 5,314 | 43.1 | 674.8 | 168.7 | 1.9 | 177.5 | 12,794 | 269.9 | 16.6% | pass |
| 200 | 50 | 3.1 | 19.5 | 45.3 | 0 | 0 | 17.6% | 26.8% | 4.8% | 1.2% | 33.1 | 132.7 | 5,317 | 43.1 | 674.8 | 168.7 | 1.9 | 178.3 | 12,829 | 270.2 | 14.7% | pass |
| 200 | 50 | 3.1 | 22.5 | 57.2 | 0 | 0 | 17.3% | 25.9% | 5.1% | 0.8% | 32.4 | 129.9 | 5,320 | 43.1 | 675.6 | 168.9 | 1.9 | 178.1 | 12,859 | 270.2 | 14.6% | pass |
| 200 | 50 | 2.8 | 19.6 | 46.2 | 0 | 0 | 17.1% | 25.7% | 5.0% | 0.6% | 32.2 | 129.0 | 5,314 | 43.1 | 675.6 | 168.9 | 1.9 | 177.8 | 12,852 | 270.9 | 15.4% | pass |
| 200 | 50 | 3.4 | 22.1 | 45.3 | 0 | 0 | 18.9% | 28.9% | 5.0% | 2.1% | 35.6 | 142.5 | 5,314 | 43.1 | 675.6 | 168.9 | 1.9 | 177.4 | 12,856 | 270.0 | 15.9% | pass |
| 200 | 50 | 2.9 | 19.4 | 44.7 | 0 | 0 | 17.0% | 25.7% | 4.8% | 0.8% | 32.0 | 128.0 | 5,317 | 43.0 | 673.5 | 168.4 | 1.9 | 177.6 | 12,861 | 270.8 | 15.0% | pass |
| 200 | 50 | 2.9 | 18.3 | 38.9 | 0 | 0 | 16.8% | 25.3% | 5.0% | 0.5% | 31.6 | 126.7 | 5,317 | 43.0 | 674.1 | 168.5 | 1.9 | 177.3 | 12,867 | 270.3 | 14.9% | pass |
| 200 | 50 | 2.8 | 19.8 | 51.2 | 0 | 0 | 16.5% | 24.9% | 4.9% | 0.5% | 31.1 | 124.6 | 5,317 | 43.0 | 674.1 | 168.5 | 1.9 | 177.8 | 12,863 | 270.4 | 14.6% | pass |
| 200 | 50 | 2.8 | 17.2 | 45.1 | 0 | 0 | 16.9% | 25.4% | 5.1% | 0.5% | 31.8 | 127.5 | 5,316 | 43.0 | 674.1 | 168.5 | 1.9 | 177.4 | 12,868 | 271.1 | 14.4% | pass |
| 200 | 50 | 2.5 | 19.3 | 66.8 | 0 | 0 | 17.6% | 26.8% | 5.2% | 1.3% | 33.1 | 132.6 | 5,315 | 43.1 | 675.6 | 168.9 | 1.9 | 178.4 | 12,857 | 270.2 | 14.0% | pass |

Wire, target interface over the whole hold: 3,838 B/player/s in, 12,803 B/player/s out.

### Pair 3: ramp

Stopped: g2: delivery_p99.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 100 | 25 | 0.8 | 3.3 | 16.9 | 0 | 0 | 9.3% | 14.5% | 2.7% | 0.7% | 35.1 | 140.5 | 2,661 | 30.5 | 817.8 | 204.4 | 3.5 | -70.0 | 12,792 | 282.8 | 2.6% | pass |
| 200 | 50 | 0.8 | 6.9 | 29.4 | 0 | 0 | 17.7% | 26.0% | 5.4% | 0.3% | 33.2 | 133.0 | 5,324 | 43.1 | 668.0 | 167.0 | 3.4 | 31.9 | 12,844 | 270.2 | 7.1% | pass |
| 300 | 75 | 2.3 | 52.9 | 203.3 | 0 | 0 | 27.0% | 38.6% | 6.7% | 2.9% | 33.8 | 135.5 | 7,975 | 57.3 | 638.3 | 159.6 | 3.7 | 71.7 | 12,847 | 254.9 | 16.6% | **fail**: p99 52.9 ms over 50 |

### Pair 3: hold `hold-1-50games` (held)

Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.

| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 200 | 50 | 1.4 | 11.8 | 31.8 | 0 | 0 | 17.9% | 27.2% | 5.9% | 0.7% | 33.6 | 134.7 | 5,321 | 43.1 | 675.0 | 168.8 | 2.0 | 171.4 | 12,817 | 269.9 | 12.9% | pass |
| 200 | 50 | 1.8 | 14.6 | 169.2 | 0 | 0 | 17.5% | 26.1% | 5.2% | 0.9% | 32.9 | 131.7 | 5,317 | 43.1 | 675.0 | 168.8 | 1.9 | 172.8 | 12,817 | 269.9 | 12.2% | pass |
| 200 | 50 | 1.7 | 13.3 | 31.5 | 0 | 0 | 16.8% | 25.1% | 5.0% | 0.5% | 31.5 | 126.3 | 5,321 | 43.1 | 675.4 | 168.9 | 2.0 | 171.9 | 12,853 | 269.7 | 11.2% | pass |
| 200 | 50 | 2.3 | 16.7 | 35.6 | 0 | 0 | 17.3% | 25.7% | 4.8% | 1.0% | 32.5 | 130.1 | 5,319 | 43.1 | 675.4 | 168.9 | 2.0 | 171.9 | 12,874 | 269.8 | 12.9% | pass |
| 200 | 50 | 3.0 | 20.6 | 44.8 | 0 | 0 | 18.0% | 27.0% | 5.0% | 1.7% | 33.9 | 135.9 | 5,316 | 43.1 | 675.4 | 168.9 | 2.0 | 171.8 | 12,858 | 269.7 | 15.7% | pass |
| 200 | 50 | 2.9 | 21.0 | 57.4 | 0 | 0 | 17.5% | 26.9% | 4.8% | 1.0% | 33.0 | 132.3 | 5,315 | 43.1 | 675.4 | 168.9 | 2.0 | 175.8 | 12,858 | 269.8 | 15.9% | pass |
| 200 | 50 | 3.4 | 23.3 | 46.7 | 0 | 0 | 16.9% | 24.9% | 4.5% | 0.7% | 31.8 | 127.3 | 5,312 | 43.1 | 675.4 | 168.9 | 2.0 | 172.2 | 12,852 | 269.8 | 17.1% | pass |
| 200 | 50 | 3.5 | 24.6 | 63.1 | 0 | 0 | 16.4% | 24.4% | 4.6% | 0.6% | 30.9 | 123.6 | 5,314 | 43.1 | 675.4 | 168.9 | 2.0 | 172.7 | 12,862 | 269.7 | 16.3% | pass |
| 200 | 50 | 3.6 | 23.7 | 168.2 | 0 | 0 | 18.3% | 27.8% | 5.2% | 2.0% | 34.4 | 137.8 | 5,316 | 43.1 | 675.4 | 168.9 | 2.0 | 172.0 | 12,866 | 269.9 | 16.2% | pass |
| 200 | 50 | 3.9 | 26.8 | 180.5 | 0 | 0 | 19.6% | 29.4% | 4.6% | 3.5% | 36.9 | 147.8 | 5,314 | 43.1 | 675.4 | 168.9 | 2.0 | 172.5 | 12,860 | 270.3 | 16.0% | pass |

Wire, target interface over the whole hold: 3,814 B/player/s in, 12,762 B/player/s out.

