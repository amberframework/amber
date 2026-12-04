### game_update_200b (JSON 202 bytes, CBOR 176 bytes)

Time per message, microseconds: median of pass medians (range of all samples), passes.

| Place | JSON decode (tree) | JSON decode (typed) | CBOR decode (tree) | CBOR decode (typed) | JSON encode (tree) | JSON encode (typed) | CBOR encode (tree) | CBOR encode (typed) | CBOR decode vs JSON decode (tree) |
|---|---|---|---|---|---|---|---|---|---|
| $4 droplet, Linux x86_64, crystal-alpha (D-new) | 3.61 (2.94-6.63), 9 | 3.19 (2.55-5.27), 9 | 2.48 (1.85-3.96), 9 | 1.19 (0.93-1.71), 9 | 2.39 (1.96-4.02), 9 | 2.65 (2.00-4.00), 9 | 0.98 (0.75-1.60), 9 | 0.36 (0.28-0.66), 9 | -31% |
| $4 droplet, Linux x86_64, stock Crystal (D-old) | 4.12 (3.35-6.91), 9 | 3.96 (3.06-6.80), 9 | 2.43 (1.72-3.64), 9 | 0.98 (0.78-1.90), 9 | 2.30 (2.02-4.49), 9 | 2.38 (1.92-4.55), 9 | 0.90 (0.67-1.63), 9 | 0.32 (0.25-0.55), 9 | -41% |
| Mac mini M4, macOS arm64, crystal-alpha | 1.10 (1.05-1.11), 3 | 0.88 (0.84-0.90), 3 | 0.63 (0.61-0.65), 3 | 0.28 (0.28-0.29), 3 | 0.59 (0.56-0.59), 3 | 0.57 (0.55-0.58), 3 | 0.25 (0.24-0.26), 3 | 0.12 (0.12-0.13), 3 | -43% |
| Chrome for Testing 158, game kit wasm32 build | 3.54 (3.48-3.58), 3 | 3.68 (3.63-3.72), 3 | 2.04 (2.02-2.08), 3 | 1.44 (1.43-1.46), 3 | 2.60 (2.57-2.65), 3 | 2.50 (2.47-2.55), 3 | 0.83 (0.82-0.85), 3 | 0.38 (0.37-0.39), 3 | -42% |
| Chrome for Testing 158, the browser's own JSON | 0.24 (0.24-0.24), 3 | n/a | n/a | n/a | 0.10 (0.10-0.11), 3 | n/a | n/a | n/a | n/a |

