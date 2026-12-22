// Run with two or more compiler paths. Each row reports CPU ns per purchase.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const compilers = process.argv.slice(2);
assert(compilers.length >= 2, "Pass the baseline and candidate compiler paths");
const here = import.meta.dirname;
const std = resolve(here, "../../std");
const scratch = mkdtempSync(join(tmpdir(), "squid-install-"));
const tasks = [];
try {
  const batches = ["isolated", "batched", "manual_batch"];
  for (const name of ["checked", "result", "manual", "history", ...batches]) {
    const modules = compilers.map((compiler) => {
      const file = join(scratch, name + ".wasm");
      execFileSync(compiler, ["build-project", join(here, name + ".sq"), file,
        "--std-root", std, "--prelude", join(std, "prelude.sq")]);
      return new WebAssembly.Module(readFileSync(file));
    });
    let exports = ["run"];
    if (name === "history") exports = ["run", "pressure", "active", "many"];
    if (batches.includes(name)) exports = ["many"];
    for (const method of exports) {
      const runs = modules.map((module) => {
        const api = new WebAssembly.Instance(module).exports;
        if (method === "pressure") {
          assert.equal(api.pressure(10000), 10007);
          return api.run;
        }
        return api[method];
      });
      let batch = 1;
      if (method === "many") batch = 64;
      for (const first of [1, 8]) {
        let expected = 0;
        for (let x = first; x < first + 7; x++) {
          let value = 49 - x;
          if (x > 7) value = x * 10 + 7;
          if (method === "active") value += 7;
          for (const run of runs) assert.equal(run(x), batch * value);
          expected += batch * value;
        }
        tasks.push({ name, method, first, batch, expected, runs, ns: runs.map(() => []) });
      }
    }
  }
} finally {
  rmSync(scratch, { recursive: true });
}

function measure(run, { first, batch, expected }) {
  const repeats = Math.ceil(2000000 / (7 * batch));
  let sum = 0;
  const start = process.threadCpuUsage();
  for (let i = 0; i < repeats; i++) {
    for (let x = first; x < first + 7; x++) sum += run(x);
  }
  const elapsed = process.threadCpuUsage(start);
  assert.equal(sum, expected * repeats);
  return 1000 * (elapsed.user + elapsed.system) / (7 * repeats * batch);
}

for (let round = 0; round < 12; round++) {
  for (const task of tasks) {
    for (let i = 0; i < compilers.length; i++) {
      const index = (round + i) % compilers.length;
      const ns = measure(task.runs[index], task);
      if (round >= 3) task.ns[index].push(ns);
    }
  }
  tasks.reverse();
}
const samples = {};
for (const { name, method, first, ns } of tasks) samples[[name, method, first].join("/")] = ns;
console.log(JSON.stringify({ compilers, samples }));
