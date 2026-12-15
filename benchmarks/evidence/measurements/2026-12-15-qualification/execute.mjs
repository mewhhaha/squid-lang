import { readFileSync } from "node:fs";
import { strictEqual, throws } from "node:assert";

function reference(name, n, edited) {
  if (name === "parser") {
    let v = 0, sum = 0;
    for (let j = 0; j < n; ++j) {
      const c = "123,7,0,9999,42\n".charCodeAt(j % 16);
      if (c === 44 || c === 10) {
        sum += v;
        v = 0;
      } else v = v * (edited ? 11 : 10) + c - 48;
    }
    return sum >>> 0;
  }
  if (name === "caller") {
    const length = n & 3;
    if (length < (edited ? 1 : 2)) return 0;
    if (length < 2 || (n >>> 2) >= length) return null;
    return (2 * n + 1 + (n >>> 2)) >>> 0;
  }
  if (name === "gap") {
    const [i, a, b, c] = [0, 3, 6, 9].map(k => n >>> k & 7);
    if (i < a && (edited ? a <= b : a < b) && b < c && c <= 5) {
      return i + 2 < 5 ? i + 12 : null;
    }
    return 0;
  }
  const count = +name.slice(6);
  let value = n;
  for (let j = 0; j < n; ++j) {
    for (let i = 1; i <= count; ++i) {
      if (edited && i === count) {
        if (value === 0) return null;
        value = Math.floor(1000 / value);
      } else value = (value * 3 + i) >>> 0;
    }
  }
  return value;
}

function instance(path) {
  const code = new WebAssembly.Module(readFileSync(path));
  let e;
  function reset() { e = new WebAssembly.Instance(code).exports; }
  reset();
  function run(n) {
    const value = e.run(n) >>> 0;
    e["squid:finish_invocation"]();
    return value;
  }
  return { run, reset, guards: () => e.guards?.value };
}

const jobs = [];
for (const { name, tag, edited, path, counted } of JSON.parse(readFileSync(0))) {
  const normal = instance(path);
  const inputs = name === "gap" ? Array.from({length: 4096}, (_, i) => i)
    : [0, 1, 2, 3, 6, 7, 11, 12, 15, 16, 17, 127, 255, 511];
  for (const n of inputs) {
    const answer = reference(name, n, edited);
    if (answer === null) {
      throws(() => normal.run(n), WebAssembly.RuntimeError);
      normal.reset();
    } else strictEqual(normal.run(n), answer, name);
  }
  if (!counted) continue;
  const n = name === "parser" ? 32768 : name === "gap" ? 2257 : 7;
  const expected = reference(name, n, false);
  const probe = instance(counted);
  strictEqual(probe.run(n), expected);
  const samples = [];
  function measure() {
    const reps = name === "parser" ? 64 : 131072;
    let checksum = 0;
    const start = process.threadCpuUsage();
    for (let j = 0; j < reps; ++j) checksum += normal.run(n);
    const delta = process.threadCpuUsage(start);
    strictEqual(checksum, reps * expected);
    samples.push((delta.user + delta.system) / reps);
  }
  measure();
  samples.length = 0;
  jobs.push({measure, result: {name, tag, n, expected, guards: probe.guards(), samples}});
}
for (let round = 0; round < 9; ++round) {
  for (const job of jobs) job.measure();
  jobs.reverse();
}
console.log(JSON.stringify(jobs.reverse().map(job => job.result)));
