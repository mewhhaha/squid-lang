import assert from "node:assert/strict";
import { loadGuest } from "../../../../tests/cli/instance.mjs";

const names = process.argv.slice(2);
const input = Uint32Array.from({ length: 100000 }, (_, i) => i);
let seed = 142;
function next() {
  seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
  return seed;
}
const checks = [[], [1], [0], [0xffffffff], [7, 7, 7], [2, 1, 1, 0xffffffff], [2, 1, 3, 7, 0, 9]];
for (let i = 0; i < 100; ++i) checks.push(Array.from({ length: next() % 1024 }, next));
const guests = new Map();
for (const name of names) {
  const { invoke } = loadGuest(name + ".wasm");
  for (const xs of checks) {
    let expected = 0;
    if (xs.length) expected = xs.reduce((a, b) => a + b) + xs.length + Math.min(...xs) + Math.max(...xs);
    assert.equal(invoke("stats", Uint32Array.from(xs)) >>> 0, expected >>> 0);
  }
  guests.set(name, invoke);
}

const n = input.length;
const expected = ((n * (n + 1)) / 2 + n - 1) >>> 0;
for (let i = 0; i < 48; ++i) {
  const order = [...names.slice(i % 6), ...names.slice(0, i % 6)];
  if (i % 12 >= 6) order.reverse();
  const row = {};
  for (const name of order) {
    const invoke = guests.get(name);
    const start = process.hrtime.bigint();
    for (let k = 0; k < 3; ++k) assert.equal(invoke("stats", input) >>> 0, expected);
    row[name] = Number(process.hrtime.bigint() - start) / 3e6;
  }
  if (i >= 12) console.log(names.map(name => row[name]).join(","));
}
