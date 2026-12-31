// Positive controls for the scalar rules and the deliberate deletion.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const [dir, runs = "15"] = process.argv.slice(2);
const size = 1 << 20;
const some = new Set([1, 3, 4, 5, 6, 9, 11, 13, 14, 15, 16, 17, 18, 19, 23, 25, 30, 33, 34, 35, 38, 46, 50, 55, 57]);
let mapped = 0, filtered = 0, shaped = 0;
for (let i = 0; i < size; i++) {
  mapped = (mapped + 2 * (Math.imul(i, i) + size)) >>> 0;
  filtered += +(((Math.imul(i, 1664525) + 1013904223) & 7) < 3);
  const tag = Math.imul(i, 2654435761) >>> 25;
  if (tag <= 70) shaped += tag + (some.has(tag) ? tag + 1 : 0);
}
for (const [file, name, expected] of [
  ["clock", "exact", size], ["clock", "twice", size],
  ["filtered_count", "filtered_count", filtered], ["mapped_sum", "mapped_sum", mapped],
  ["shapes", "shapes", shaped],
]) {
  const tags = ["stock", "four", file === "shapes" ? "no-cases" : "cut"];
  const cases = {};
  for (const tag of tags) {
    const mod = new WebAssembly.Module(readFileSync(join(dir, tag + "-" + file + ".wasm")));
    const instantiate = () => new WebAssembly.Instance(mod).exports;
    const run = (g, n) => {
      const result = g[name](n) >>> 0;
      g["squid:finish_invocation"]();
      return result;
    };
    if (file === "clock") {
      const limit = name === "exact" ? 1 << 23 : 1 << 22;
      assert.equal(run(instantiate(), limit), limit);
      assert.throws(() => run(instantiate(), limit + 1), WebAssembly.RuntimeError);
      assert.throws(() => instantiate().discarded(1), /divide by zero/);
    }
    const g = instantiate();
    assert.equal(run(g, size), expected);
    // Amortize timer resolution for the guard-only bodies.
    const batch = tag === "four" && file === "clock" ? 100000 : 3;
    cases[tag] = round => {
      const start = process.hrtime.bigint();
      let value = 0;
      for (let k = 0; k < batch; k++) value += run(g, size);
      const ns = Number(process.hrtime.bigint() - start);
      assert.equal(value, expected * batch);
      console.log(JSON.stringify({name, tag, round, size, expected, ns, batch}));
    };
  }
  for (let i = -4; i < Number(runs); i++) {
    const at = (i + 6) % tags.length;
    const order = tags.slice(at).concat(tags.slice(0, at));
    for (const tag of i % 2 ? order.reverse() : order) cases[tag](i);
  }
}
