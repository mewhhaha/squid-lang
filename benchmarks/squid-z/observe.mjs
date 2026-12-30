// Compare complete outputs. Each directory contains three Wasm modules built
// with observers/*.sq as the entry point, next to the client's src directory.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { loadGuest } from "../../tests/cli/instance.mjs";

const [lib, input, ...dirs] = process.argv.slice(2);
assert(dirs.length > 0);
const declarations = readdirSync(lib).filter(s => s.endsWith(".d.ts")).sort()
  .map(s => readFileSync(join(lib, s)));
assert.equal(declarations.length, 108);
const versions = readFileSync(input);
const hash = data => createHash("sha256").update(data).digest("hex");

function probes(facts) {
  const values = new Map();
  function add(data) {
    const bytes = Buffer.from(data);
    values.set(bytes.toString("hex"), bytes);
  }
  for (const x of [[], [0], [255], [192, 128], [237, 160, 128], [240, 159], "λ", "in", "in\0", "instanceof"]) add(x);
  for (const row of facts) {
    const key = Buffer.from(row.slice(9));
    if (!key.length) continue;
    for (let i = 0; i <= key.length; ++i) {
      add(key.subarray(0, i));
      for (const byte of [0, 35, 65, 95, 97, 122, 128, 255]) {
        const variant = Buffer.from([...key, byte]);
        variant[i] = byte;
        add(variant);
        add(variant.subarray(0, key.length));
      }
    }
  }
  assert(values.size >= 3626);
  return [...values.values()];
}

const results = [];
let reference;
for (const dir of dirs) {
  const guest = loadGuest(join(dir, "scan.wasm"));
  const facts = [...Array.from({ length: 168 }, (_, i) => i), 0xffffffff]
    .map(i => guest.invoke("facts", i, Uint32Array));
  for (let i = 0; i < 167; ++i) assert.equal(facts[i][0], i);
  for (const i of [167, 168]) assert.deepEqual(facts[i], facts[0]);
  const suggestions = Buffer.from(guest.invoke("suggestions", 0, Uint8Array)).toString().trimEnd().split("\n");
  assert.equal(suggestions.length, 79);
  const keywords = new Map(facts.slice(0, 167).filter(f => f[5])
    .map(f => [Buffer.from(f.slice(9)).toString("hex"), f[0]]));
  assert.deepEqual(suggestions, [...keywords.keys()].map(x => Buffer.from(x, "hex").toString())
    .filter(x => x.length > 2).sort());
  const identifier = guest.invoke("keyword", Buffer.from("abc"));
  const probesIn = probes(facts);
  const answers = probesIn.map(s => {
    const actual = guest.invoke("keyword", s);
    assert.equal(actual, keywords.get(s.toString("hex")) ?? identifier, s.toString("hex"));
    return actual;
  });
  const scans = declarations.map(text => guest.invoke("scan", text, Uint32Array));
  const triples = Buffer.concat(scans.map(x => Buffer.from(x.buffer)));
  assert.equal(triples.length, 218494 * 12);
  assert.equal(hash(triples), "0e37242eeac789381009c40eb3777b14a6214c4c3a157937293b11e593b36860");

  const requests = loadGuest(join(dir, "requests.wasm")).invoke("requests", 0);
  assert.equal(requests, 8192);
  const semver = loadGuest(join(dir, "versions.wasm"));
  const matrix = semver.invoke("compare", versions, Int32Array);
  assert.equal(matrix.length, 90000);
  const rows = Array.from({ length: 300 }, (_, i) => [...matrix.subarray(i * 300, i * 300 + 300)]);
  const matrixHash = hash(JSON.stringify(rows) + "\n");
  assert.equal(matrixHash, "a7360599392d4e51d06d8d11cbda9955e0e9a1f73b4f9669eaa1c85fbdc30b72");
  const updates = Buffer.from(semver.invoke("updates", versions, Uint8Array)).toString().trimEnd().split("\n");
  assert.equal(updates.length, 1200);
  const expected = versions.toString().split("\n").flatMap(s => {
    const [a, b, c, , build] = s.split("|");
    return [[(Number(a) + 1) >>> 0, 0, 0].join("."), [a, (Number(b) + 1) >>> 0, 0].join("."),
      [a, b, (Number(c) + 1) >>> 0].join("."), [a, b, c].join(".") + "-0" + (build ? "+" + build : "")];
  });
  assert.deepEqual(updates, expected);
  const upper = Buffer.from(semver.invoke("upper", 0, Uint8Array)).toString();
  assert.equal(upper, "<21.35.0-0");
  const current = { facts, suggestions, answers, scans, matrix, updates, requests, upper };
  if (reference) assert.deepEqual(current, reference);
  else reference = current;
  results.push({ dir, probes: probesIn.length, triples: triples.length / 12, scanner: hash(triples),
    requests, upper, comparisons: matrix.length, matrixHash, updates: updates.length });
}
console.log(JSON.stringify(results));
