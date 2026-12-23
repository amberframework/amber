# Round 28, card AC7: CBOR with one copy per value, and typed CBOR

Plan: vault `agent_resources/plans/amber-capacity-2026-12-03/PLAN.md` (sections 2-4 and 10) and card `plans/week-relay-2026-11-28/chunks/AC7.md`. AC4's follow-ups F1 (CBOR allocation) and F2 (typed CBOR decode). Run on 2026-12-04: the server side on DigitalOcean nyc1 (session `ac7-202612040429`), the client side on m4-mini-02 (Mac mini M4), both at amber commit `274b5c3c`. The raw files this page names (`summary.json`, `session.json`, every run folder) are in a release archive: `/usr/bin/ruby ../harness/fetch_raw_results.rb` puts them back ([where the results live](../harness/README.md#where-the-results-live)).

## Result

1. **Amber's CBOR codec now allocates less than its JSON path at every size, in every place measured.** On the $4 droplet (crystal-alpha), decoding into a `JSON::Any` tree allocates 1,808, 10,320 and 324,066 bytes for the 202-byte update, the 2 KB record and the 50 KB list. AC4 measured 2,016, 12,688 and 455,314 bytes, and JSON takes 2,624, 12,064 and 346,561. Encoding allocates 288, 2,144 and 41,105 bytes, down from 1,264, 9,312 and 283,346; JSON takes 928, 6,960 and 132,114.
2. **CBOR got faster on the droplet too.** Tree decode takes 2.48, 16.5 and 545 µs, against 2.73, 18.1 and 645 µs in AC4. Tree encode takes 0.98, 4.82 and 195 µs, against 1.76, 9.28 and 336 µs. CBOR decode now leads JSON decode by 31%, 26% and 24% at the three sizes on D-new.
3. **Typed CBOR (`Amber::Schema::CBOR::Serializable`) is new.** It decodes a struct field by field, with no `JSON::Any` tree in between. On the droplet it takes 1.19, 7.28 and 224 µs, against 3.19, 19.0 and 530 µs for `JSON::Serializable`: 2.4 to 2.7 times faster. It allocates 416, 2,624 and 114,785 bytes, against 1,648, 6,464 and 138,754. Typed CBOR encode takes 0.36, 2.60 and 71 µs.
4. **End to end at TLS 1.3, the CBOR and COSE request cells both allocate under AC4's 14.8 KB per request.** P2 (schema CBOR) allocates 13,749 bytes per request and P3 (COSE) 14,453 bytes. The first AC7 session, before the COSE changes, measured P3 at 15,753 bytes. That is why COSE now seals and opens without a cipher object, reads its header fields into the stack, and keeps small plaintexts and ciphertexts on the stack, wiped after use.
5. **The browser's own `JSON.parse` still wins in a web page.** Chrome decodes the 50 KB list in 35 µs, against 328 µs for typed CBOR in the game kit's wasm build. AC4's advice stands: a page speaks JSON.

## Done-test (card AC7)

| Requirement | Status |
|---|---|
| At all three sizes, on the droplet and on the Mac, `cbor_decode_tree` and `cbor_encode_tree` allocate no more than `json_decode_tree` and `json_encode_tree` | Met on both droplet chains, the Mac and the browser's wasm build (allocation tables below). |
| `cbor_decode_typed` allocates no more than `json_decode_typed`, and runs faster | Met in every place and at every size: 2.2 to 4.0 times faster. |
| Every existing CBOR and COSE spec plus the new specs pass in the full suite | Met. The full suite at `ab64b1be` gives 3,363 examples, 0 failures and 8 errors. The 8 errors are the UNIX-socket specs, which fail only because the pool's folder path is longer than macOS's 103-byte socket limit. Those files pass on the laptop (47 examples, 0 errors). Evidence: vault `reports/amber-capacity-2026-12-03/AC7/specs/`. |
| The P2 and P3 cells' allocation per request is at or below AC4's 14.8 KB for P2 | Met: P2 13,749 B, P3 14,453 B. |
| RESULTS.md has before and after tables, and section 10's paper trail is complete | This file; paper trail below. |

## Before and after, $4 droplet, crystal-alpha (D-new)

Allocated bytes per message. Before is AC4 (`../AC4/RESULTS.md`, same program, same messages); after is this card.

