import assert from "node:assert/strict";
import { loadGuest } from "./instance.mjs";

const [mode, module, escape, partial, ranged, misaligned] = process.argv.slice(2);
const { invoke, memory } = loadGuest(module);
if (mode === "spark") {
  assert.deepEqual(invoke("main", 0, Uint8Array), new Uint8Array());
  let warm;
  for (const n of [1, 10000]) {
    const expected = Uint8Array.from({ length: 256 }, (_, j) => n - 1 + (j >> 4) + (j & 15));
    assert.deepEqual(invoke("main", n, Uint8Array), expected);
    if (n === 1) warm = memory.buffer.byteLength;
  }
  assert.deepEqual(invoke("guarded", 10000, Uint8Array), invoke("main", 9999, Uint8Array));
  assert.equal(memory.buffer.byteLength, warm);
  assert.deepEqual([...invoke("resize", 4, Uint32Array)], [102, 103, 104, 202, 203, 204]);
  assert.deepEqual([...invoke("reverse", 3, Uint32Array)], [4, 3, 2, 1]);
} else if (mode === "owners") {
  let size;
  for (let i = 0; i < 80; ++i) {
    const out = invoke("main", 4096, Uint32Array);
    assert.equal(out.length, 8192);
    assert.equal(out[7], 79612);
    if (i === 2) size = memory.buffer.byteLength;
    if (i > 2) assert.equal(memory.buffer.byteLength, size);
  }
} else {
  const observe = loadGuest(escape);
  const unsafe = loadGuest(partial);
  const range = loadGuest(ranged);
  const offset = loadGuest(misaligned);
  assert.throws(() => offset.invoke("blocks_of_eight", new Float32Array(8)), WebAssembly.RuntimeError);
  for (let n = 0; n <= 17; ++n) {
    const a = new Float32Array(n).fill(1);
    assert.equal(invoke("blocks_of_eight", a), n >> 3);
    assert.equal(range.invoke("blocks_of_eight", a), n >> 3);
    if (n % 8) assert.throws(() => unsafe.invoke("blocks_of_eight", a), WebAssembly.RuntimeError);
    else assert.equal(unsafe.invoke("blocks_of_eight", a), n >> 3);
  }

  const f = Math.fround;
  for (const values of [
    [0.1, 0.2, 0.3, 0.4, 0], [-0, 0, -0, -0, -0],
    [0.25, -(2 ** 25), 0.5, 0, 2 ** 25], [Infinity, -Infinity, 1, 2, 0],
  ]) {
    const v = Float32Array.from(values);
    let sum = v[4];
    let word = 0;
    for (let i = 0; i < 4; ++i) {
      sum = f(sum + v[i]);
      word |= Math.min(255, f(f(Math.abs(sum) * 255) + 0.5)) << (8 * i);
    }
    assert.equal(invoke("main", v), word);
  }
  for (const bits of [0x7fa12345, 0xffc56789]) {
    const v = Uint32Array.of(bits, 0, 0, 0, 0);
    assert.equal(invoke("main", v), 0);
    assert.equal(observe.invoke("main", v), 0x7fc00000);
  }
}
