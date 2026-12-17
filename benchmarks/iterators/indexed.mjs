import { readFileSync } from "node:fs";

const module = new WebAssembly.Module(readFileSync(process.argv[2]));
let seed = 123456;
const values = Uint32Array.from({ length: 65536 }, () => {
  seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
  return seed >>> 16;
});

const cases = [];
for (const mask of [63, 1]) {
  const matches = [];
  values.forEach((score, i) => {
    if ((score & mask) === 1) matches.push(i + score + (i + 1) + i * 7);
  });
  const last = matches.length - 8;
  // The long runs cycle through 64 pages near the beginning or end.
  for (const [pages, offset] of [[0, 0], [1, 0], [1, last], [32, last], [4096, 504], [4096, last]]) {
    const routes = pages > 32 ? ["snapshot", "indexed"] : ["scan", "snapshot", "indexed"];
    let expected = 0;
    for (let i = 0; i < pages; i++) {
      const first = offset - (i % 64) * 8;
      for (let j = first; j < first + 8; j++) expected += matches[j];
    }
    const guests = routes.map(() => {
      const e = new WebAssembly.Instance(module).exports;
      const host = e["squid:host_ro"];
      host.grow(Math.ceil((values.byteLength + 12) / 65536));
      const data = new Uint32Array(host.buffer);
      data.set([pages, mask, offset]);
      data.set(values, 3);
      return e;
    });
    cases.push({
      guests, expected: expected | 0,
      samples: { mask, matches: matches.length, pages, offset, routes, wall_ns: [], cpu_us: [] },
    });
  }
}

// Rotate both workloads and routes so they share the same warm-up and load.
for (let round = 0; round < 120; round++) {
  for (let k = 0; k < cases.length; k++) {
    const { guests, expected, samples } = cases[(round + k) % cases.length];
    const { routes } = samples;
    const times = [], cpu = [];
    for (let j = 0; j < routes.length; j++) {
      const i = (j + round) % routes.length;
      const e = guests[i], run = e[routes[i]];
      // The OS can charge CPU time in millisecond ticks. Batch short calls.
      const calls = routes[i] === "scan" && samples.pages === 32 ? 1 : 32;
      const before = process.threadCpuUsage();
      const start = process.hrtime.bigint();
      for (let call = 0; call < calls; call++) {
        const result = run(values.length + 3);
        e["squid:finish_invocation"]();
        if (result !== expected) throw new Error(`${routes[i]}: ${result} != ${expected}`);
      }
      times[i] = Number(process.hrtime.bigint() - start) / calls;
      const { user, system } = process.threadCpuUsage(before);
      cpu[i] = (user + system) / calls;
    }
    if (round >= 20) {
      samples.wall_ns.push(times);
      samples.cpu_us.push(cpu);
    }
  }
}
for (const { samples } of cases) console.log(JSON.stringify(samples));