| Message | CBOR decode (tree), before | after | JSON decode (tree) | CBOR encode (tree), before | after | JSON encode (tree) | CBOR decode (typed), new | JSON decode (typed) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 202-byte update | 2,016 | 1,808 | 2,624 | 1,264 | 288 | 928 | 416 | 1,648 |
| 2 KB record | 12,688 | 10,320 | 12,064 | 9,312 | 2,144 | 6,960 | 2,624 | 6,464 |
| 50 KB list | 455,314 | 324,066 | 346,561 | 283,346 | 41,105 | 132,114 | 114,785 | 138,754 |

Time per message, microseconds, median of 9 passes. These are different droplets from AC4's, so compare the ratios within each session as well as the raw times.

| Message | CBOR decode (tree), before | after | JSON decode (tree), after | CBOR encode (tree), before | after | CBOR decode (typed), new | JSON decode (typed), after |
|---|---:|---:|---:|---:|---:|---:|---:|
| 202-byte update | 2.73 | 2.48 | 3.61 | 1.76 | 0.98 | 1.19 | 3.19 |
| 2 KB record | 18.1 | 16.5 | 22.4 | 9.28 | 4.82 | 7.28 | 19.0 |
| 50 KB list | 645 | 545 | 718 | 336 | 195 | 224 | 530 |

## Before and after, Mac mini M4 (macOS arm64, crystal-alpha)

| Message | CBOR decode (tree), before | after | JSON decode (tree) | CBOR encode (tree), before | after | JSON encode (tree) | CBOR decode (typed), new | JSON decode (typed) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 202-byte update | 1,984 B | 1,776 B | 2,592 B | 1,264 B | 288 B | 928 B | 416 B | 1,648 B |
| 2 KB record | 12,720 B | 10,384 B | 12,064 B | 10,608 B | 2,816 B | 5,536 B | 2,720 B | 6,496 B |
| 50 KB list | 448,543 B | 317,296 B | 339,792 B | 283,968 B | 41,104 B | 132,736 B | 116,080 B | 140,048 B |

## What changed in the code

- **The reader builds each text string once.** `Reader#read_text_after` fills `String.new(length)` straight from the IO, then checks UTF-8. AC4's version read into a `Bytes` and then copied it into a `String`. A text past 64 KiB still arrives in chunks, so memory grows with the bytes that arrive, not with the declared length. Fixed-width arguments and floats are read into a buffer inside the reader.
- **Map keys are pooled after the first 16.** This matches Crystal's own JSON lexer, which pools object keys. The 50 KB list repeats the same keys in every record, and without pooling CBOR still allocated more than JSON there (382 against 340 KB on the laptop before pooling; vault `reports/amber-capacity-2026-12-03/AC7/allocation-check/laptop-before-key-pool.jsonl`, and `laptop-key-pool-after-16-keys.jsonl` for the next run of the same benchmark, with pooling).
- **Encode is sized first.** `CBOR.encoded_size` works out the exact length, and `CBOR.encode` writes once into a buffer of that size through a small `ByteWriter`, with no `IO::Memory` growth and no `dup`.
- **Map keys are sorted without the tuple array.** A map already in order is walked as it is; up to 32 keys are sorted on the stack; larger maps are sorted in place.
- **`respond_with` writes CBOR and COSE straight to the response.** It sends a Content-Length worked out in advance. A NaN or infinity raises while the response is being sized, before any byte is written.
- **Typed CBOR is new:** `Amber::Schema::CBOR::Serializable` (`src/amber/schema/cbor/serializable.cr`, `typed_values.cr`).
  - It keeps every bound and rejection of the tree reader, and rejects duplicate keys, known or unknown.
  - It reads the field options a `JSON::Serializable` type already carries: `key`, `ignore`, `ignore_serialize` (evaluated at run time, as JSON does), `ignore_deserialize`, `emit_null`, `Options(emit_nulls)`, `Strict` and `after_initialize`. So one struct hides and renames the same fields in both formats.
  - It refuses `converter`, `root`, `presence`, `Unmapped` and 128-bit integers at compile time.
  - Its encoder writes byte-for-byte what the tree encoder writes for the same data.