Allocated bytes per message (Crystal GC heap; the browser's own JSON has no allocation counter).

| Place | JSON decode (tree) | JSON decode (typed) | CBOR decode (tree) | CBOR decode (typed) | JSON encode (tree) | JSON encode (typed) | CBOR encode (tree) | CBOR encode (typed) |
|---|---|---|---|---|---|---|---|---|
| $4 droplet, Linux x86_64, crystal-alpha (D-new) | 2624 | 1648 | 1808 | 416 | 928 | 928 | 288 | 288 |
| $4 droplet, Linux x86_64, stock Crystal (D-old) | 2624 | 1648 | 1808 | 416 | 928 | 928 | 288 | 288 |
| Mac mini M4, macOS arm64, crystal-alpha | 2592 | 1648 | 1776 | 416 | 928 | 928 | 288 | 288 |
| Chrome for Testing 158, game kit wasm32 build | 1936 | 1232 | 1344 | 296 | 744 | 744 | 232 | 232 |

### record_2kb (JSON 2032 bytes, CBOR 1841 bytes)

Time per message, microseconds: median of pass medians (range of all samples), passes.

| Place | JSON decode (tree) | JSON decode (typed) | CBOR decode (tree) | CBOR decode (typed) | JSON encode (tree) | JSON encode (typed) | CBOR encode (tree) | CBOR encode (typed) | CBOR decode vs JSON decode (tree) |
|---|---|---|---|---|---|---|---|---|---|
| $4 droplet, Linux x86_64, crystal-alpha (D-new) | 22.41 (18.32-34.35), 9 | 19.01 (16.15-32.32), 9 | 16.53 (12.54-23.73), 9 | 7.28 (5.80-12.43), 9 | 14.88 (11.18-22.41), 9 | 13.45 (10.78-23.02), 9 | 4.82 (3.64-7.95), 9 | 2.60 (1.62-4.35), 9 | -26% |
| $4 droplet, Linux x86_64, stock Crystal (D-old) | 29.59 (24.43-66.66), 9 | 28.11 (22.77-50.95), 9 | 14.64 (11.66-34.43), 9 | 7.12 (5.56-15.62), 9 | 13.62 (10.81-28.54), 9 | 18.42 (10.38-26.78), 9 | 4.84 (3.57-8.25), 9 | 2.03 (1.54-4.03), 9 | -51% |
| Mac mini M4, macOS arm64, crystal-alpha | 6.52 (6.35-6.63), 3 | 6.37 (6.25-6.59), 3 | 4.37 (4.24-4.40), 3 | 2.19 (2.11-2.21), 3 | 3.72 (3.70-3.78), 3 | 3.58 (3.55-3.63), 3 | 1.54 (1.53-1.61), 3 | 0.98 (0.95-1.01), 3 | -33% |
| Chrome for Testing 158, game kit wasm32 build | 22.76 (22.58-23.05), 3 | 23.48 (23.32-24.01), 3 | 12.52 (12.36-12.76), 3 | 10.73 (10.58-10.92), 3 | 15.41 (15.29-15.75), 3 | 14.87 (14.80-15.24), 3 | 4.48 (4.44-4.55), 3 | 2.09 (2.08-2.15), 3 | -45% |
| Chrome for Testing 158, the browser's own JSON | 1.11 (1.10-1.14), 3 | n/a | n/a | n/a | 0.57 (0.57-0.59), 3 | n/a | n/a | n/a | n/a |

Allocated bytes per message (Crystal GC heap; the browser's own JSON has no allocation counter).

| Place | JSON decode (tree) | JSON decode (typed) | CBOR decode (tree) | CBOR decode (typed) | JSON encode (tree) | JSON encode (typed) | CBOR encode (tree) | CBOR encode (typed) |
|---|---|---|---|---|---|---|---|---|
| $4 droplet, Linux x86_64, crystal-alpha (D-new) | 12064 | 6464 | 10320 | 2624 | 6960 | 6960 | 2144 | 2144 |
| $4 droplet, Linux x86_64, stock Crystal (D-old) | 12064 | 6464 | 10320 | 2624 | 6960 | 6960 | 2144 | 2144 |
| Mac mini M4, macOS arm64, crystal-alpha | 12064 | 6496 | 10384 | 2720 | 5536 | 5536 | 2816 | 2816 |
| Chrome for Testing 158, game kit wasm32 build | 9144 | 5216 | 7816 | 2208 | 6784 | 6784 | 2096 | 2096 |

### list_50kb (JSON 49993 bytes, CBOR 41007 bytes)

Time per message, microseconds: median of pass medians (range of all samples), passes.

| Place | JSON decode (tree) | JSON decode (typed) | CBOR decode (tree) | CBOR decode (typed) | JSON encode (tree) | JSON encode (typed) | CBOR encode (tree) | CBOR encode (typed) | CBOR decode vs JSON decode (tree) |
|---|---|---|---|---|---|---|---|---|---|
| $4 droplet, Linux x86_64, crystal-alpha (D-new) | 718 (561-1359), 9 | 530 (428-942), 9 | 545 (435-875), 9 | 224 (182-420), 9 | 484 (353-769), 9 | 418 (342-817), 9 | 195 (158-371), 9 | 71.35 (60.04-124), 9 | -24% |
| $4 droplet, Linux x86_64, stock Crystal (D-old) | 883 (700-1534), 9 | 735 (564-1321), 9 | 543 (386-925), 9 | 248 (184-410), 9 | 442 (347-854), 9 | 406 (330-754), 9 | 194 (140-333), 9 | 74.02 (55.52-139), 9 | -38% |
| Mac mini M4, macOS arm64, crystal-alpha | 168 (166-169), 3 | 163 (161-165), 3 | 131 (130-131), 3 | 68.48 (67.63-69.44), 3 | 106 (105-107), 3 | 101 (100-102), 3 | 57.38 (53.40-58.29), 3 | 25.57 (21.71-26.20), 3 | -22% |
| Chrome for Testing 158, game kit wasm32 build | 671 (665-682), 3 | 709 (704-724), 3 | 407 (401-420), 3 | 328 (323-342), 3 | 542 (531-582), 3 | 515 (507-563), 3 | 178 (173-185), 3 | 79.41 (74.00-81.64), 3 | -39% |
| Chrome for Testing 158, the browser's own JSON | 35.39 (35.15-36.13), 3 | n/a | n/a | n/a | 18.17 (18.00-18.81), 3 | n/a | n/a | n/a | n/a |

Allocated bytes per message (Crystal GC heap; the browser's own JSON has no allocation counter).

| Place | JSON decode (tree) | JSON decode (typed) | CBOR decode (tree) | CBOR decode (typed) | JSON encode (tree) | JSON encode (typed) | CBOR encode (tree) | CBOR encode (typed) |
|---|---|---|---|---|---|---|---|---|
| $4 droplet, Linux x86_64, crystal-alpha (D-new) | 346561 | 138754 | 324066 | 114785 | 132114 | 132114 | 41105 | 41104 |
| $4 droplet, Linux x86_64, stock Crystal (D-old) | 346563 | 138754 | 324067 | 114785 | 132115 | 132114 | 41105 | 41104 |
| Mac mini M4, macOS arm64, crystal-alpha | 339792 | 140048 | 317296 | 116080 | 132736 | 132736 | 41104 | 41104 |
| Chrome for Testing 158, game kit wasm32 build | 256624 | 100496 | 239768 | 82472 | 131824 | 131824 | 41056 | 41056 |

