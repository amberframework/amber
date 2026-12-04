# AC8 method

**Program.** The AC4 codec benchmark, unchanged: amber `benchmarks/codec/cbor_json_codec_bench.cr` (three messages:
202 B, 2,032 B and 49,993 B of JSON; six operations; batches grown to the sample time, then timed; median per pass).

**Place.** m4-mini-02 (Apple M4, 16 GB, macOS 27.2.1), through `cluster-pool dispatch --on m4-mini-02`. Native rows:
the same program built `crystal-alpha build --release`, run as a process. wasm rows: the game kit's wasm recipe
(`--target wasm32-wasi -Dwithout_iconv -Dwithout_openssl -Dwithout_mt --release`, the kit's pinned WASI SDK, wasm32
libraries and Binaryen 126), run in a Web Worker in the kit's pinned Chrome for Testing 158, headless, one fresh
browser per run.

**Pass experiment** (`benchmarks/codec/wasm_pass_experiment.rb`). The program is built once; a `wasm-opt` stand-in
first on the PATH keeps the module wasm-ld linked, before any pass. Every variant starts from that same file and runs
its own list of `wasm-opt` and `wasm-merge` steps, so the only difference between two variants is the pass list.
`base` is exactly what crystal-alpha 1.22.3-incremental-8 runs; its output matches the compiler's own byte for byte
(`variants.json`, `compiler_output`).

**Profiles** (`benchmarks/codec/wasm_cpu_profile.rb`). A variant is built again with `-g` on every step so the module
keeps its name section, then run with the DevTools profiler attached to the worker before its first instruction
(`Target.setAutoAttach` with `waitForDebuggerOnStart`, `Profiler.start`, `Runtime.runIfWaitingForDebugger`), sampling
every 200 µs for the whole run. Self time is summed per function name.
