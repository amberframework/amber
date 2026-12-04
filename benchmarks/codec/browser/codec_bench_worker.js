// AC4 browser cell. Runs the wasm32 build of cbor_json_codec_bench.cr (a WASI
// command) inside this worker, then times the browser engine's own
// JSON.parse and JSON.stringify on the very same message texts. Every output
// line goes back to the page as one JSON object.
//
// The WASI imports follow the game kit's rules_loader.js shim, plus argv so
// the program gets its --place, --sample-seconds and --samples.

class ProcessExit {
  constructor(code) { this.code = code; }
}

function wasiImports(memoryRef, listOfArguments, onText) {
  const view = () => new DataView(memoryRef.memory.buffer);
  const encoder = new TextEncoder();
  const decoder = new TextDecoder();
  const listOfEncodedArguments = listOfArguments.map((argument) => encoder.encode(argument + "\0"));
  return {
    args_sizes_get: (countPtr, sizePtr) => {
      view().setUint32(countPtr, listOfEncodedArguments.length, true);
      view().setUint32(sizePtr, listOfEncodedArguments.reduce((total, bytes) => total + bytes.length, 0), true);
      return 0;
    },
    args_get: (argvPtr, bufferPtr) => {
      let offset = bufferPtr;
      listOfEncodedArguments.forEach((bytes, index) => {
        view().setUint32(argvPtr + index * 4, offset, true);
        new Uint8Array(memoryRef.memory.buffer, offset, bytes.length).set(bytes);
        offset += bytes.length;
      });
      return 0;
    },
    environ_get: () => 0,
    environ_sizes_get: (countPtr, sizePtr) => { view().setUint32(countPtr, 0, true); view().setUint32(sizePtr, 0, true); return 0; },
    clock_res_get: (_id, outPtr) => { view().setBigUint64(outPtr, 1000n, true); return 0; },
    clock_time_get: (id, _precision, outPtr) => {
      // Realtime (0) answers wall time; every other clock answers performance.now().
      const nanoseconds = id === 0 ? BigInt(Date.now()) * 1000000n : BigInt(Math.round(performance.now() * 1e6));
      view().setBigUint64(outPtr, nanoseconds, true);
      return 0;
    },
    fd_close: () => 0,
    fd_fdstat_get: () => 0,
    fd_fdstat_set_flags: () => 0,
    fd_prestat_get: () => 8,
    fd_prestat_dir_name: () => 28,
    fd_seek: () => 0,
    fd_read: () => 0,
    fd_pread: () => 0,
    fd_write: (fd, iovs, count, writtenPtr) => {
      const dv = view();
      let total = 0;
      let text = "";
      for (let i = 0; i < count; i++) {
        const ptr = dv.getUint32(iovs + i * 8, true);
        const len = dv.getUint32(iovs + i * 8 + 4, true);
        text += decoder.decode(new Uint8Array(memoryRef.memory.buffer, ptr, len));
        total += len;
      }
      onText(fd, text);
      dv.setUint32(writtenPtr, total, true);
      return 0;
    },
    path_open: () => 76,
    poll_oneoff: () => 0,
    proc_exit: (code) => { throw new ProcessExit(code); },
    random_get: (ptr, len) => { crypto.getRandomValues(new Uint8Array(memoryRef.memory.buffer, ptr, len)); return 0; },
    sched_yield: () => 0,
  };
}

// Same batching as MeasureOperationCost in the Crystal program: grow the batch
// to at least sampleSeconds, then time sampleCount batches of that size.
function measureOperation(operation, sampleSeconds, sampleCount) {
  let checksum = 0;
  let iterations = 1;
  for (;;) {
    const started = performance.now();
    for (let i = 0; i < iterations; i++) checksum += operation();
    const elapsedSeconds = (performance.now() - started) / 1000;
    if (elapsedSeconds >= sampleSeconds || iterations >= 1 << 26) break;
    const grown = elapsedSeconds > 0 ? Math.ceil(iterations * sampleSeconds / elapsedSeconds * 1.1) : iterations * 10;
    iterations = Math.min(Math.max(grown, iterations * 2), 1 << 26);
  }
  const listOfNs = [];
  for (let sample = 0; sample < sampleCount; sample++) {
    const started = performance.now();
    for (let i = 0; i < iterations; i++) checksum += operation();
    listOfNs.push((performance.now() - started) * 1e6 / iterations);
  }
  const sorted = [...listOfNs].sort((a, b) => a - b);
  const middle = Math.floor(sorted.length / 2);
  const median = sorted.length % 2 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2;
  return { iterations, listOfNs, median, checksum };
}

