# 0061. expect_allocation_under measures 768 calls per sample by default, and a one-object regression is caught at an 8-byte ceiling, not 16

Date: 2026-12-16. Pull request: #2205. Issue: #2199.

## What was chosen
`AllocationHelper::DEFAULT_CALLS` is 768: `expect_allocation_under` measures 768 calls per sample when its caller names none (each reading is the least of `MEASUREMENT_SAMPLES` = 5 samples). The helper's own spec proves the default catches one new 16-byte object per call by failing an **8-byte** ceiling (`allocation_helper_spec.cr`, "fails an 8-byte ceiling for one 16-byte object per call"), not a 16-byte one.

## Why
#2189 raised the default from 64 to 1000 so a sample always shows a small allocation; that took the 19 caller files from about 3.3 s to about 37 s per spec job. #2199 asked for the smallest count that still catches one 16-byte object per call, with a 16-byte ceiling.

The collector counts small objects by the memory it refills them from, not one by one, so one 16-byte object per call does not read a steady 16 bytes per call: a reading depends on how many refills a sample crosses. The probes below show it differs by compiler. crystal-alpha reads 0 at 384 calls and below and first reads above 0 at 512 (8192 / 16). Crystal 1.22.1 and 1.20.0 already read 10 at 384. From 512 calls on, every reading on all three is at least 10 bytes per call except crystal-alpha's 9 at 896 and 8 at 1000. No count reads 16 in every reading, so a 16-byte ceiling (`measured < 16`) would let that regression through in some runs at any default, 1000 included. An 8-byte ceiling (half the object) is exceeded by every reading at 512 and 768 on all three compilers. 768 calls allocate 12,288 bytes per sample, more than one 8 KiB refill, so each reading is at least 10 bytes per call; it is 1.5 times crystal-alpha's 512 threshold, and costs about three quarters of the run time of 1000.

## Evidence
Probe (`bytes_allocated_per_call`'s method: one warm-up call, the least of 5 samples, divided by calls; a block allocating one 16-byte object per call; 20 readings per count, run twice plain and twice with `-Dpreview_mt -Dexecution_context`; unverified: ran on m4-mini-01 and m4-mini-02, macOS, both Macs alike). Full table: issuecomment-7763178490 on #2199.

| calls | crystal-alpha 1.22.3 least / most reading | Crystal 1.22.1 | Crystal 1.20.0 |
|---|---|---|---|
| 384 | 0 / 0 (0 of 20 above 0) | 10 / 10 | 10 / 10 |
| 512 | 15 / 16 | 15 / 16 | 15 / 16 |
| 768 | 10 / 10 | 15 / 16 | 15 / 16 |
| 1000 | 8 / 16 | 10 / 16 | 12 / 16 |

Run time of the 19 caller files (crystal-alpha, one build each, 3 runs each on m4-mini-01; unverified): 38.56 s, 40.39 s, 37.32 s at 1000 calls; 28.63 s, 28.06 s, 28.98 s at 768. #2189 measured 3.26 s to 3.34 s at the old 64.

## Rejected
- Keeping 1000: costs about a third more run time than 768 and catches nothing more at the 8-byte ceiling; its least reading (8 on crystal-alpha) sits closer to that ceiling than 768's (10).
- 512: the smallest count at which crystal-alpha reads above 0, with no headroom if the refill size or object layout shifts.
- A 16-byte ceiling in the spec: not reachable at any count; it would pass a real regression in some runs.
- A default of 64 with `calls: 768` only on tight-ceiling callers: every caller on the default would again read 0 for small objects, and choosing "tight" callers is a judgment each new caller would need.

## What would change it
A collector whose small-object refill is not 8 KiB (then the 512 threshold moves), a reading at 768 calls at or below 8 bytes per call on any supported compiler, or a regression smaller than 16 bytes per call that must be caught.
