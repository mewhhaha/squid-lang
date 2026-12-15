import { readFileSync } from "node:fs";
import { strictEqual } from "node:assert";

// Run each program against an independent wrapping U32 reference, including
// the empty and one-element cases, before timing the steady-state loop.
function expected(group, n) {
  if (group === "record7") return 71 * n + 2415;
  if (group === "state") {
    let v = 7;
    for (let i = 0; i < n; i++) v = (v * 3 + i) >>> 0;
    return v;
  }
  if (group === "nested") return (n + 7) * 3;
  if (group === "dyn") return n > 10 ? n + 1 : n * 2;
  if (group === "fork") return n + 53;
  if (group === "literal16") return (n + 136) >>> 0;
  if (group === "guard") return n % 3 === 2 ? 2 * n : 0;
  if (group === "recursive") return (n * (n - 1) / 2 + 6 * n) >>> 0;
  if (group === "window") return (3 * n * (n - 1) / 2) >>> 0;
  if (group === "builder") {
    const size = Math.ceil(n / 2);
    return (size * (size - 1)) >>> 0;
  }
  const count = group === "handler" ? 1 : Number(group.slice(6));
  let acc = n;
  for (let i = 0; i < n; i++) {
    for (let j = 1; j <= count; j++) acc = (acc * 3 + j) >>> 0;
  }
  return acc;
}

const programs = JSON.parse(readFileSync(0, "utf8")).map(({ path, ...row }) => {
  const wasm = new WebAssembly.Module(readFileSync(path));
  const exports = new WebAssembly.Instance(wasm).exports;
  const n = row.group.startsWith("fanout") ? 4096 : 32768;
  // Keep even the shortest sample well above the thread CPU clock tick.
  const repeat = row.repeat ?? (row.group === "literal16" ? 131072 :
    row.group === "window" || row.variant === "direct" || row.variant === "fixed" ? 2048 :
    row.group.startsWith("fanout") ? 256 : 128);
  const checksum = expected(row.group, n);
  function run(arg) {
    const result = exports.run(arg) >>> 0;
    exports["squid:finish_invocation"]();
    return result;
  }
  for (const arg of [0, 1, 2, 7, 255, n]) {
    strictEqual(run(arg), expected(row.group, arg), row.group + " " + row.variant);
  }
  const samples = [];
  function measure() {
    let sum = 0;
    const start = process.threadCpuUsage();
    for (let j = 0; j < repeat; j++) sum += run(n);
    const delta = process.threadCpuUsage(start);
    strictEqual(sum, checksum * repeat);
    samples.push((delta.user + delta.system) / repeat);
  }
  return { row: { ...row, n, repeat, checksum, samples }, measure };
});
for (const { measure, row } of programs) {
  measure();
  row.samples.length = 0;
}
for (let round = 0; round < 9; round++) {
  for (const { measure } of programs) measure();
  programs.reverse();
}
console.log(JSON.stringify(programs.reverse().map(({ row }) => row), null, 2));
