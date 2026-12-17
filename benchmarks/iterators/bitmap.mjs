import { readFileSync } from "node:fs";

const module = new WebAssembly.Module(readFileSync(process.argv[2]));
const adaptive = process.argv.includes("--adaptive");
const indexes = adaptive ? ["positions", "bitmap", "adaptive"] : ["positions", "bitmap"];
// Same input and checksums as indexed.mjs.
let seed = 123456;
const values = Uint32Array.from({ length: 65536 }, () => {
  seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
  return seed >>> 16;
});
const size = values.length + 3;
const checksum = i => i + values[i] + (i + 1) + i * 7;

function guest(mask, queries, width, scores = values) {
  const e = new WebAssembly.Instance(module).exports;
  const host = e["squid:host_ro"];
  host.grow(Math.ceil((scores.length + 3) * 4 / 65536));
  const data = new Uint32Array(host.buffer);
  data.set([queries, mask, width]);
  data.set(scores, 3);
  return e;
}

function memory(name, mask, count, scores) {
  const e = guest(mask, 0, 0, scores);
  const mem = e["squid:memory"];
  const initial = mem.buffer.byteLength;
  e["squid:reset"](0);
  const ptr = e[name + "_memory"](scores.length + 3);
  const fields = name === "adaptive" ? 3 : 2;
  const [length, matches, payload, kind] = new Uint32Array(mem.buffer, ptr, fields + 1);
  const bitmap = 8 * Math.ceil(scores.length / 64) + 4 * Math.ceil(scores.length / 512);
  const selected = name === "adaptive" ? indexes[kind] : name;
  if (name === "adaptive" && selected !== (count * 4 <= bitmap ? "positions" : "bitmap")) {
    throw new Error(`wrong representation at ${count} matches: ${kind}`);
  }
  const expected = selected === "positions" ? count * 4 : bitmap;
  if (length !== fields || matches !== count || payload !== expected) {
    throw new Error(`${name} memory: ${matches} matches, ${payload} bytes`);
  }
  e["squid:finish_invocation"]();
  return { selected, payload, initial, final: mem.buffer.byteLength };
}

function measureStorage(scores, mask, matches) {
  const storage = indexes.map(name => memory(name, mask, matches, scores));
  console.log(JSON.stringify({ rows: scores.length, mask, matches, routes: indexes, storage }));
}

const cases = [];
function addCases(mask) {
  const hits = [];
  values.forEach((value, i) => {
    if ((value & mask) === 1) hits.push(checksum(i));
  });
  const matches = hits.length;
  measureStorage(values, mask, matches);
  const workloads = [[0, 0], [32, 8], [32768, 1]];
  if (!adaptive) workloads.push([32768, 8]);
  for (const [queries, width] of workloads) {
    let expected = matches;
    for (let i = 0; i < queries; i++) {
      const first = queries === 32 ? matches - (i + 1) * width
        : (Math.imul(i, 2654435761) >>> 0) % (matches - width + 1);
      for (let j = first; j < first + width; j++) expected += hits[j];
    }
    const routes = queries === 0 && !adaptive ? [...indexes, "rows_only"] : indexes;
    cases.push({
      guests: routes.map(() => guest(mask, queries, width)),
      expected: expected | 0,
      samples: { mask, matches, queries, width, routes, cpu_us: [], wall_ns: [] },
    });
  }
}

if (adaptive) {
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
    const { routes, queries } = samples;
    const cpu = [], wall = [];
    for (let j = 0; j < routes.length; j++) {
      const i = (j + round) % routes.length;
      const e = guests[i], name = routes[i], run = e[name];
      const want = name === "rows_only" ? checksum(values.length - 1) : expected;
      // Amortize the host CPU clock's millisecond ticks over a batch.
      const calls = name === "rows_only" ? 128 : queries <= 32 ? 48 : 6;
      const before = process.threadCpuUsage();
      const start = process.hrtime.bigint();
      for (let call = 0; call < calls; call++) {
        const result = run(size);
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
