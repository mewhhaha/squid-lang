import { readFileSync } from "node:fs";
import assert from "node:assert/strict";

const order = process.argv.slice(2);
const sizes = [0, 1, 4, 8, 16, 32, 64, 128, 224, 225];
const results = {};
for (const n of sizes) results[n] = Object.fromEntries(order.map(name => [name, []]));

function expected(n) {
  if (n > 224) return 10;
  return 42 + 224 - n;
}

const variants = order.map(name => {
  const module = new WebAssembly.Module(readFileSync(name + ".wasm"));
  const { run } = new WebAssembly.Instance(module).exports;
  for (let i = 0; i < 4096; i++) assert.equal(run(i % 256), expected(i % 256));
  return run;
});

// Shorter loops get more calls so the timer can resolve each sample.
for (let round = -4; round < 6; round++) {
  for (const n of sizes) {
    const reps = Math.floor(10000000 / (n + 12));
    for (let i = 0; i < order.length; i++) {
      const index = (i + round + 4) % order.length;
      const run = variants[index];
      let total = 0;
      const start = process.threadCpuUsage();
      for (let j = 0; j < reps; j++) total += run(n);
      const cpu = process.threadCpuUsage(start);
      assert.equal(total, expected(n) * reps);
      if (round >= 0) results[n][order[index]].push(1000 * (cpu.user + cpu.system) / reps);
    }
  }
  sizes.reverse();
}
console.log(JSON.stringify(results));
