### game_update_200b (JSON 202 bytes, CBOR 176 bytes)

Time per message, microseconds: median of pass medians (range of all samples), passes.

| Place | JSON decode (tree) | JSON decode (typed) | CBOR decode (tree) | JSON encode (tree) | JSON encode (typed) | CBOR encode (tree) | CBOR decode vs JSON decode (tree) |
|---|---|---|---|---|---|---|---|
| $4 droplet, Linux x86_64, crystal-alpha (D-new) | 3.60 (2.44-5.36), 9 | 3.02 (2.14-4.90), 9 | 2.73 (1.78-4.45), 9 | 2.78 (1.73-4.53), 9 | 2.55 (1.68-4.13), 9 | 1.76 (1.10-2.64), 9 | -24% |
| $4 droplet, Linux x86_64, stock Crystal (D-old) | 4.11 (2.80-6.16), 9 | 4.44 (3.02-5.90), 9 | 2.86 (1.73-4.23), 9 | 2.70 (1.85-3.94), 9 | 2.82 (1.81-4.09), 9 | 1.59 (1.17-2.13), 9 | -30% |
| Mac mini M4, macOS arm64, crystal-alpha | 1.08 (1.05-1.09), 3 | 0.94 (0.90-0.97), 3 | 0.75 (0.73-0.77), 3 | 0.57 (0.55-0.59), 3 | 0.55 (0.54-0.57), 3 | 0.46 (0.46-0.48), 3 | -31% |
| Chrome for Testing 158, game kit wasm32 build | 3.52 (3.47-3.63), 3 | 3.62 (3.58-3.70), 3 | 2.25 (2.23-2.29), 3 | 2.58 (2.56-2.66), 3 | 2.49 (2.45-2.56), 3 | 1.45 (1.43-1.48), 3 | -36% |
| Chrome for Testing 158, the browser's own JSON | 0.24 (0.23-0.24), 3 | n/a | n/a | 0.10 (0.10-0.11), 3 | n/a | n/a | n/a |

