// Run from the checkout root with Node 24. Pass the original CLI as argv[2].
import { loadGuest } from "../../tests/cli/instance.mjs";
import { execFileSync } from "node:child_process";
import assert from "node:assert/strict";
import { mkdtempSync, rmdirSync, unlinkSync, writeFileSync } from "node:fs";
import { performance } from "node:perf_hooks";

const cli = "build/squid";
const reference = process.argv.slice(2).find(arg => arg !== "--verify-backends");
const initialCases = [], materialCases = [], consumerCases = [];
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
  initialCases.push([left, right, false]);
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
  ["generated_sum", "range_direct", range, 65536, 40],
  ["generated_stream", "direct_stream", n => (3 * range(n) + n) >>> 0, 65536, 40],
  ["generated_prefix", "direct_prefix", n => Uint32Array.of(0, 1).slice(0, n), 65536, 40],
]) {
  const returnsPacket = left === "append_concat" || left === "generated_prefix";
  const scalar = ["range_direct", "direct_size", "direct_empty", "direct_stream", "direct_prefix"].includes(right);
  materialCases.push([left, right, scalar]);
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
const consumers = "tools/squid-cli-goose/consumers.sq";
const built = "build/lint-consumers.wasm";
execFileSync(cli, ["build", "--no-cache", consumers, built]);
const { invoke: reduce } = loadGuest(built);
const matches = xs => xs.filter(x => x > 10);
for (const [left, right, expected] of [
  ["match_total", "count_matches", xs => matches(xs).length],
  ["match_empty", "no_match", xs => Number(!xs.some(x => x > 10))],
  ["map_length", "direct_length", length],
  ["generate_length", "direct_length", length],
  ["copy_sum", "direct_sum", sum],
  ["buffered_map", "map_sum", xs => Math.imul(sum(xs), 3) >>> 0],
  ["buffered_matches", "match_sum", xs => sum(matches(xs))],
  ["buffered_count", "match_count", xs => matches(xs).length],
  ["short_slice", "short_length", xs => xs.length < 6 ? 0 : 5],
  ["tail_slice", "tail_length", xs => Math.max(xs.length - 1, 0)],
]) {
  consumerCases.push([left, right, false]);
  const values = array(65536);
  const samples = [array(0), array(1), array(5), array(6), Uint32Array.of(0, 9, 10),
                   Uint32Array.of(0xffffffff, 2, 11), values];
  for (const xs of samples) {
    for (const name of [left, right]) assert.equal(reduce(name, xs) >>> 0, expected(xs), name);
  }
  compare(`${left} / ${right}, 65536 U32, us`,
    () => reduce(left, values), () => reduce(right, values), 40, 1000);
}
const queries = "tools/squid-cli-goose/queries.sq";
const queryWasm = "build/lint-queries.wasm";
execFileSync(cli, ["build", "--no-cache", queries, queryWasm]);
const { invoke: query } = loadGuest(queryWasm);
// Keep timing both sparse-sensitive controls even though neither should be suggested.
const controls = new Set(["filter_then_count", "count_collect"]);
const queryCases = [];
for (const [left, right, expected, scalar = false] of [
  ["map_then_sum", "map_stream", xs => Math.imul(sum(xs), 3) >>> 0],
  ["filter_then_sum", "filter_stream", xs => sum(xs.filter(x => x > 100))],
  ["filter_then_first", "find_direct", xs => xs.find(x => x > 100) ?? 0],
  ["filter_then_last", "rfind_direct", xs => xs.findLast(x => x > 100) ?? 0],
  ["reverse_length", "direct_length", length],
  ["reverse_empty", "direct_empty", xs => Number(!xs.length)],
  ["reverse_first", "direct_last", xs => xs.at(-1) ?? 0],
  ["reverse_last", "direct_first", xs => xs[0] ?? 0],
  ["stream_last", "direct_last", xs => xs.at(-1) ?? 0],
  ["stream_nth", "direct_nth", xs => xs[4095] ?? 0],
  ["skip_then_count", "skip_size", xs => Math.max(0, xs.length - 3)],
  ["map_then_count", "direct_length", length],
  ["mapped_count", "direct_length", length],
  ["filter_then_count", "direct_count", xs => xs.filter(x => x > 100).length],
  ["count_collect", "count_stream", xs => xs.filter(x => x > 100).length],
  ["generated_sum", "direct_sum", n => n * (n + 1) / 2 >>> 0, true],
  ["zip_then_loop", "zip_direct", n => Math.imul(n, n + 2) >>> 0, true],
]) {
  queryCases.push([left, right, scalar]);
  const values = scalar ? 65536 : array(65536);
  const samples = scalar ? [0, 1, 3, 4096, 65535, 65536, 100000] :
    [array(0), array(1), array(2), array(3), array(4), array(4095), array(4096), array(4097),
     Uint32Array.of(0xffffffff, 2, 101), Uint32Array.of(100, 100), Uint32Array.of(101, 101), values];
  for (const arg of samples) {
    for (const name of [left, right]) assert.equal(query(name, arg) >>> 0, expected(arg), name);
  }
  compare(`${left} / ${right}, 65536 ${scalar ? "items" : "U32"}, us`,
    () => query(left, values), () => query(right, values), 40, 1000);
}
const lint = (bin, paths, flags=[]) => () => execFileSync(bin, ["lint", "--json", ...flags, ...paths]);
const corpus = ["examples","std","tests/lang","tests/std"];
if (reference) {
  const dir = mkdtempSync("build/lint-alias-");
  const file = dir + "/calls.sq";
  try {
    writeFileSync(file, Array.from({length: 3000}, (_, i) =>
      `func f${i} (n: F32): F32 => F32.sqrt n\n`).join(""));
    const before = lint(reference, [file]), after = lint(cli, [file]);
    const issues = JSON.parse(after());
    assert.equal(issues.length, 3000);
    assert.deepEqual(JSON.parse(before()), issues);
    compare("baseline / default 3000 qualified calls, ms", before, after, 1, 1);
  } finally {
    unlinkSync(file);
    rmdirSync(dir);
  }
  for (const paths of [corpus, [fixture], [more], [consumers], [queries]]) {
    const baseline = lint(reference, paths), current = lint(cli, paths);
    const before = JSON.parse(baseline()), after = JSON.parse(current());
    // A reference with the previous 18 hints must agree on every earlier
    // fixture. Older references can lack materialization and consumer checks.
    const existing = (paths[0] === more || paths[0] === consumers) && before.length === after.length;
    if (paths[0] === fixture || existing) {
      assert.deepEqual(before, after);
    } else {
      const fast = JSON.parse(lint(cli, paths, ["--no-performance"])());
      if (paths[0] === consumers || paths[0] === queries) {
        assert.deepEqual(before, []);
        assert.deepEqual(fast, []);
        const expected = paths[0] === queries ? queryCases.filter(([name]) => !controls.has(name)) : consumerCases;
        assert.equal(after.length, expected.length);
      } else if (paths[0] === more) {
        // Only the manual push message changed in the ordinary lint pass.
        const sites = ds => ds.map(({message, ...site}) => site);
        assert.deepEqual(sites(before), sites(fast));
        assert.equal(after.length - fast.length, materialCases.length);
        assert.deepEqual(after.filter(d => d.code === "PREFER_PRELUDE"), fast);
      } else {
        // The safety fixes intentionally change the ordinary corpus.
        // Check the reviewed outputs, keeping this work outside timings.
        execFileSync("python3", ["tools/squid-cli-goose/compare.py"]);
        assert.deepEqual(after, fast);
      }
    }
    compare("baseline / default " + paths.join(" ") + ", ms", baseline, current, 1, 1);
  }
}
for (const paths of [corpus, [fixture], [more], [consumers], [queries]]) {
  const fast = lint(cli, paths, ["--no-performance"]), normal = lint(cli, paths);
  console.log(JSON.stringify({paths, fast: JSON.parse(fast()).length, normal: JSON.parse(normal()).length}));
  compare("fast / default " + paths.join(" ") + ", ms", fast, normal, 1, 1);
}

// Keep engine and compiler launches outside the timing loops. These extra
// runs need Binaryen and wtime-aot, so enable them explicitly.
if (process.argv.includes("--verify-backends")) {
  let inputs = 0, calls = 0;
  for (const [file, plain, pairs] of [[fixture, wasm, initialCases], [more, artifact, materialCases],
                                     [consumers, built, consumerCases], [queries, queryWasm, queryCases]]) {
    const optimized = plain.replace(".wasm", "-o3.wasm");
    execFileSync(cli, ["build", "--no-cache", "--wasm-opt=O3", file, optimized]);
    for (const [left, right, scalar] of pairs) {
      const samples = scalar ? ["0", "1", "13", "300"] : ["[]", "[1]", "[0,10,11,45,2,8,7]", "[4294967295,1,7]"];
      for (const arg of samples) {
        let expected;
        for (const mode of [[plain], ["--aot", "--opt=peak", plain], [optimized]]) {
          for (const name of [left, right]) {
            const args = ["run", ...mode, name, arg];
            const value = execFileSync(cli, args, {encoding: "utf8", timeout: 120000});
            expected ??= value;
            assert.equal(value, expected, args.join(" "));
            calls++;
          }
        }
        inputs++;
      }
    }
  }
  console.log(JSON.stringify({backends:["host", "peak", "O3"], inputs, calls}));
}
