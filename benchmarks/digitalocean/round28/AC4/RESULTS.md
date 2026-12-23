# Round 28, card AC4: CBOR against JSON, server and client

Plan: vault `agent_resources/plans/amber-capacity-2026-12-03/PLAN.md`, section 7, "AC4". Run on 2026-12-04: the server side on DigitalOcean nyc1 (session `ac4-202612040023`), the client side on m4-mini-02 (Mac mini M4). The raw files this page names (`summary.json`, `session.json`, every run folder) are in a release archive: `/usr/bin/ruby ../harness/fetch_raw_results.rb` puts them back ([where the results live](../harness/README.md#where-the-results-live)).

## Result

1. **Per message, CBOR decodes 13-38% faster than JSON on the server, and encodes 28-47% faster**, comparing Amber's two request paths tree to tree (`JSON.parse` against `Amber::Schema::CBOR.decode_object`, both into `Hash(String, JSON::Any)`). On the $4 droplet with crystal-alpha: 2.73 against 3.60 µs for a 202-byte game update, 18.1 against 27.7 µs for a 2 KB record, 645 against 739 µs for a 50 KB list.
2. **CBOR's decode lead is largest at 2 KB and smallest at 50 KB; on the Mac it falls at each step.** CBOR decode leads JSON by 24%, 35% and 13% at the three sizes on the droplet (D-new), 30%, 38% and 25% on D-old, 36%, 38% and 25% in the browser's wasm build, and 31%, 22% and 1% on the Mac.
3. **Amber's CBOR codec allocates more than its JSON path, not less.** Decoding the 50 KB list allocates 455 KB against 347 KB for JSON; encoding it, 283 KB against 132 KB. Cause, from the source: the reader copies each text string twice (`read_blob` into Bytes, then `String.new`), and `encode` grows an `IO::Memory` and then copies it (`to_slice.dup`). Follow-up F1.
4. **Decoding JSON straight into a `JSON::Serializable` struct (the house rule) closes most of the gap to CBOR on the D-new droplet, and allocates less at every size.** On D-new it is 10% slower than CBOR at 200 B (3.02 against 2.73 µs) and 8% slower at 2 KB (19.5 against 18.1 µs), and 13% faster at 50 KB (563 against 645 µs). It allocates 82%, 51% and 30% of CBOR's bytes at the three sizes (139 KB against 455 KB at 50 KB). Elsewhere typed JSON stays well behind CBOR at 200 B and 2 KB: 25-27% slower on the Mac, 37-55% on D-old, 61-66% in the browser's wasm build.
5. **End to end with TLS 1.3, on the same droplets, CBOR saves 3-4% of CPU per request**: 61.4 against 63.5 µs at 16 connections, 70.3 against 73.5 µs at 256. It also sends 34 bytes less in and 18 bytes less out per request, and allocates 11% less (14.8 against 16.6 KB). The profiles show why the gap is small: decoding and encoding the body take 7-10% of a request's CPU on either format, while TLS, HTTP parsing, routing and the controller take the rest.
6. **In the browser, the engine's own `JSON.parse` decodes 9-20 times faster than any Crystal decoder built to wasm** (and `JSON.stringify` encodes 14-29 times faster). Chrome's `JSON.parse` reads the 50 KB list in 36 µs; the game kit's wasm32 build takes 503 µs with CBOR and 669 µs with JSON. A web page should speak JSON.
7. **The chains match on allocation byte for byte; D-new decodes JSON faster.** At 50 KB, D-new decodes JSON 21% faster than D-old (739 against 940 µs) and typed JSON 31% faster (563 against 818 µs). Encoding is within run-to-run noise.

**Amber's default format stays JSON.** The schema guide now says when to choose CBOR and carries these numbers (`docs/guides/schema-api.md`, "Choosing JSON or CBOR"). No code default changes:
- A browser client gets JSON, because its own `JSON.parse` beats anything it could download.
- A Crystal client (a native Mac app, a server calling a server) can ask for CBOR. Per message it saves 24-35% of decode time at small and medium sizes, and about 4% of the server's CPU per request end to end.
- Where an endpoint parses JSON into typed structs, CBOR buys little on the server until F1 fixes its allocation.

## Done-test (PLAN section 7, "AC4")

| Requirement | Status |
|---|---|
| Encode and decode CPU ns and allocated bytes per message at 200 B, 2 KB and 50 KB on the droplet (Crystal) | Met. Both chains, 3 passes on each of 3 droplets (9 per cell), none excluded. |
| The same in the browser: the game kit's wasm build in Chrome for Testing, headless, on m4-mini-02 | Met. 3 passes, each in a fresh headless Chrome. The browser's own JSON is timed on the same texts as a reference row. |
| The same in a native Crystal client on macOS arm64 | Met. 3 passes on m4-mini-02. |
| End-to-end numbers from AC1's P1 and P2 cells | Met, and replaced. AC1 ran P1 and P2 in separate sessions on different droplets, so its numbers could not be compared. This card reran both at T1 on D-new, interleaved on the same three droplet pairs. AC1's own figures are quoted below for reference. |
| A table per size and place | The three tables below (time and allocation, per place). |
| Amber's documented default chosen from it, with the numbers in the guide | JSON stays the default; `docs/guides/schema-api.md` "Choosing JSON or CBOR". |

## Method

**Program.** `benchmarks/codec/cbor_json_codec_bench.cr` builds three messages: `codec_messages.cr`, 202, 2,032 and 49,993 bytes of JSON; 176, 1,841 and 41,007 bytes of CBOR. Each message's exact text and CBOR bytes are printed in every pass file as the `message` line.

Before timing, the program checks that each codec gives back exactly what it encoded.

It then times six operations:

| Operation | What it runs | Server path it stands for |
|---|---|---|
| `json_decode_tree` | `JSON.parse(text)` | Amber's schema parser for JSON bodies (`JSONParser.parse_request_body`) |
| `json_decode_typed` | `T.from_json(text)` | The house rule: incoming JSON into a `JSON::Serializable` type |
| `cbor_decode_tree` | `Amber::Schema::CBOR.decode_object(IO::Memory)` | Amber's schema parser for CBOR bodies |
| `json_encode_tree` | `Hash(String, JSON::Any)#to_json` | `respond_with` answering JSON |
| `json_encode_typed` | `T#to_json` | A Serializable response |
| `cbor_encode_tree` | `Amber::Schema::CBOR.encode(hash)` | `respond_with` answering CBOR |

Amber has no typed CBOR decoder, so CBOR has no "typed" row. The typed decode also hashes the decoded struct, so the work cannot be discarded; a probe put that hash at about 2% of the row's time.

**Timing.** Each operation runs in batches. The batch grows until one batch takes at least 0.25 s, then 7 batches of that size are timed. One pass records the median and every sample, in ns per message.

Allocation is the collector's byte count over the 7 timed batches, divided by the messages processed. wasm32's counter is one 32-bit word, so it is read before and after each batch and wraps modulo 2^32.

Each table cell gives the median of the pass medians, the range of every sample from every kept pass, and the pass count.

**Places.**
- **$4 droplet:** `s-1vcpu-512mb-10gb`, nyc1, Ubuntu, x86_64. Built by the Round 28 harness with each chain's compiler: `--release --mcpu=x86-64-v2` plus the session's `-D` flags, which the codec program ignores. D-new is crystal-alpha 1.22.3-incremental-8_2 and D-old is stock Crystal 1.22.3 (`build/*/codec-build-command.txt`). The program runs on each target before its cells, with nothing else running; `codec/pair*/target-processes.txt` shows the process list. Three passes per chain alternate which chain goes first. `/proc/stat` before and after each pass records steal; the summarizer excludes a pass whose steal averaged above 10% over the pass. That is looser than the plan's "above 10% for more than 5 s", but every pass stayed under 0.8%, so neither rule removes any.
- **macOS arm64:** m4-mini-02 (Apple M4, 16 GB, macOS), crystal-alpha `--release`, through `cluster-pool dispatch` with 2 cores reserved. Load average at start: 1.56 / 2.08 / 1.76. An 8-core pool job on the same Mac (`tap-latency`) was running during part of this window, so the Mac rows carry that noise. Their ranges are still the narrowest of any place.
- **Browser:** the same program built with the Amber game kit's wasm recipe at kit commit `b53f95db`: crystal-alpha `--target wasm32-wasi -Dwithout_iconv -Dwithout_openssl -Dwithout_mt --release`, the kit's pinned WASI SDK, wasm32 libraries and binaryen, and the kit's `--spill-pointers` guard. The kit's `verify_toolchain.rb` passed first (`build/verify_toolchain.log`). It runs in a Web Worker in the kit's pinned Chrome for Testing 158.0.8127.88, headless, at a desktop size, with no CPU throttling. The same worker then times the browser's own `JSON.parse` and `JSON.stringify` on the same texts; the browser has no allocation counter.

**End to end.** Session `ac4-202612040023`: 3 droplet pairs, 5 runs of 60 s per cell after a 15 s warmup, cells in rotating order on each pair. The cells are T1 (TLS 1.3 on Beryl) x D-new x P1 (schema JSON, 257-byte request) and P2 (schema CBOR, 223 bytes) x 16 and 256 connections, on the 1,002-route table. Calibration, exclusion rules and files are as in AC1 (`../harness/README.md`).

The P1 and P2 C16 cells were profiled with `perf`. `benchmarks/codec/codec_share_of_profile.rb` sums the decode and encode frames in each folded profile into `codec_share_of_profiles.txt`; the frames are inclusive, so a collection that starts inside the decoder counts as decoding.

## Tables per size and place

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


The tables come from `codec-summary/` (`/usr/bin/ruby benchmarks/codec/summarize_codec_runs.rb`, command below). Raw pass files: `ac4-202612040023/codec/pair*/` (droplet) and `codec-mac-m4-mini-02/` (Mac and browser).

## End to end, TLS 1.3, same droplets (`ac4-202612040023`)

| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | GC heap alloc B/req | Wire in/out B/req | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T1 D-new P1 (JSON) C16 | 15/15 | 14,237 | 11,841-16,425 | 1.020 | 4.249 | 63.5 | 16,581 | 552/320 | 43.9 (16.0-53.1) |
| T1 D-new P2 (CBOR) C16 | 15/15 | 14,849 | 13,659-16,455 | 0.964 | 4.215 | 61.4 | 14,772 | 518/302 | 36.4 (18.8-52.8) |
| T1 D-new P1 (JSON) C256 | 15/15 | 12,970 | 11,032-13,618 | 18.638 | 44.360 | 73.5 | 16,610 | 553/322 | 47.3 (42.7-48.0) |
| T1 D-new P2 (CBOR) C256 | 14/15 | 13,537 | 11,703-15,680 | 17.676 | 43.561 | 70.3 | 14,801 | 519/304 | 50.5 (47.7-52.6) |

CBOR against JSON: -3.3% CPU per request and +4.3% requests per second at 16 connections; -4.4% and +4.4% at 256.

Per pair, CPU µs per request (`summary.json`, `per_pair_median_cpu_us_per_request`):

| Connections | Payload | Pair 1 | Pair 2 | Pair 3 |
|---|---|---:|---:|---:|
| 16 | JSON | 63.5 | 61.1 | 68.0 |
| 16 | CBOR | 60.3 | 61.6 | 62.9 |
| 256 | JSON | 70.3 | 74.6 | 83.3 |
| 256 | CBOR | 63.5 | 70.7 | 75.5 |

CBOR costs less on five of the six pairs; on pair 2 at 16 connections it costs 1% more, inside that pair's run-to-run spread.

Share of a request's CPU in the body codec, from the C16 profiles (`codec_share_of_profiles.txt`): JSON decode 6.6-7.7% and encode 2.0-2.4%; CBOR decode 6.0-7.3% and encode 1.4-2.0%.

For reference, AC1's separate sessions measured the same cells on other droplets: JSON 88.1 / 91.6 µs and CBOR 72.8 / 77.3 µs at C16 / C256. Those hosts were slower, and the two payloads ran on different droplets, which is why this card reran them side by side.

Excluded run, kept in `summary.json` with its reason: `T1-Dnew-P2-C256-R1002-dnew pair2-run3`, target steal above 10% for 6 s. No codec pass was excluded.

## Predictions against results (PLAN section 9, H4)

| Prediction | Result |
|---|---|
| H4a: CBOR keeps its Round 27 lead over JSON (about 11%) with encryption on | **Fails as stated.** CBOR still leads, but by 4.3-4.4% in requests per second and 3.3-4.4% in CPU per request. TLS adds the same cost to each request whatever the body, so the codec's share of the total falls. Follow-up: F1, whose allocation fix is the codec gain left to take. |
| H4b: CBOR allocates less per request | **Holds end to end** (14.8 against 16.6 KB per request), **fails at the codec**. CBOR decode allocates more than JSON tree decode at 2 KB and 50 KB, and CBOR encode allocates more at every size. This card does not attribute where the end-to-end saving comes from. Candidates: the JSON path reads the whole body into a String first, and the JSON request is 34 bytes larger. |
| H4c: the gap grows with message size | **Fails.** CBOR's decode lead is largest at 2 KB (droplet) or 200 B (Mac) and smallest at 50 KB: 13% on the droplet, 1% on the Mac. Follow-up: F1 and F2 (the large-message cost is allocation and tree building). |

## Findings and follow-ups

- **F1 (follow-up card): CBOR codec allocation.** Read each text string once (`String.new(size) { |buffer| ... }` straight from the IO, then check UTF-8). Encode into a buffer sized from the message, with no `dup`. Sort map keys without the tuple array. Done-test: this card's `cbor_decode_tree` and `cbor_encode_tree` allocate no more than `json_decode_tree` and `json_encode_tree` at all three sizes, on the same program, while every CBOR spec stays green.
- **F2 (only if F1 leaves a gap): typed CBOR decode.** A CBOR reader that fills a struct as `JSON::Serializable` does. That would join CBOR's speed with typed JSON's allocation; today typed JSON allocates 30-82% of the CBOR tree's bytes, depending on size.
- **Browser clients:** a page should send and accept JSON. No CBOR decoder written in JavaScript was measured. The browser's own `JSON.parse` sets the bar: 0.24 µs, 1.1 µs and 36 µs at the three sizes, against 2.3 µs, 14 µs and 503 µs for CBOR in wasm.
- **The game kit:** its wasm rules talk to the page in JSON, which stays right: crossing into wasm and back costs more than the JSON parse.

## Reproduce

```sh
# Server side: one session, both chains' codec builds, then the end-to-end cells (about 55 minutes, about $0.47)
cd benchmarks/digitalocean/round28/harness
/usr/bin/ruby round28.rb session cells/AC4.json
/usr/bin/ruby analyze.rb ../AC4/<session id>

# Client side, on a Mac with the game kit's toolchain (fetch_wasm_toolchain.rb --chrome), about 6 minutes
mkdir -p kit && git -C <amber_game_kit> archive b53f95db67127fe255205dbe0e5c7be7b7c32bf8 | tar -x -C kit
/usr/bin/ruby benchmarks/codec/run_codec_on_mac.rb --kit kit --kit-commit b53f95db67127fe255205dbe0e5c7be7b7c32bf8 --out out --runs 3

# Tables
/usr/bin/ruby benchmarks/codec/summarize_codec_runs.rb benchmarks/digitalocean/round28/AC4/codec-summary \
  benchmarks/digitalocean/round28/AC4/ac4-202612040023/codec benchmarks/digitalocean/round28/AC4/codec-mac-m4-mini-02
/usr/bin/ruby benchmarks/codec/codec_share_of_profile.rb benchmarks/digitalocean/round28/AC4/ac4-202612040023/T1-Dnew-P*-C16-R1002-dnew/pair*-profile/perf.folded
```

Commits:
- The droplet session ran at `d62b1d05`. Its codec program differs from the final one only in summing allocation over the 7 timed batches instead of per batch; the counter is 64-bit on x86_64, so the numbers are identical.
- The Mac and browser runs used `2b5f7382`, recorded in their `environment.json`.
- An earlier Mac run at `237e9591` stopped at its first browser pass when wasm32's 32-bit counter wrapped. Its native passes are not used.

## Paper trail

- `ac4-202612040023/session/session.json`: droplets, prices, droplet hours, cost ($0.47) and timeline. Every run has an `environment.json`.
- `ac4-202612040023/cleanup/doctl-after.txt`: no AC4 droplet or VPC left at 01:15:59Z.
- `ac4-202612040023/build/*/`: compiler versions, build commands, link proof, `binaries.sha256` (the codec builds included, checked by hash on every target).
- `codec-mac-m4-mini-02/environment.json`: host, compiler, the kit's toolchain lock and fetch receipt, the Chrome version line, and the sha256 of the native and wasm binaries; `build/` holds the build logs and the toolchain check.
- Packet samples: `pcap_manifest.sha256` here; the gzipped captures are in vault `agent_resources/reports/amber-capacity-2026-12-03/AC4/pcaps/`.
