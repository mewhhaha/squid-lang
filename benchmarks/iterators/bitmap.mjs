import { readFileSync } from "node:fs";

const module = new WebAssembly.Module(readFileSync(process.argv[2]));
const adaptive = process.argv[3] === "--adaptive";
const directory = process.argv[3] === "--directory";
const previous = directory || process.argv[3] === "--mixed"
  ? new WebAssembly.Module(readFileSync(process.argv[4])) : null;
const baseline = directory ? "before" : "whole";
const indexes = previous ? [baseline, "adaptive"]
  : adaptive ? ["positions", "bitmap", "adaptive"] : ["positions", "bitmap"];
const entry = route => route === baseline ? "adaptive" : route;
// Same input and checksums as indexed.mjs.
let seed = 123456;
const values = Uint32Array.from({ length: 65536 }, () => {
  seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
  return seed >>> 16;
});
const checksum = (i, score) => i + score + (i + 1) + i * 7;

function guest(route, mask, queries, width, scores) {
  const e = new WebAssembly.Instance(route === baseline ? previous : module).exports;
  const host = e["squid:host_ro"];
  host.grow(Math.ceil((scores.length + 3) * 4 / 65536));
  const data = new Uint32Array(host.buffer);
  data.set([queries, mask, width]);
  data.set(scores, 3);
  return e;
}

function memory(route, mask, count, scores, blocks) {
  const name = entry(route);
  const e = guest(route, mask, 0, 0, scores);
  const mem = e["squid:memory"];
  const initial = mem.buffer.byteLength;
  e["squid:reset"](0);
  const ptr = e[name + "_memory"](scores.length + 3);
  const fields = name === "adaptive" ? 3 : 2;
  const [length, matches, payload, kind] = new Uint32Array(mem.buffer, ptr, fields + 1);
  const bitmap = 8 * Math.ceil(scores.length / 64) + 4 * Math.ceil(scores.length / 512);
  const selected = name === "adaptive" ? ["positions", "bitmap", "blocks"][kind] : name;
  const costs = { positions: count * 4, bitmap, blocks };
  let choice = name;
  if (name === "adaptive") {
    choice = costs.positions <= bitmap ? "positions" : "bitmap";
    if (route !== "whole" && blocks < costs[choice]) choice = "blocks";
  }
  if (length !== fields || matches !== count || selected !== choice || payload !== costs[choice]) {
    throw new Error(`${route}: ${matches} matches, ${selected} ${payload} bytes, expected ${choice} ${costs[choice]}`);
  }
  e["squid:finish_invocation"]();
  return { selected, payload, initial, final: mem.buffer.byteLength };
}

function measureStorage(scores, mask, matches, dataset) {
  let blocks = 0;
  for (let i = 0; i < scores.length; i += 512) {
    const rows = scores.subarray(i, i + 512);
    const count = rows.filter(x => (x & mask) === 1).length;
    blocks += 8;
    if (count !== rows.length) blocks += Math.min(count * 2, Math.ceil(rows.length / 64) * 8);
  }
  const storage = indexes.map(route => memory(route, mask, matches, scores, blocks));
  console.log(JSON.stringify({ dataset, rows: scores.length, mask, matches, routes: indexes, storage }));
}

const cases = [];
function addCases(mask, dataset, scores = values) {
  const hits = [];
  scores.forEach((value, i) => {
    if ((value & mask) === 1) hits.push(checksum(i, value));
  });
  const matches = hits.length;
  measureStorage(scores, mask, matches, dataset);
  const large = scores.length > values.length;
  const workloads = large ? [[0, 0], [65536, 1]] : [[0, 0], [32, 8], [32768, 1]];
  if (!adaptive && !large) workloads.push([32768, 8]);
  for (const [queries, width] of workloads) {
    let expected = matches;
    for (let i = 0; i < queries; i++) {
      const first = queries === 32 ? matches - (i + 1) * width
        : (Math.imul(i, 2654435761) >>> 0) % (matches - width + 1);
      for (let j = first; j < first + width; j++) expected += hits[j];
    }
    const routes = queries === 0 && !adaptive && !previous ? [...indexes, "rows_only"] : indexes;
    cases.push({
      guests: routes.map(route => guest(route, mask, queries, width, scores)),
      expected: expected | 0,
      samples: { dataset, rows: scores.length, mask, matches, queries, width, routes, cpu_us: [], wall_ns: [] },
    });
  }
}

