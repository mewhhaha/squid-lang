import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { loadGuest } from "../tests/cli/instance.mjs";

const work = process.argv[2];
for (const name of ["catalog", "trie"]) {
  const guest = loadGuest(`${work}/${name}.wasm`);
  for (const [path, id] of [
    ["/a", 1], ["/b", 2], ["/c", 3], ["/e", 4], ["/g", 5], ["/i", 6],
    ["a/%ff", 7], ["//a/./..//%FF", 7], ["/%61%2f%ff", 7], ["/a/", 1],
    ["/", 0], ["", 0], ["/a/%", 0], ["/z", 0], ["/a/g", 0],
  ]) {
    assert.equal(guest.invoke("find_asset", Buffer.from(path)), id, `${name} ${path}`);
  }
  console.log(`${name} passed 15 path lookups`);
}

const routes = loadGuest(`${work}/spark_routes.wasm`);
const path = routes.invoke("serial_shared", 42, Float32Array);
assert.equal(path.length, 587);
assert.ok(path.every(Number.isFinite));
assert.deepEqual(path, routes.invoke("serial_shared", 42, Float32Array));
console.log("spark_routes reproduced 587 route values");

const save = readFileSync(`${work}/gdev/benchmarks/fixtures/maxed-carrying.bin`);
assert.equal(save.toString("ascii", 0, 8), "GDEVSAVE");
assert.equal(save.readUInt32LE(12), 26);
assert.equal(save.length, 20 + 4 * save.readUInt32LE(16));
const lanes = new Float32Array(save.buffer, save.byteOffset + 20, save.readUInt32LE(16));
const seeds = loadGuest(`${work}/gdev-seeds.wasm`);
const expected = readFileSync(new URL("./case-studies/gdev-seeds.tsv", import.meta.url), "utf8")
  .trim().split(/\s+/).slice(2).map(Number);
assert.deepEqual([...seeds.invoke("positions", lanes, Int32Array)], expected);
console.log(`gdev-seeds matched ${expected.length / 2} saved positions`);
