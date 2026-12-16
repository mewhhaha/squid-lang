import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { basename } from "node:path";

// A direct loop oracle independent of the manually threaded Step implementation.
function expected(mode) {
  const at = mode <= 5 ? 2 : 1;
  const op = mode <= 5 ? mode : mode - 5;
  let digits = 0;
  group: for (let g = 1; g <= 3; g++) {
    for (let c = 1; c <= 2; c++) {
      if (g === 1 && c === at) {
        if (op === 1) break;
        if (op === 2) continue group;
        if (op === 3) break group;
        if (op === 4) return digits * 10 + g;
        if (op === 5) continue;
      }
      digits = digits * 10 + g;
    }
    digits = digits * 10 + 8;
  }
  return digits * 10 + 9;
}

const rounds = Number(process.argv[2]);
// Each group contributes two helper items and the first item of a second
// pair. A limit of 9 stops on the last digit, 10 allows normal completion.
const nested = process.argv[3] === "--nested";
const answers = Array.from({ length: 11 }, (_, i) =>
  nested ? Number("123456789".slice(0, i)) : expected(i)
);
const repetitions = 50000;
const checksum = answers.reduce((a, b) => a + b) * repetitions;
const cases = process.argv.slice(nested ? 4 : 3).map((path) => {
  const module = new WebAssembly.Module(readFileSync(path));
  const { trace } = new WebAssembly.Instance(module).exports;
  answers.forEach((value, mode) => assert.equal(trace(mode), value));
  return { name: basename(path), trace, samples: [] };
});
for (let i = 0; i <= rounds; i++) {
  for (const { trace, samples } of cases) {
    let sum = 0;
    const start = process.threadCpuUsage();
    for (let j = 0; j < repetitions; j++) {
      for (let mode = 0; mode < answers.length; mode++) sum += trace(mode);
    }
    const { user, system } = process.threadCpuUsage(start);
    assert.equal(sum, checksum);
    if (i) {
      samples.push((user + system) * 1000 / (repetitions * answers.length));
    }
  }
  cases.reverse();
}
for (const { name, samples } of cases) {
  samples.sort((a, b) => a - b);
  const mid = Math.floor(samples.length / 2);
  const ns = (samples[mid] + samples[samples.length - 1 - mid]) / 2;
  console.log(name, "11 traces passed,", ns.toFixed(2), "ns/call (thread CPU)");
}
