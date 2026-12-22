import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

// Exercise the same instance across both outcomes, including the boundary.
function expected(name, x) {
  if (name === "ordinary" || name === "mixed") {
    let v = x + 3;
    if (x % 2 === 0) v += 3;
    else v *= 2;
    return v + 2 * x;
  }
  if (name === "stateful") return 49 - x;
  if (name === "in_loop" || name === "in_loop_result") {
    const total = 32 * x;
    if (total <= 224) return 42 + 224 - total;
    return x * 10 + (224 % x);
  }
  let left = 7;
  let value = x * 10 + left;
  if (x <= left) {
    left -= x;
    value = 42 + left;
  } else if (name.startsWith("nested")) {
    value += 1000;
  }
  if (name.startsWith("cleanup")) return value * 100 + left;
  return value;
}

const [folder, rounds, count, ...names] = process.argv.slice(2);
const repetitions = Number(count);
const samples = {};
const tasks = [];
for (const name of names) {
  const versions = ["base", "new"].map((version) => {
    const module = new WebAssembly.Module(readFileSync(`${folder}/${name}-${version}.wasm`));
    const { run, probe } = new WebAssembly.Instance(module).exports;
    if (name === "mixed" || name === "stateful") {
      assert.equal(probe(8), 87);
      assert.equal(run(2), expected(name, 2));
      assert.equal(probe(2), 47);
    }
    for (let i = 0; i < 1024; i++) {
      const x = (i * 11) % 17;
      assert.equal(run(x), expected(name, x), `${name} ${version} input ${x}`);
    }
    return run;
  });
  const starts = [1];
  if (!["ordinary", "mixed", "stateful"].includes(name)) starts.push(8);
  for (const start of starts) {
    const key = name + "/" + start;
    let check = 0;
    for (let x = start; x < start + 7; x++) check += expected(name, x);
    samples[key] = [[], []];
    tasks.push({ key, start, versions, checksum: check * repetitions });
  }
}

function time(run, start, checksum) {
  let total = 0;
  const before = process.threadCpuUsage();
  for (let i = 0; i < repetitions; i++) {
    for (let x = start; x < start + 7; x++) total += run(x);
  }
  const { user, system } = process.threadCpuUsage(before);
  assert.equal(total, checksum);
  return ((user + system) * 1000) / (7 * repetitions);
}

for (let round = -4; round < Number(rounds); round++) {
  for (const { key, start, versions, checksum } of tasks) {
    for (let index = 0; index < 2; index++) {
      const v = (index + round) & 1;
      const ns = time(versions[v], start, checksum);
      if (round >= 0) samples[key][v].push(ns);
    }
  }
  tasks.reverse();
}
console.log(JSON.stringify(samples));
