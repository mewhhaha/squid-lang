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
  ["helper", "scan_direct", 65536, 40],
  ["length_copy", "size", 65536, 40],
  ["window", "view", 65536, 40],
  ["take", "view", 65536, 40],
  ["repeated", "cached", 4096, 20],
]) {
  const values = array(count);
  for (const sample of [array(0), array(1), array(37), Uint32Array.of(0xffffffff, 2), values]) {
    const window = sample.length < 4 ? sample.subarray(0,0) : sample.subarray(1,4);
    const items = right === "view" ? window : sample.subarray(left === "framed" ? 1 : 0);
    const sum = items.reduce((n,x) => (n+x) >>> 0, 0);
    const expected = right === "size" ? sample.length :
      right === "cached" ? Math.imul(sum, sample.length + 1) >>> 0 : sum;
    for (const fn of [left, right]) assert.equal(invoke(fn, sample) >>> 0, expected);
  }
  compare(`${left} / ${right}, ${count} U32, us`, () => invoke(left, values), () => invoke(right, values), repeats, 1000);
}
const more = "tools/squid-cli-goose/materialization.sq";
const artifact = "build/lint-materialization.wasm";
execFileSync(cli, ["build", "--no-cache", more, artifact]);
const { invoke: run, host } = loadGuest(artifact);
const sum = xs => xs.reduce((a,x) => (a+x) >>> 0, 0);
const length = xs => xs.length;
const same = x => x;
const empty = x => Number(x === 0);
const range = n => (n*(n-1)/2) >>> 0;
// Use a JS oracle as well as a differential check. Include the same ABI
// conversion, cleanup and (for append) copying the result on both sides.
for (const [left, right, expected, size, repeats] of [
  ["view_scan", "direct_view", sum, 65536, 40],
  ["view_size", "view_length", length, 65536, 40],
  ["view_count", "view_length", length, 65536, 40],
  ["via_view", "length", length, 65536, 40],
  ["clone_length", "length", length, 65536, 40],
  ["collected", "length", length, 65536, 40],
  ["array_count", "length", length, 65536, 40],
  ["concat_length", "double_length", xs => 2 * xs.length, 65536, 40],
  ["identity_build", "direct", sum, 65536, 40],
  ["range_build", "range_direct", range, 65536, 40],
  ["count_range", "direct_size", same, 65536, 40],
  ["fill_size", "direct_size", same, 65536, 40],
  ["fill_empty", "direct_empty", empty, 65536, 40],
  ["append_concat", "append_push", same, 1024, 20],
  ["nested_sum", "cached_sum", xs => Math.imul(sum(xs), xs.length+1) >>> 0, 4096, 20],
  ["double_sum", "single_sum", xs => (2 * sum(xs)) >>> 0, 65536, 40],
]) {
  const returnsPacket = left === "append_concat";
  const scalar = ["range_direct", "direct_size", "direct_empty"].includes(right);
  const view = ["direct_view", "view_length"].includes(right);
  const input = scalar ? size : array(size);
  // A view entry accepts a count and reads memory 1 from offset zero.
  // Populate host memory once per sample, outside both timed calls.
  function prepare(arg) {
    if (!view) return arg;
    if (arg.byteLength > host.buffer.byteLength) {
      host.grow(Math.ceil((arg.byteLength - host.buffer.byteLength) / 65536));
    }
    new Uint32Array(host.buffer).set(arg);
    return arg.length;
  }
  const samples = scalar ? [0, 1, 2, 37, 127, 256, input] :
    [array(0), array(1), array(2), array(37), Uint32Array.of(0xffffffff, 2), input];
  function execute(name, arg) {
    return returnsPacket ? run(name, arg, Uint32Array) : run(name, arg) >>> 0;
  }
  for (const arg of samples) {
    const prepared = prepare(arg);
    for (const name of [left, right]) assert.deepEqual(execute(name, prepared), expected(arg), name);
  }
  const prepared = prepare(input);
  compare(`${left} / ${right}, ${size} ${scalar ? "items" : "U32"}, us`,
    () => execute(left, prepared), () => execute(right, prepared), repeats, 1000);
}
const lint = (bin, paths, flags=[]) => () => execFileSync(bin, ["lint", "--json", ...flags, ...paths]);
const corpus = ["examples","std","tests/lang","tests/std"];
if (process.argv[2]) {
  for (const paths of [corpus, [fixture], [more]]) {
    const baseline = lint(process.argv[2], paths), current = lint(cli, paths);
    const before = JSON.parse(baseline()), after = JSON.parse(current());
    if (paths[0] === fixture) {
      assert.deepEqual(before, after);
    } else {
      const fast = JSON.parse(lint(cli, paths, ["--no-performance"])());
      // The safety fixes intentionally change these six reviewed corpus
      // sites/files and the wording of manual push advice. Keep checking
      // every unrelated diagnostic, including its order and text.
      const unchanged = findings => findings.filter(({file, code}) => {
        if (file === "std/bitset.sq" && code === "WHOLE_VIEW") return false;
        return code !== "PREFER_PRELUDE" || ![
          "examples/prelude.sq", "std/graph.sq", "std/btree.sq", "tests/std/bitset.sq",
          "tests/lang/batch_d/batch9_idiomatic_18of18_gcd.sq", more,
        ].includes(file);
      });
      assert.deepEqual(unchanged(before), unchanged(fast));
      if (paths[0] === more) {
        assert.equal(after.length - fast.length, 16);
        assert.deepEqual(after.filter(d => d.code === "PREFER_PRELUDE"), fast);
      } else {
        assert.deepEqual(after, fast);
      }
    }
    compare("baseline / default " + paths.join(" ") + ", ms", baseline, current, 1, 1);
  }
}
for (const paths of [corpus, [fixture], [more]]) {
  const fast = lint(cli, paths, ["--no-performance"]), normal = lint(cli, paths);
  console.log(JSON.stringify({paths, fast: JSON.parse(fast()).length, normal: JSON.parse(normal()).length}));
  compare("fast / default " + paths.join(" ") + ", ms", fast, normal, 1, 1);
}