- **`Amber::Schema::Definition` has no typed JSON path**, so the card's "wherever they have a typed JSON one" covers no schema class. Its contracts still validate through `Hash(String, JSON::Any)`.
- **COSE.** Sealing and opening call Beryl's key-direct ChaCha20-Poly1305 construction.
  - It runs inside the processor's data-independent timing mode, reveals the verdict through Beryl's declassification, and wipes with `SecretWiping`, exactly as Beryl's own `AuthenticatedEncryption` does.
  - Amber's own protected header is compared as bytes. Any other valid encoding of `{1: 24}` is checked by structure and authenticated as received.
  - The key id and nonce are read into the stack. Plaintexts and ciphertexts up to 1 KiB stay on the stack and are wiped after use (`COSE.decrypt_object`, `COSE.seal_object`).
  - The wire format is unchanged. Messages sealed by v2-dev open (fixture `spec/fixtures/cose/encrypt0_from_v2_dev.txt`), the old code opens messages the new code seals, and `Encrypt0Message#to_bytes` rebuilds v2-dev's bytes exactly from the same nonce and ciphertext.

## Method

As in AC4 (`../AC4/RESULTS.md`, "Method"): the same program (`benchmarks/codec/cbor_json_codec_bench.cr`, now with `cbor_decode_typed` and `cbor_encode_typed` rows), the same messages, batches calibrated to at least 0.25 s, 7 timed batches per pass, and allocation from the collector's byte count. Before timing, the program checks that the typed CBOR encoding equals the tree encoding and that each codec round-trips.

- **$4 droplet:** session `ac7-202612040429` ran three droplet pairs, with three codec passes per chain on each target (9 passes per cell), then the end-to-end cells.
  - Cells: T1 (TLS 1.3 on Beryl), D-new, P2 (schema CBOR) and P3 (COSE), 16 connections, the 1,002-route table, 5 runs of 60 s after a 15 s warmup.
  - Load generator: `s-8vcpu-16gb-amd`. AC4 used `s-8vcpu-16gb-intel`, but DigitalOcean answered "Size is not available in this region" for it in nyc1 twice that morning (04:20Z and 04:29Z), and the Intel calibration size was not offered either. The target size is unchanged.
  - Calibration reached 43,436, 47,367 and 42,219 requests per second against the 4-vCPU responder, about three times what the $4 target reaches.
- **Mac and browser:** `benchmarks/codec/run_codec_on_mac.rb --card AC7` on m4-mini-02 through `cluster-pool dispatch`, 3 native passes and 3 browser passes, game kit commit `b53f95db`.
- **Code after the measured commit:** the review fixes after `274b5c3c` (`56f53227`, `ab64b1be`) change typed CBOR's annotation handling, how it reads keys over 64 bytes, and doc comments. None of them is on a path these messages exercise. A laptop run of the same program at `56f53227` gave the same allocation counts to within a few bytes (vault `reports/amber-capacity-2026-12-03/AC7/allocation-check/`).

## End to end, TLS 1.3, same droplets (`ac7-202612040429`)

| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | GC heap alloc B/req | Wire in/out B/req | Peak RSS MiB, median (range) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| T1 D-new P2 (CBOR) C16 | 14/15 | 13,288 | 10,073-16,418 | 0.987 | 4.027 | 71.7 | 13,749 | 518/302 | 18.9 (16.0-19.2) |
| T1 D-new P3 (COSE) C16 | 15/15 | 12,100 | 10,605-15,769 | 1.118 | 4.272 | 79.4 | 14,453 | 577/438 | 18.9 (18.6-19.2) |

- **Exclusion:** one run was excluded, and `summary.json` keeps the reason: `T1-Dnew-P2-C16-R1002-dnew pair1-run4`, target steal above 10% for 11 s.
- **Not comparable:** CPU per request and requests per second come from different droplets and a different load generator than AC4's, so they are not a before-and-after measure. Allocation per request is a count and does not depend on the host.
- **Codec share:** in the P2 profiles (`../../../codec/codec_share_of_profile.rb`), CBOR decode is 5.2-5.5% of a request's CPU and encode 1.4-1.5%. AC4 measured 6.0-7.3% and 1.4-2.0%.

The first session, `ac7-202612040327` (code at `8ecd687c`), is kept as the record from before the COSE changes. P2 measured 13,753 B per request and P3 15,753 B. Its hosts had heavy steal (7,360 requests per second for P2), so its time figures are not used.

## Predictions against results

