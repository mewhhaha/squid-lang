// Run from the checkout root with Node 24. Pass the original CLI as argv[2].
import { loadGuest } from "../../tests/cli/instance.mjs";
import { execFileSync } from "node:child_process";
import assert from "node:assert/strict";
import { performance } from "node:perf_hooks";

const cli = "build/squid";
const fixture = "tools/squid-cli-goose/performance.sq";
const wasm = "build/lint-performance.wasm";
execFileSync(cli, ["build", "--no-cache", fixture, wasm]);
const { invoke } = loadGuest(wasm);
const median = xs => xs.slice().sort((a,b) => a-b)[Math.floor(xs.length/2)];
const array = n => Uint32Array.from({length: n}, (_, i) => (i * 13 + 19) % 247);

function compare(name, a, b, iterations, scale) {
  function measure(fn) {
    const start = performance.now();
    for (let i = 0; i < iterations; ++i) fn();
    return (performance.now() - start) * scale / iterations;
  }
  measure(a);
  measure(b);
  const x = [], y = [];
  for (let round = 0; round < 11; ++round) {
    if (round % 2) { x.push(measure(a)); y.push(measure(b)); }
    else { y.push(measure(b)); x.push(measure(a)); }
  }
  console.log(JSON.stringify({name, iterations, medianA:median(x), medianB:median(y), a:x, b:y}));
}

for (const [left, right, count, repeats] of [
  ["scan_copy", "scan_direct", 65536, 40],
  ["scan_slice", "scan_direct", 65536, 40],
  ["loop_copy", "loop_direct", 1024, 40],
  ["framed", "viewed", 65536, 40],
  ["snapshot", "size", 65536, 40],
]) {
  const values = array(count);
  for (const sample of [array(0), array(1), array(37), Uint32Array.of(0xffffffff, 2), values]) {
    const expected = left === "snapshot" ? sample.length : sample.subarray(left === "framed" ? 1 : 0).reduce((n,x) => (n+x) >>> 0, 0);
    for (const fn of [left, right]) assert.equal(invoke(fn, sample) >>> 0, expected);
  }
  compare(`${left} / ${right}, ${count} U32, us`, () => invoke(left, values), () => invoke(right, values), repeats, 1000);
}
const lint = (bin, paths, flags=[]) => () => execFileSync(bin, ["lint", "--json", ...flags, ...paths]);
const corpus = ["examples","std","tests/lang","tests/std"];
if (process.argv[2]) {
  const baseline = lint(process.argv[2], corpus), current = lint(cli, corpus);
  assert.deepEqual(baseline(), current());
  compare("baseline / default corpus, ms", baseline, current, 1, 1);
}
for (const paths of [corpus, [fixture]]) {
  const normal = lint(cli, paths), enabled = lint(cli, paths, ["--performance"]);
  console.log(JSON.stringify({paths, normal: JSON.parse(normal()).length, enabled: JSON.parse(enabled()).length}));
  compare("default / performance " + paths.join(" ") + ", ms", normal, enabled, 1, 1);
}
