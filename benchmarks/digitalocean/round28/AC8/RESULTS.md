# AC8: Crystal JSON at native-like speed in WebAssembly

Card: week relay AC8 (vault plans/week-relay-2026-11-28/chunks/AC8.md). Method: METHOD.md. Every path below is relative to this folder. Every number is wasm32 time per message divided by
native arm64 time per message on m4-mini-02 (Apple M4), same program, same run. The raw files this page names (`summary.json`, `session.json`, every run folder) are in a release archive: `/usr/bin/ruby ../harness/fetch_raw_results.rb` puts them back ([where the results live](../harness/README.md#where-the-results-live)).

## The cause, in one paragraph

crystal-alpha 1.22.3-incremental-8 runs Binaryen's asyncify pass (it lets fibers switch) on every wasm32 build.
Asyncify must assume that any indirect call can switch fibers. Boehm GC's functions (collection callbacks,
finalizers) and wasi-libc's `exit` (each `atexit` handler) and stdio functions make indirect calls, and Crystal
reaches `exit` from every allocation (`GC.oom` when one fails). So asyncify instrumented every function that
allocates: 2,754 functions of the codec benchmark (asyncify-analysis/README.md). The pass also ran with no
optimization level, so its instrumentation went unoptimized. JSON paid more than CBOR because its lexer and builder
make many more small calls per byte, and every one of them carried the instrumentation; the encoder also writes
through the `IO` union, whose `IO::FileDescriptor` branch really can switch fibers, so the builder stays instrumented
and gains most from asyncify's own optimization.

## The fix (crimson-knight/crystal #132)

- `Crystal::Compiler.wasm_asyncify_removelist`: `_start`, Boehm GC's functions when a collector is linked, and
  wasi-libc's exit and stdio functions stay uninstrumented (411 functions instrumented instead of 2,754).
- The spill-and-asyncify run carries the build's level as a setting (`--optimize-level=3 --shrink-level=0` for
  `--release`), so asyncify optimizes its own instrumentation. No pass runs ahead of `--spill-pointers` (review 1
  showed an `-O3` pass there can move a pointer out of the local the spill reads).
- A finalizer now runs inside the uninstrumented collector, so `Crystal::Asyncify.run_finalizer` makes a fiber
  switch from a finalizer stop the program with a FATAL line instead of corrupting memory
  (spec/wasm32/finalizer_switch_guard.cr; WASM_GUIDE.md "Finalizers").

## Pass attribution (pass-experiment-round2, -round3; 3 runs each, same linked module)

| Variant | JSON rows (wasm / native) | CBOR rows |
|---|---|---|
| base (incremental-8) | 2.49-5.42 | 2.53-3.18 |
| C runtime left out of asyncify, no level | 0.96-3.83 (decode 0.96-1.66, encode 3.08-3.83) | 1.32-1.90 |
| plus the level as a setting (the fix) | 0.97-2.22 | 1.21-1.65 |
| `-O3` after the spill, before asyncify (root-safe alternative) | 0.97-2.29 | 1.27-1.63 |
| `-O3`, then asyncify with `asyncify-ignore-indirect` (unsafe, reference; round 2) | 1.00-2.23 | 1.20-1.63 |

Removing the C runtime fixes decode by itself; the encode rows also need asyncify's own optimization. The fix is within
5% of the unsafe ignore-indirect reference on every row (measured in different rounds).

## Profiles (pass-experiment-round3/profiles; DevTools CPU profile of the worker, 200 µs sampling)

Self-time shares, whole run (each operation runs for a fixed time, so shares compare where time goes, not totals):

| Function | base | the fix |
|---|---:|---:|
| `IO#<<(Char)` (the builder's per-character writes) | 7.10% | 3.22% |
| `JSON::Builder::Escape#write` | 8.09% | 6.34% |
| `JSON::Lexer::StringBased#consume_string` | 5.10% | 3.91% |
| `GC_mark_from` (more batches fit the same time) | 6.47% | 7.92% |

The `.cpuprofile.gz` files open in Chrome DevTools (Performance, load profile).

## Before and after (the done-test)

`before-after/`: amber `benchmarks/codec/run_codec_on_mac.rb` (the AC4 program and runner) on m4-mini-02, 3 native and 3
browser passes each, in one cluster-pool job (740 s). Before: the released crystal-alpha 1.22.3-incremental-8 builds
both programs. After: the compiler built from crimson-knight/crystal incremental-compilation with #132 at its PR head
(`before-after/CRYSTAL_COMMIT`; src identical to the merged head 52d9aecf, and spec differs only in one fixture's
comment header). Cells are medians of the three pass medians.

Every ratio divides by the native time from the **released** compiler. The after compiler also carries #126 (portable
default CPU, already on the branch), so its own native build targets the M1 baseline instead of the host; its native
rows moved by -7.1% to +1.5% except record_2kb json_decode_typed (+41%), which would have flattered that row.

| Message | Operation | Native arm64 µs (released) | wasm µs before | wasm µs after | before / native | after / native | Within 2.5x |
|---|---|---:|---:|---:|---:|---:|---|
| game_update_200b | json_decode_tree | 1.09 | 3.52 | 1.53 | 3.25 | 1.41 | yes |
| game_update_200b | json_decode_typed | 0.93 | 3.62 | 1.52 | 3.90 | 1.64 | yes |
| game_update_200b | json_encode_tree | 0.57 | 2.59 | 1.14 | 4.53 | 2.00 | yes |
| game_update_200b | json_encode_typed | 0.55 | 2.49 | 1.07 | 4.50 | 1.94 | yes |
| game_update_200b | cbor_decode_tree | 0.77 | 2.25 | 1.19 | 2.91 | 1.54 | CBOR: faster |
| game_update_200b | cbor_encode_tree | 0.48 | 1.45 | 0.68 | 3.05 | 1.44 | CBOR: faster |
| record_2kb | json_decode_tree | 6.79 | 22.66 | 9.12 | 3.34 | 1.34 | yes |
| record_2kb | json_decode_typed | 6.68 | 23.48 | 9.05 | 3.51 | 1.36 | yes |
| record_2kb | json_encode_tree | 3.57 | 15.38 | 6.50 | 4.31 | 1.82 | yes |
| record_2kb | json_encode_typed | 3.48 | 14.84 | 6.13 | 4.26 | 1.76 | yes |
| record_2kb | cbor_decode_tree | 5.31 | 14.13 | 7.89 | 2.66 | 1.49 | CBOR: faster |
| record_2kb | cbor_encode_tree | 3.38 | 8.04 | 3.87 | 2.37 | 1.14 | CBOR: faster |
| list_50kb | json_decode_tree | 211.31 | 667.27 | 274.81 | 3.16 | 1.30 | yes |
| list_50kb | json_decode_typed | 181.94 | 702.29 | 270.45 | 3.86 | 1.49 | yes |
| list_50kb | json_encode_tree | 100.35 | 534.86 | 221.82 | 5.33 | 2.21 | yes |
| list_50kb | json_encode_typed | 95.37 | 509.09 | 206.55 | 5.34 | 2.17 | yes |
| list_50kb | cbor_decode_tree | 209.72 | 502.71 | 275.35 | 2.40 | 1.31 | CBOR: faster |
| list_50kb | cbor_encode_tree | 109.22 | 292.26 | 136.11 | 2.68 | 1.25 | CBOR: faster |

Done-test: every JSON row is at most 2.5 times native at all three sizes (highest 2.21, list_50kb json_encode_tree),
and every CBOR row is faster than before (1.14-1.54 times native, from 2.37-3.05).
