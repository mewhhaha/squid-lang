// Cost experiment only. Each concurrent invocation owns a separate Wasm
// instance. The caller publishes neither output until both copies complete.
import assert from "node:assert/strict";
import { once } from "node:events";
import { Worker, isMainThread, parentPort, workerData } from "node:worker_threads";
import { loadGuest } from "../../tests/cli/instance.mjs";

const { guest, packet, memory } = loadGuest(workerData ?? process.argv[2]);

function axis(name, flags, output) {
  guest["squid:reset"](0);
  try {
    const ptr = guest[name](packet(flags));
    const length = new DataView(memory.buffer).getUint32(ptr, true);
    assert.equal(length, flags.length);
    output.set(new Float32Array(memory.buffer, ptr + 4, length));
  } finally {
    guest["squid:finish_invocation"]();
  }
}

if (!isMainThread) {
  parentPort.on("message", ({ flags, ys }) => {
    axis("vertical", flags, ys);
    parentPort.postMessage(true);
  });
} else {
  const worker = new Worker(new URL(import.meta.url), { workerData: process.argv[2] });
  try {
    for (const n of [63, 1024, 16384, 65536, 262144]) {
      const flags = new Uint8Array(new SharedArrayBuffer(n)).fill(1);
      const output = new SharedArrayBuffer(8 * n);
      const xs = new Float32Array(output, 0, n);
      const ys = new Float32Array(output, n * 4, n);
      const samples = [[], []];
      const count = Math.max(2, Math.min(128, Math.floor(200000 / n)));
      for (let r = 0; r < 36; ++r) {
        for (const parallel of [r % 2, 1 - r % 2]) {
          const start = performance.now();
          for (let i = 0; i < count; ++i) {
            if (parallel) {
              const done = once(worker, "message");
              worker.postMessage({ flags, ys });
              axis("horizontal", flags, xs);
              await done;
            } else {
              axis("horizontal", flags, xs);
              axis("vertical", flags, ys);
            }
          }
          if (r >= 5) samples[parallel].push((performance.now() - start) * 1000 / count);
          for (let i = 0; i < n; ++i) {
            assert.equal(xs[i], i + 2);
            assert.equal(ys[i], i + 3);
          }
        }
      }
      console.log(n, ...samples.map(xs => xs.sort((a, b) => a - b)[15].toFixed(2)));
    }
  } finally {
    await worker.terminate();
  }
}
