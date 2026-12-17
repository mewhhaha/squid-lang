import { readFileSync } from "node:fs";

const module = new WebAssembly.Module(readFileSync(process.argv[2]));
const indexes = ["positions", "bitmap"];
// Same input and checksums as indexed.mjs.
let seed = 123456;
const values = Uint32Array.from({ length: 65536 }, () => {
  seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
  return seed >>> 16;
});
const size = values.length + 3;
const checksum = i => i + values[i] + (i + 1) + i * 7;

function guest(mask, queries, width) {
  const e = new WebAssembly.Instance(module).exports;
  const host = e["squid:host_ro"];
  host.grow(Math.ceil(size * 4 / 65536));
  const data = new Uint32Array(host.buffer);
  data.set([queries, mask, width]);
  data.set(values, 3);
  return e;
}

function memory(name, mask, count) {
  const e = guest(mask, 0, 0);
  const mem = e["squid:memory"];
  const initial = mem.buffer.byteLength;
  e["squid:reset"](0);
  const ptr = e[name + "_memory"](size);
  const [length, matches, payload] = new Uint32Array(mem.buffer, ptr, 3);
  const expected = name === "positions" ? count * 4
    : 8 * Math.ceil(values.length / 64) + 4 * Math.ceil(values.length / 512);
  if (length !== 2 || matches !== count || payload !== expected) {
    throw new Error(`${name} memory: ${matches} matches, ${payload} bytes`);
  }
  e["squid:finish_invocation"]();
  return { payload, initial, final: mem.buffer.byteLength };
}

const cases = [];
for (const mask of [63, 31, 1]) {
  const hits = [];
  values.forEach((value, i) => {
    if ((value & mask) === 1) hits.push(checksum(i));
  });
  const matches = hits.length;
  const storage = indexes.map(name => memory(name, mask, matches));
  console.log(JSON.stringify({ mask, matches, routes: indexes, storage }));
  for (const [queries, width] of [[0, 0], [32, 8], [32768, 1], [32768, 8]]) {
    let expected = matches;
    for (let i = 0; i < queries; i++) {
      const first = queries === 32 ? matches - (i + 1) * width
        : (Math.imul(i, 2654435761) >>> 0) % (matches - width + 1);
      for (let j = first; j < first + width; j++) expected += hits[j];
    }
    const routes = queries === 0 ? [...indexes, "rows_only"] : indexes;
    cases.push({
      guests: routes.map(() => guest(mask, queries, width)),
      expected: expected | 0,
      samples: { mask, matches, queries, width, routes, cpu_us: [], wall_ns: [] },
    });
  }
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