Allocated bytes per message (Crystal GC heap; the browser's own JSON has no allocation counter).

| Place | JSON decode (tree) | JSON decode (typed) | CBOR decode (tree) | JSON encode (tree) | JSON encode (typed) | CBOR encode (tree) |
|---|---|---|---|---|---|---|
| $4 droplet, Linux x86_64, crystal-alpha (D-new) | 2624 | 1648 | 2016 | 928 | 928 | 1264 |
| $4 droplet, Linux x86_64, stock Crystal (D-old) | 2624 | 1648 | 2016 | 928 | 928 | 1264 |
| Mac mini M4, macOS arm64, crystal-alpha | 2592 | 1648 | 1984 | 928 | 928 | 1264 |
| Chrome for Testing 158, game kit wasm32 build | 1936 | 1232 | 1520 | 744 | 744 | 1016 |

### record_2kb (JSON 2032 bytes, CBOR 1841 bytes)

Time per message, microseconds: median of pass medians (range of all samples), passes.

| Place | JSON decode (tree) | JSON decode (typed) | CBOR decode (tree) | JSON encode (tree) | JSON encode (typed) | CBOR encode (tree) | CBOR decode vs JSON decode (tree) |
|---|---|---|---|---|---|---|---|
| $4 droplet, Linux x86_64, crystal-alpha (D-new) | 27.72 (14.98-36.22), 9 | 19.52 (13.28-30.38), 9 | 18.09 (11.42-22.28), 9 | 17.54 (9.95-25.27), 9 | 16.08 (10.63-25.34), 9 | 9.28 (6.13-16.10), 9 | -35% |
| $4 droplet, Linux x86_64, stock Crystal (D-old) | 29.93 (22.45-43.67), 9 | 25.42 (18.08-43.62), 9 | 18.56 (11.57-27.44), 9 | 15.36 (9.69-22.76), 9 | 15.65 (10.43-20.85), 9 | 8.97 (6.38-11.80), 9 | -38% |
| Mac mini M4, macOS arm64, crystal-alpha | 6.65 (6.51-6.76), 3 | 6.64 (6.17-6.76), 3 | 5.22 (4.99-5.32), 3 | 3.57 (3.46-3.62), 3 | 3.48 (3.30-3.51), 3 | 3.26 (2.78-3.33), 3 | -22% |
| Chrome for Testing 158, game kit wasm32 build | 22.98 (22.49-23.60), 3 | 23.56 (22.94-24.00), 3 | 14.16 (13.96-14.52), 3 | 15.38 (15.18-15.74), 3 | 14.91 (14.65-15.31), 3 | 8.05 (7.96-8.20), 3 | -38% |
| Chrome for Testing 158, the browser's own JSON | 1.12 (1.10-1.20), 3 | n/a | n/a | 0.58 (0.57-0.61), 3 | n/a | n/a | n/a |

Allocated bytes per message (Crystal GC heap; the browser's own JSON has no allocation counter).

| Place | JSON decode (tree) | JSON decode (typed) | CBOR decode (tree) | JSON encode (tree) | JSON encode (typed) | CBOR encode (tree) |
|---|---|---|---|---|---|---|
| $4 droplet, Linux x86_64, crystal-alpha (D-new) | 12064 | 6464 | 12688 | 6960 | 6960 | 9312 |
| $4 droplet, Linux x86_64, stock Crystal (D-old) | 12064 | 6464 | 12688 | 6960 | 6960 | 9312 |
| Mac mini M4, macOS arm64, crystal-alpha | 12064 | 6496 | 12720 | 5536 | 5536 | 10608 |
| Chrome for Testing 158, game kit wasm32 build | 9144 | 5216 | 9872 | 6784 | 6784 | 7648 |

### list_50kb (JSON 49993 bytes, CBOR 41007 bytes)

Time per message, microseconds: median of pass medians (range of all samples), passes.

| Place | JSON decode (tree) | JSON decode (typed) | CBOR decode (tree) | JSON encode (tree) | JSON encode (typed) | CBOR encode (tree) | CBOR decode vs JSON decode (tree) |
|---|---|---|---|---|---|---|---|
| $4 droplet, Linux x86_64, crystal-alpha (D-new) | 739 (476-1111), 9 | 563 (369-917), 9 | 645 (457-1356), 9 | 467 (316-721), 9 | 480 (343-689), 9 | 336 (252-504), 9 | -13% |
| $4 droplet, Linux x86_64, stock Crystal (D-old) | 940 (622-1283), 9 | 818 (529-1009), 9 | 701 (519-980), 9 | 475 (322-695), 9 | 406 (296-710), 9 | 307 (223-456), 9 | -25% |
| Mac mini M4, macOS arm64, crystal-alpha | 207 (199-220), 3 | 189 (183-193), 3 | 206 (199-210), 3 | 102 (98.06-103), 3 | 95.93 (94.96-96.95), 3 | 103 (100-110), 3 | -1% |
| Chrome for Testing 158, game kit wasm32 build | 669 (660-684), 3 | 704 (695-715), 3 | 503 (497-515), 3 | 535 (525-542), 3 | 509 (500-520), 3 | 291 (282-311), 3 | -25% |
| Chrome for Testing 158, the browser's own JSON | 35.59 (35.08-37.98), 3 | n/a | n/a | 18.17 (17.96-18.80), 3 | n/a | n/a | n/a |

Allocated bytes per message (Crystal GC heap; the browser's own JSON has no allocation counter).

| Place | JSON decode (tree) | JSON decode (typed) | CBOR decode (tree) | JSON encode (tree) | JSON encode (typed) | CBOR encode (tree) |
|---|---|---|---|---|---|---|
| $4 droplet, Linux x86_64, crystal-alpha (D-new) | 346565 | 138756 | 455314 | 132115 | 132114 | 283346 |
| $4 droplet, Linux x86_64, stock Crystal (D-old) | 346563 | 138755 | 455315 | 132114 | 132114 | 283345 |
| Mac mini M4, macOS arm64, crystal-alpha | 339792 | 140049 | 448543 | 132737 | 132737 | 283968 |
| Chrome for Testing 158, game kit wasm32 build | 256656 | 100528 | 351056 | 131824 | 131824 | 233480 |

