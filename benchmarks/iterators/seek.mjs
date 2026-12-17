// Run with a current build and optionally a baseline. Use filters.sq for --filters.
import { readFileSync } from "node:fs";

const args = process.argv.slice(2);
const helpers = args.includes("--helpers");
const filters = args.includes("--filters");
const [current, previous] = args.filter(arg => arg !== "--helpers" && arg !== "--filters");
const module = new WebAssembly.Module(readFileSync(current));
const composed = ["mapped", "limited", "chained", "mixed"];
const adapters = ["factory", "typed", "comprehension", "forwarded", "mapper"];
const predicates = ["even", "shifted", "cutoff", "bounded", "window", "bit"];
const compared = filters ? predicates : helpers ? adapters : composed;
const routes = filters ? ["direct", ...compared] : ["walk", "seek", "direct", ...compared];
const doubled = new Set(["mapped", "mixed", "factory", "typed", "comprehension", "mapper"]);
const guests = routes.map(() => new WebAssembly.Instance(module).exports);
if (previous) {
  const baseline = new WebAssembly.Module(readFileSync(previous));
  for (const name of compared) {
    routes.push("before_" + name);
    guests.push(new WebAssembly.Instance(baseline).exports);
  }
}

function expectedSum(name, length) {
  // Sum of the last eight positions in [0, length).
  const tail = 8 * length - 36;
  if (!filters) return (doubled.has(name) ? 2 : 1) * (3 * tail + 8);
  switch (name) {
    case "direct":
    case "even":
    case "window": return 2 * tail;
    case "shifted": return 3 * tail + 8 * 5;
    case "cutoff": return tail + 8 * length;
    case "bounded": return tail;
    case "bit": return 4 * tail + 8;
    default: throw new Error(name);
  }
}

function sample(i, length) {
  const before = routes[i].startsWith("before_");
  const name = routes[i].replace(/^before_/, "");
  const guest = guests[i], run = guest[name];
  // Batch fast calls so timer resolution does not dominate the result.
  const calls = (name === "walk" || before) && length > 8 ? 1 : 128;
  const expected = expectedSum(name, length);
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
