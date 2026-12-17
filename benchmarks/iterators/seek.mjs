// Run with a single build of seek.sq. All routes use the same producer.
import { readFileSync } from "node:fs";

const module = new WebAssembly.Module(readFileSync(process.argv[2]));
const routes = ["walk", "seek", "direct"];
const guests = routes.map(() => new WebAssembly.Instance(module).exports);

function sample(i, length) {
  const guest = guests[i], run = guest[routes[i]];
  // Batch fast calls so timer resolution does not dominate the result.
  const calls = i === 0 && length > 8 ? 1 : 128;
  const expected = 3 * (8 * length - 36) + 8;
  const start = process.hrtime.bigint();
  for (let j = 0; j < calls; j++) {
    const result = run(length);
    guest["squid:finish_invocation"]();
    if (result !== expected) throw new Error(`${routes[i]} at ${length}`);
  }
  return Number(process.hrtime.bigint() - start) / calls;
}

for (const length of [8, 16384, 1048576]) {
  const wall_ns = [];
  for (let round = 0; round < 120; round++) {
    const times = [];
    for (let j = 0; j < routes.length; j++) {
      const i = (round + j) % routes.length;
      times[i] = sample(i, length);
    }
    if (round >= 20) wall_ns.push(times);
  }
  console.log(JSON.stringify({ length, routes, wall_ns }));
}
