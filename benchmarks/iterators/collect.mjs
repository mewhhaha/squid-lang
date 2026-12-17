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
  "range_tail", "array_tail", "view_tail", "zip_tail",
  "taken", "skipped", "window", "zipped", "mapped", "combined", "arrays",
];

function expectedItem(name, i) {
  switch (name) {
    case "filtered": return 6 * i + 1;
    case "typed_nested": return 9 * i + 4;
    case "typed_map": return 6 * i + 2;
    case "taken": return i;
    case "skipped":
    case "window": return n + i;
    case "mapped":
    case "combined":
    case "arrays": return 2 * i + 2;
    default: return 3 * i + 1;
  }
}

function sample(e, name) {
  const start = process.hrtime.bigint();
  e["squid:reset"](0);
  const result = e[name](n);
  const ns = Number(process.hrtime.bigint() - start);
  if (name.endsWith("_tail")) {
    const tail = 8 * n - 36;
    const expected = { range_tail: tail + 56, array_tail: 3 * tail + 8, view_tail: tail, zip_tail: 2 * tail + 16 }[name];
    if (result !== expected) throw new Error(`${name} checksum ${result} != ${expected}`);
  } else if (name === "zipped") {
    // The guest sums the stored pairs because the host ABI cannot return them.
    if (result !== n * (n + 1)) throw new Error("zip checksum");
  } else {
    const length = name === "filtered" ? n / 2 : n;
    const data = new Uint32Array(memory(e), result, 1 + length);
    if (data[0] !== length) throw new Error(`${name} length ${data[0]}`);
    for (let i = 0; i < length; i++) {
      if (data[i + 1] !== expectedItem(name, i)) throw new Error(`${name} item ${i}`);
    }
  }
  e["squid:finish_invocation"]();
  return ns;
}

for (const name of cases) {
  const guests = modules.map(m => new WebAssembly.Instance(m).exports);
  if (name === "view_tail") {
    for (const e of guests) {
      const host = e["squid:host_ro"];
      host.grow(Math.ceil(n * 4 / 65536));
      new Uint32Array(host.buffer, 0, n).set(Uint32Array.from({ length: n }, (_, i) => i));
    }
  }
  const pairs = [];
  for (let i = 0; i < 120; i++) {
    const pair = [];
    for (const j of [i % 2, 1 - i % 2]) pair[j] = sample(guests[j], name);
    if (i >= 20) pairs.push(pair);
  }
  const bytes = guests.map(e => memory(e).byteLength);
  console.log(JSON.stringify({ name, bytes, wall_ns: pairs }));
}
