// Run with the current seek.sq build and optionally a baseline build.
import { readFileSync } from "node:fs";

const module = new WebAssembly.Module(readFileSync(process.argv[2]));
const composed = ["mapped", "limited", "chained", "mixed"];
const routes = ["walk", "seek", "direct", ...composed];
const guests = routes.map(() => new WebAssembly.Instance(module).exports);
if (process.argv[3]) {
  const baseline = new WebAssembly.Module(readFileSync(process.argv[3]));
  for (const name of composed) {
    routes.push("before_" + name);
    guests.push(new WebAssembly.Instance(baseline).exports);
  }
}

function sample(i, length) {
  const before = routes[i].startsWith("before_");
  const name = routes[i].replace(/^before_/, "");
  const guest = guests[i], run = guest[name];
  // Batch fast calls so timer resolution does not dominate the result.
  const calls = (name === "walk" || before) && length > 8 ? 1 : 128;
  const scale = name === "mapped" || name === "mixed" ? 2 : 1;
  const expected = scale * (3 * (8 * length - 36) + 8);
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
