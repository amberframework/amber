# Which functions asyncify instruments, and why (AC8)

Module: the codec benchmark (amber benchmarks/codec/cbor_json_codec_bench.cr) as wasm-ld linked it with
crystal-alpha 1.22.3-incremental-8 and the game kit's toolchain, before any wasm-opt pass. wasm-opt: Binaryen 126
(the kit's pinned binaryen). Each count is the number of `can change the state` lines that
`wasm-opt linked.wasm --asyncify --pass-arg=asyncify-imports@env.crystal_asyncify_switch --pass-arg=asyncify-verbose
--pass-arg=asyncify-removelist@<list>` prints, which is the number of functions asyncify instruments.

| removelist | functions instrumented |
|---|---:|
| `_start` (crystal-alpha incremental-8) | 2,754 |
| `_start,GC_*` | 2,308 |
| `_start,GC_*,alloc_mark_stack,block_unmap_inner,__stdio_exit,__uflow,__toread,__fwritex,fwrite,vfprintf` | 2,292 |
| `_start,GC_*,alloc_mark_stack,block_unmap_inner,__funcs_on_exit,__stdio_exit,__uflow,__toread,__fwritex,fwrite,vfprintf` (the fix) | 411 |
| `_start` with `asyncify-ignore-indirect` (reference only: unsafe, a Proc may switch fibers) | 349 |

`initial-scan-roots-base.txt` lists the 55 functions asyncify marks on its first scan (each holds an indirect
call or calls the switch import directly); every other instrumented function is a caller of one of them.
40 are Boehm GC's `GC_*`; the rest are wasi-libc's exit and stdio functions, `alloc_mark_stack` and
`block_unmap_inner` (Boehm, without the prefix), and a handful of Crystal functions with Proc calls
(`Crystal.once`, the `GC.before_collect` block, the benchmark's `MeasureOperationCost#perform`), which stay
instrumented. `exit` reaches `__funcs_on_exit` (an indirect call to each `atexit` handler), and Crystal reaches `exit` from every
allocation: when `GC_malloc` returns null, Crystal calls `GC.oom`, which calls `exit`. So with only `GC_*` removed, every
function that allocates (and so every `raise`, which allocates its exception) stays instrumented through `exit`; that one
name accounts for most of the drop from 2,292 to 411 (verbose lines: `*GC::oom<UInt32>:NoReturn can change the state due to exit`,
`exit can change the state due to __funcs_on_exit`, `*raise<Exception>:NoReturn can change the state due to *GC::oom<UInt32>:NoReturn`).
`asyncify-verbose-base.txt.gz` is the full verbose output for the first row.
