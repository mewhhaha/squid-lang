// Run with two builds of collect.sq. Each case gets fresh guest memory.
import { readFileSync } from "node:fs";

const paths = process.argv.slice(2);
if (paths.length !== 2) throw new Error("expected baseline.wasm candidate.wasm");
const modules = paths.map(path => new WebAssembly.Module(readFileSync(path)));
const n = 16384;
const memory = e => e["squid:memory"].buffer;
const cases = [
  "bare", "written", "via_map", "chained", "array", "view", "typed", "filtered",
  "typed_view", "typed_range", "typed_nested", "typed_map", "via_helper",
];

function sample(e, name) {
  const start = process.hrtime.bigint();
  e["squid:reset"](0);
  const address = e[name](n);
  const ns = Number(process.hrtime.bigint() - start);
  const stride = name === "filtered" ? 2 : 1;
  const data = new Uint32Array(memory(e), address, 1 + n / stride);
  if (data[0] !== n / stride) throw new Error(`${name} length ${data[0]}`);
  for (let i = 0; i < data[0]; i++) {
    const value = 3 * stride * i + 1;
    const expected = name === "typed_nested" ? 3 * value + 1 : name === "typed_map" ? 2 * value : value;
    if (data[i + 1] !== expected) throw new Error(`${name} item ${i}`);
  }
  e["squid:finish_invocation"]();
  return ns;
}

for (const name of cases) {
  const guests = modules.map(m => new WebAssembly.Instance(m).exports);
  const pairs = [];
  for (let i = 0; i < 120; i++) {
    const pair = [];
    for (const j of [i % 2, 1 - i % 2]) pair[j] = sample(guests[j], name);
    if (i >= 20) pairs.push(pair);
  }
  const bytes = guests.map(e => memory(e).byteLength);
  console.log(JSON.stringify({ name, bytes, wall_ns: pairs }));
}