self.onmessage = async (event) => {
  const { wasmUrl, place, sampleSeconds, sampleCount } = event.data;
  const listOfLines = [];
  let pending = "";
  const emit = (line) => { listOfLines.push(line); self.postMessage({ kind: "line", line }); };
  const onText = (fd, text) => {
    if (fd !== 1) { self.postMessage({ kind: "stderr", text }); return; }
    pending += text;
    let newline;
    while ((newline = pending.indexOf("\n")) >= 0) {
      const raw = pending.slice(0, newline);
      pending = pending.slice(newline + 1);
      if (raw.trim()) emit(JSON.parse(raw));
    }
  };
  try {
    const bytes = await (await fetch(wasmUrl)).arrayBuffer();
    const memoryRef = { memory: null };
    const listOfArguments = ["codec_bench", `--place=${place}`, `--sample-seconds=${sampleSeconds}`, `--samples=${sampleCount}`];
    // A build without the asyncify layer (an AC8 pass experiment) still imports the
    // crystal_* fiber helpers from env. `_start` asks crystal_get_state once the
    // program returns, so that one answers 0 (Normal: no unwind in progress); every
    // other helper switches fibers and stops the program with an error. In AC8 the
    // codec program still trapped in such builds ("table index is out of bounds"),
    // so the experiment's default variants all keep asyncify.
    const envImports = new Proxy({}, {
      get: (_target, name) => name === "crystal_get_state"
        ? () => 0
        : () => { throw new Error(`env.${String(name)} called in a build without fiber support`); },
    });
    const { instance } = await WebAssembly.instantiate(bytes, { wasi_snapshot_preview1: wasiImports(memoryRef, listOfArguments, onText), env: envImports });
    memoryRef.memory = instance.exports.memory;
    try {
      instance.exports._start();
    } catch (error) {
      if (!(error instanceof ProcessExit) || error.code !== 0) throw error;
    }

    // The browser engine's own JSON on the same texts: what a page that never
    // loads wasm would pay.
    const jsPlace = place.replace(/wasm32$/, "") + "javascript";
    emit({ line: "environment", place: jsPlace, user_agent: navigator.userAgent, sample_seconds: sampleSeconds, samples: sampleCount });
    let checksum = 0;
    for (const message of listOfLines.filter((line) => line.line === "message")) {
      const text = message.json_text;
      const value = JSON.parse(text);
      const cborBytes = message.cbor_hex.length / 2;
      const listOfOperations = [
        ["json_decode_tree", () => Object.keys(JSON.parse(text)).length],
        ["json_encode_tree", () => JSON.stringify(value).length],
      ];
      for (const [operationName, operation] of listOfOperations) {
        const result = measureOperation(operation, sampleSeconds, sampleCount);
        checksum += result.checksum;
        emit({
          line: "measurement", place: jsPlace, message: message.message, operation: operationName,
          json_bytes: new TextEncoder().encode(text).length, cbor_bytes: cborBytes,
          iterations_per_sample: result.iterations, median_ns_per_operation: Math.round(result.median * 10) / 10,
          list_of_ns_per_operation: result.listOfNs.map((ns) => Math.round(ns * 10) / 10), allocated_bytes_per_operation: null,
        });
      }
    }
    emit({ line: "done", place: jsPlace, checksum });
    self.postMessage({ kind: "finished" });
  } catch (error) {
    const description = error instanceof ProcessExit ? `the wasm program exited with code ${error.code}` : String(error && error.stack || error);
    self.postMessage({ kind: "failed", error: description });
  }
};
