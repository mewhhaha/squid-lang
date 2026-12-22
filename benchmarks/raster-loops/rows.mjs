// Alternate Array, baseline Packed and candidate Packed in one process.
// Charge construction once and estimate a scan from 15 extra traversals.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const [baseline, candidate] = process.argv.slice(2).map(p => resolve(p));
const work = mkdtempSync(join(tmpdir(), "squid-rows-"));

function build(compiler, collection, scans, selective) {
  let type = "#[Edge]";
  if (collection === "Packed") type = "%[Edge]";
  const source = join(work, "rows.sq");
  const output = join(work, "rows.wasm");
  let program = `type Edge = (F32, F32, F32, F32)

io main (n: U32): F32 =>
  let edges: ${type} = ${collection}.with_capacity n
  for i in 0..n:
    let x = U32.to_f32 i
    edges := self.push (x, x + 1.0, x + 2.0, x + 3.0)
`;
  if (scans === 0) {
    program += "  return U32.to_f32 edges.length\n";
  } else {
    let indent = "  ";
    program += "  let sum = 0.0\n";
    if (scans > 1) {
      program += `  for pass in 0..${scans}:\n`;
      indent += "  ";
    }
    let term = "x * v - y * u";
    if (selective) term = "x";
    program += `${indent}for (x, y, u, v) in edges:
${indent}  sum := self + ${term}
  return sum
`;
  }
  writeFileSync(source, program);
  execFileSync("build/squid", ["build", source, output, "--no-cache", "--wasm-opt=O4"],
    { env: { ...process.env, SQUIDC_BIN: compiler } });
  return new WebAssembly.Instance(new WebAssembly.Module(readFileSync(output))).exports;
}

function median(samples) {
  return samples.toSorted((a, b) => a - b)[Math.floor(samples.length / 2)];
}

function measure(n, scans, selective, guests) {
  let count = 2000;
  if (scans > 1) count = 300;
  let expected = n;
  if (scans) expected = scans * -2 * n;
  if (selective) expected = scans * n * (n - 1) / 2;
  const samples = guests.map(() => []);
  for (let r = 0; r < 36; ++r) {
    for (let j = 0; j < guests.length; ++j) {
      const k = (j + r) % guests.length;
      const guest = guests[k];
      let result = 0;
      const start = performance.now();
      for (let i = 0; i < count; ++i) {
        result += guest.main(n);
        guest["squid:finish_invocation"]();
      }
      const us = (performance.now() - start) * 1000 / count;
      assert.equal(result, expected * count);
      if (r >= 5) samples[k].push(us);
    }
  }
  return samples.map(median);
}

try {
  const cases = [[0, false], [1, false], [16, false], [1, true], [16, true]];
  const runs = cases.map(([scans, selective]) => [
    build(candidate, "Array", scans, selective),
    build(baseline, "Packed", scans, selective),
    build(candidate, "Packed", scans, selective),
  ]);
  console.log("rows,stage,array_us,packed_before_us,packed_after_us");
  for (const n of [64, 256, 1024]) {
    const [make, full, repeated, first, selected] = cases.map(([scans, selective], i) =>
      measure(n, scans, selective, runs[i]));
    const scan = repeated.map((v, i) => (v - full[i]) / 15);
    const column = selected.map((v, i) => (v - first[i]) / 15);
    for (const [stage, times] of Object.entries({ make, full, scan, first, column })) {
      console.log([n, stage, ...times.map(t => t.toFixed(3))].join(","));
    }
  }
} finally {
  rmSync(work, { recursive: true, force: true });
}