if (previous) {
  // Match counts per 512-row block. The three 25% cases differ only in layout.
  const layouts = {
    rare: b => b % 32 === 0 ? 256 : 1,
    islands: b => b % 8 === 0 ? 256 : 0,
    bands: b => b < 64 ? 252 : 4,
    alternating: b => b % 2 ? 252 : 4,
    uniform: () => 128,
    sparse: () => 2,
    full: b => b % 2 ? 512 : 0,
  };
  for (const [dataset, count] of Object.entries(layouts)) {
    for (let i = 0; i < values.length; i++) {
      const block = i >>> 9;
      const rank = (i * 173 + block * 11) % 512;
      values[i] = 2 * rank + Number(rank < count(block));
    }
    addCases(1, dataset);
    // Measure guest page growth with a larger input and the same distribution.
    const matches = values.filter(x => x & 1).length;
    for (const copies of directory ? [16, 128] : [16]) {
      const large = new Uint32Array(values.length * copies);
      for (let i = 0; i < large.length; i += values.length) large.set(values, i);
      if (directory && copies === 16) addCases(1, dataset, large);
      else measureStorage(large, 1, matches * copies, dataset);
    }
  }
  if (directory) {
    for (const size of [1048576, 8388608]) measureStorage(new Uint32Array(size), 1, 0, "empty");
  }
} else if (adaptive) {
  // Shuffle once and vary only the low bit to get exact nested match sets.
  const order = Array.from(values.keys());
  for (let i = order.length - 1; i > 0; i--) {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    const j = Math.floor((seed / 2 ** 32) * (i + 1));
    [order[i], order[j]] = [order[j], order[i]];
  }
  for (const count of [512, 2048, 2175, 2176, 2177, 4096, 6144, 8192, 10240, 16384, 32768]) {
    for (let i = 0; i < values.length; i++) {
      values[i] = (values[i] & ~1) | Number(order[i] < count);
    }
    addCases(1);
  }
  // Expose temporary storage that fits inside the first page at 65,536 rows.
  const large = new Uint32Array(1048576);
  for (const count of [0, 512, 34816, 34817, 524288]) {
    large.fill(1, 0, count);
    measureStorage(large, 1, count);
  }
} else {
  for (const mask of [63, 31, 1]) addCases(mask);
}

for (let round = 0; round < 72; round++) {
  for (let k = 0; k < cases.length; k++) {
    const { guests, expected, samples } = cases[(k + round) % cases.length];
    const { routes, queries, rows } = samples;
    const cpu = [], wall = [];
    for (let j = 0; j < routes.length; j++) {
      const i = (j + round) % routes.length;
      const e = guests[i], name = routes[i], run = e[entry(name)];
      const want = name === "rows_only" ? checksum(rows - 1, values[rows - 1]) : expected;
      // Amortize the host CPU clock's millisecond ticks over a batch.
      const calls = rows > values.length ? (queries === 0 ? 4 : 2)
        : name === "rows_only" ? 128 : queries <= 32 ? 48 : 6;
      const before = process.threadCpuUsage();
      const start = process.hrtime.bigint();
      for (let call = 0; call < calls; call++) {
        const result = run(rows + 3);
        e["squid:finish_invocation"]();
        if (result !== want) throw new Error(`${name}: ${result} != ${want}`);
      }
      wall[i] = Number(process.hrtime.bigint() - start) / calls;
      const { user, system } = process.threadCpuUsage(before);
      cpu[i] = (user + system) / calls;
    }
    if (round >= 12) {
      samples.wall_ns.push(wall);
      samples.cpu_us.push(cpu);
    }
  }
}
for (const { samples } of cases) console.log(JSON.stringify(samples));
