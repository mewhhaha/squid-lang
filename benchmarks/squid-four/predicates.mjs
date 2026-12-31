// Concrete checks include every Unicode code point, all tag boundaries,
// high aliases of the last mask, and a deterministic U32 tail.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { loadGuest } from "../../tests/cli/instance.mjs";

const dir = process.argv[2];
const build = JSON.parse(readFileSync(join(dir, "build.json")));
let seed = 333;
const random = () => {
  seed ^= seed << 13;
  seed ^= seed >>> 17;
  seed ^= seed << 5;
  return seed >>> 0;
};
const values = Uint32Array.from({ length: 0x110000 + 512 + 333333 }, (_, i) =>
  i < 0x110000 ? i : i < 0x110200 ? 0xffffffff - (i - 0x110000) : random());

for (const [group, details] of Object.entries(build)) {
  const guest = t => loadGuest(join(dir, group + "-" + t + ".wasm"));
  const targets = Object.keys(details.targets).filter(t => t !== "stock");
  const stock = guest("stock");
  const others = targets.map(guest);
  for (const x of values) {
    const expected = stock.invoke("packed", x);
    for (const other of others) assert.equal(other.invoke("packed", x), expected);
  }
  for (const value of Object.keys(details.controls)) {
    const bad = guest("words-" + value);
    assert.equal(bad.invoke("packed", +value), stock.invoke("packed", +value) ^ 1);
    assert.equal(bad.invoke("packed", +value + 1), stock.invoke("packed", +value + 1));
  }
  console.log(JSON.stringify({group, inputs: values.length, per_target: values.length * details.predicates.length,
    predicates: details.predicates.length, targets}));
}