| Prediction (card AC7 and AC4's F1 and F2) | Result |
|---|---|
| F1: reading each string once, sizing the encode buffer and sorting keys in place bring CBOR's allocation to or below JSON's | **Holds**, with one addition. At 50 KB the reader also needed key pooling, the way Crystal's JSON lexer pools object keys, before decode fell below JSON (382 to 317 KB on the laptop; the allocation-check files named above). |
| F2: typed CBOR joins CBOR's speed with typed JSON's allocation | **Holds, and goes further.** Typed CBOR allocates 17-76% less than typed JSON and decodes 2.2-4.0 times faster, across every place and size. |
| P2 and P3 at or below 14.8 KB per request | **Holds** after the COSE changes. Before them, P3 was 15,753 B. |

## Reproduce

```sh
# Server side: one session, both chains' codec builds, then P2 and P3 at T1 (about 40 minutes, about $0.33)
cd benchmarks/digitalocean/round28/harness
/usr/bin/ruby round28.rb session cells/AC7.json
/usr/bin/ruby analyze.rb ../AC7/<session id>

# Re-analyzing the measured session (<vault> is the remote_sync_vault folder): fetch the raw results, then restore its packet samples from the vault
# (analyze.rb excludes a run whose sample is missing), then check them against the manifest.
/usr/bin/ruby fetch_raw_results.rb
cd ../AC7
for f in $(cd <vault>/agent_resources/reports/amber-capacity-2026-12-03/AC7/pcaps && find ac7-202612040429 -name '*.gz'); do
  gunzip -c <vault>/agent_resources/reports/amber-capacity-2026-12-03/AC7/pcaps/$f > ${f%.gz}
done
grep ac7-202612040429 pcap_manifest.sha256 | shasum -a 256 -c
/usr/bin/ruby ../harness/analyze.rb ac7-202612040429
cd ../../../..   # back to the repository root

# Client side, on a Mac with the game kit's toolchain (fetch_wasm_toolchain.rb --chrome), about 8 minutes
mkdir -p kit && git -C <amber_game_kit> archive b53f95db67127fe255205dbe0e5c7be7b7c32bf8 | tar -x -C kit
/usr/bin/ruby benchmarks/codec/run_codec_on_mac.rb --kit kit --kit-commit b53f95db67127fe255205dbe0e5c7be7b7c32bf8 --out out --runs 3 --card AC7

# Tables
/usr/bin/ruby benchmarks/codec/summarize_codec_runs.rb benchmarks/digitalocean/round28/AC7/codec-summary \
  benchmarks/digitalocean/round28/AC7/ac7-202612040429/codec benchmarks/digitalocean/round28/AC7/codec-mac-m4-mini-02
```

## Paper trail (PLAN section 10)

1. **Environment:** every run has an `environment.json` (`ac7-202612040429/**/environment.json`, `codec-mac-m4-mini-02/environment.json`).
2. **Raw outputs:** `load.json`, `cpu.json`, `alloc.json`, `wire.json`, `smaps.tsv` and `gc.tsv` per run, `perf.folded` and `perf.svg` per profile, and codec pass files under `ac7-202612040429/codec/pair*/` and `codec-mac-m4-mini-02/`.
3. **Scripts:** the scripts are in this repository at the session's commit, and the commands above reproduce every table.
4. **Results:** this file.
5. **Independent reviews:** five, all kept in the vault's `reports/amber-capacity-2026-12-03/AC7/`. Review 5 names head `ab64b1be` with 0 MAJOR and 0 MINOR; reviews 1-4 found 4, 4, 2 and 1 MAJOR, each fixed with a spec.
6. **Droplets:** `ac7-202612040429/session/session.json` holds the droplets, prices, droplet hours, cost ($0.33) and timeline. `cleanup/` records that no AC7 droplet or VPC was left at 05:06:01Z. The two sessions that failed on the unavailable size made no droplets that lived past their own cleanup (cost about $0).
7. **Decision log:** a line in the vault's `agent_resources/decision_log.md`.
8. **Captures and binaries:** `pcap_manifest.sha256` here; the gzipped captures are in the vault's `reports/amber-capacity-2026-12-03/AC7/pcaps/`. The Mac and wasm binaries are in `.../AC7/binaries/`, and their sha256 values are in each `build/binaries.sha256`.

## Full codec tables (both chains, Mac, browser)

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

