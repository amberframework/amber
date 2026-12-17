# 0061. expect_allocation_under measures enough calls per sample that one 16-byte object per call fails an 8-byte ceiling even a refill short, not a 16-byte one

Date: 2026-12-16. Pull request: #2205. Issue: #2199. Amended 2026-12-16: pull request #2259, issue #2258 (768 calls became 1,536, derived from the refill size).

## What was chosen
`AllocationHelper::DEFAULT_CALLS` is 1,536, computed as `3 * LARGEST_REFILL_BYTESIZE // SMALLEST_CAUGHT_OBJECT_BYTESIZE` (3 × 8,192 / 16): `expect_allocation_under` measures 1,536 calls per sample when its caller names none (each reading is the least of `MEASUREMENT_SAMPLES` = 5 samples). It was 768 until #2258. The helper's own spec proves the default catches one new 16-byte object per call by failing an **8-byte** ceiling (`allocation_helper_spec.cr`, "fails an 8-byte ceiling for one 16-byte object per call"), not a 16-byte one.

## Why
#2189 raised the default from 64 to 1000 so a sample always shows a small allocation; that took the 19 caller files from about 3.3 s to about 37 s per spec job. #2199 asked for the smallest count that still catches one 16-byte object per call, with a 16-byte ceiling.

The collector counts small objects by the memory it refills them from, not one by one, so one 16-byte object per call does not read a steady 16 bytes per call: a reading depends on how many refills a sample crosses. The probes below show it differs by compiler. crystal-alpha reads 0 at 384 calls and below and first reads above 0 at 512 (8192 / 16). Crystal 1.22.1 and 1.20.0 already read 10 at 384. From 512 calls on, every reading on all three is at least 10 bytes per call except crystal-alpha's 9 at 896 and 8 at 1000. No count reads 16 in every reading, so a 16-byte ceiling (`measured < 16`) would let that regression through in some runs at any default, 1000 included. An 8-byte ceiling (half the object) is exceeded by every reading at 512 and 768 on all three compilers. #2205 chose 768 because 12,288 bytes per sample is more than one 8 KiB refill, so each reading was taken to be at least 10 bytes per call; that held in the probes but not in the whole suite, where a sample can start a refill short (the amendment below).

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

### Amendment (#2258): a sample can start a refill short
768 assumed every sample starts with nothing counted, so 12,288 bytes always read at least one refill. The collector counts a refill when it fills its free list, so a sample can begin with up to one refill (8,192 bytes) counted before it, and read as little as `calls * 16 - 8_192` bytes. At 768 calls that is 4,096 bytes, or 5 bytes per call, under the 8-byte ceiling.

In a fresh process, refills are whole 8 KiB blocks, so the probes above only ever read 8,192 or 16,384 per sample. In the whole suite's grown heap (373 MB, 23 MB free), refills also come from partly used blocks, so a sample can land anywhere between. In 100 samples at 768 calls taken inside a `crystal-alpha spec` whole-suite run, 49 read 8,192, 49 read 16,384, one read 12,848, and one read 6,400 (8.3 bytes per call). `allocation_helper_spec.cr:90` failed in 2 of 12 whole-suite runs on m4-mini-01 (unverified: ran on a cluster Mac).

The helper fails a reading `>= ceiling`, so one 16-byte object per call is caught when `(calls * 16 - 8_192) // calls >= 8`, that is when calls is 1,024 or more. 1,024 reads exactly 8 with nothing to spare. 1,536, three refills' worth of 16-byte objects, reads at least 10, the same 10 the probes read at 768 in a fresh process. `AllocationHelper.worst_case_bytes_per_call` holds this arithmetic, and its spec checks 1,024 (8), 1,023 (7) and the default (10). More calls only lower the worst over-read, object size + 8,192 / calls (10.7 bytes at 768, 5.3 at 1,536), so a block whose true cost is under its ceiling cannot fail at 1,536 where it passed at 768. A block over its ceiling that passed at 768 only by reading up to 10.7 bytes short can now fail, and that failure is a real one. The #2259 review recorded all 43 measured paths at both counts (5 runs each, m4-mini-01; unverified): each path's largest measurement at 1,536 is within a few bytes of its largest at 768, and the closest to its ceiling is "router parse, 8193-byte request line refused" at 90 of 144.

Run time of the 19 caller files (562 examples; crystal-alpha, one build each, 3 runs each on m4-mini-02, shared with other jobs; unverified): 62.12 s, 65.38 s, 62.06 s at 1,536 calls; 32.67 s, 30.93 s, 29.66 s at 768. The default doubles their run time, about 32 s more per spec job. 1,024, the bare floor, would cost about a third of that, with no byte to spare; 1,280 would read 9 in the worst case.

## What would change it
A collector whose largest small-object refill is not 8 KiB (`LARGEST_REFILL_BYTESIZE` then changes, and `DEFAULT_CALLS` with it), a reading below 10 bytes per call for one 16-byte object per call at the default on any supported compiler, or a regression smaller than 16 bytes per call that must be caught.
