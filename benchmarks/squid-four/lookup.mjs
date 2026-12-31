// Compare the original index consumer over identical precomputed inputs.
// The mixed driver includes packet conversion, array construction and output copying.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { loadGuest } from "../../tests/cli/instance.mjs";
import { lookup, reference } from "./lines.mjs";
import { heap } from "./meter.mjs";

const [action, lib, dir] = process.argv.slice(2);
const emit = row => process.stdout.write(JSON.stringify(row) + "\n");
const tags = Object.keys(JSON.parse(readFileSync(join(dir, "build.json"))).batch);
const load = (kind, tag) => loadGuest(join(dir, kind + "-" + tag + ".wasm"));
const digest = createHash("sha256");
let bytes = 0, starts = 0, queries = 0, checksum = 0;
const inputs = readdirSync(lib).filter(s => s.endsWith(".d.ts")).sort().map((file, i) => {
  const data = readFileSync(join(lib, file));
  const ref = reference(data);
  const { answers, positions } = lookup(data, i, ref);
  const packet = new Uint32Array(1 + ref.count + positions.length);
  packet[0] = ref.count;
  packet.set(ref.starts, 1);
  packet.set(positions, 1 + ref.count);
  digest.update(packet);
  digest.update(answers);
  for (const n of answers) checksum = (checksum + n) >>> 0;
  bytes += data.length;
  starts += ref.count;
  queries += answers.length;
  return { offsets: ref.starts, packet, answers };
});
assert.deepEqual([inputs.length, bytes, starts, queries], [108, 3785075, 75441, 239564]);
const sha256 = digest.digest("hex");

if (action === "check") {
  for (const tag of tags) {
    const single = load("single", tag);
    const batch = load("batch", tag);
    const metered = load("meter-batch", tag);
    const arrays = [[], [0], [0, 1, 3, 5], [0, 128, 199, 222], [0, 1, 199, 199], [0, 0xffffffff]];
    for (const offsets of [...arrays.map(a => Uint32Array.from(a)), ...inputs.map(i => i.offsets)]) {
      const rank = q => Math.max(0, offsets.findLastIndex(i => i <= q));
      assert.equal(single.invoke("lookup", offsets), rank(12));
      assert.equal(single.invoke("start", offsets) >>> 0, offsets[2] ?? 0);
      assert.equal(single.invoke("between", offsets), rank(199) - rank(offsets[3] ?? 0));
    }
    for (const {packet, answers} of inputs) {
      for (const g of [batch, metered]) {
        assert.deepEqual(g.invoke("batch", packet, Uint32Array), answers, tag);
      }
    }
    emit({tag, inputBytes: bytes, files: inputs.length, starts, queries, checksum, sha256,
          singles: 3 * (arrays.length + inputs.length), ...heap(metered)});
  }
} else if (action === "time") {
  const guests = Object.fromEntries(tags.map(t => [t, load("batch", t)]));
  // Each position in the order occurs equally often for each build.
  for (let round = -4; round < 12; ++round) {
    const start = (round + 4) % tags.length;
    const order = tags.slice(start).concat(tags.slice(0, start));
    for (const tag of round & 4 ? order.reverse() : order) {
      const g = guests[tag];
      let total = 0, sum = 0;
      const before = process.hrtime.bigint();
      for (const {packet} of inputs) {
        const results = g.invoke("batch", packet, Uint32Array);
        total += results.length;
        for (const answer of results) sum = (sum + answer) >>> 0;
      }
      const ns = Number(process.hrtime.bigint() - before);
      assert.equal(total, queries);
      assert.equal(sum, checksum);
      emit({round, tag, ns, total, checksum: sum, sha256});
    }
  }
} else throw Error("select check or time");
