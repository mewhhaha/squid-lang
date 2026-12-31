// node scanner.mjs check|time|heap PATH_TO_LIB BUILD_DIR
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { loadGuest } from "../../tests/cli/instance.mjs";
import { heap } from "./meter.mjs";

const [action, lib, dir] = process.argv.slice(2);
const files = readdirSync(lib).filter(s => s.endsWith(".d.ts")).sort().map(f => readFileSync(join(lib, f)));
const fixtures = JSON.parse(readFileSync(join(dir, "fixtures.json"))).map(x => Buffer.from(x, "hex"));
const targets = Object.keys(JSON.parse(readFileSync(join(dir, "build.json"))).targets);
const load = name => loadGuest(join(dir, name + ".wasm"));
const guests = Object.fromEntries(targets.map(name => [name, load(name)]));
const emit = row => process.stdout.write(JSON.stringify(row) + "\n");
const hash = createHash("sha256");
let seed = 333;
function random() {
  seed ^= seed << 13;
  seed ^= seed >>> 17;
  seed ^= seed << 5;
  return seed >>> 0;
}
function shuffle(a) {
  for (let i = a.length - 1; i > 0; --i) {
    const j = random() % (i + 1);
    [a[i], a[j]] = [a[j], a[i]];
  }
  return a;
}

function reference(bytes) {
  const starts = [0];
  const rank = new Uint32Array(bytes.length + 1);
  // Match complete sequences starting at i. Malformed/truncated input
  // consumes only one byte. No decoding through UTF-16 offsets.
  for (let i = 0; i < bytes.length;) {
    const c = bytes[i++];
    if (c === 13 && bytes[i] === 10) ++i;
    else if (c === 226 && bytes[i] === 128 && (bytes[i + 1] === 168 || bytes[i + 1] === 169)) i += 2;
    else if (c !== 10 && c !== 13) continue;
    starts.push(i);
  }
  for (let i = 0, at = 0; i <= bytes.length; i++) {
    if (starts[at + 1] === i) at++;
    rank[i] = at;
  }
  return { count: starts.length, starts: Uint32Array.from(starts), rank,
    every_other: Uint32Array.from(starts.filter((_, i) => !(i & 1))),
    breaks: Uint32Array.from(starts.slice(1)) };
}
function equal(name, what, actual, expected, bytes) {
  if (actual.length === expected.length) {
    let i = 0;
    while (i < actual.length && actual[i] === expected[i]) ++i;
    if (i === actual.length) return;
  }
  assert.deepEqual(actual, expected, [name, what, bytes.length, bytes.subarray(0, 60).toString("hex")].join(" "));
}
function lookup(bytes, file, ref) {
  const positions = [0, bytes.length, bytes.length + 1, 0xffffffff];
  for (const pos of ref.starts) positions.push(pos - 1, pos, pos + 1);
  // Keep an identical query budget for all builds.
  for (let j = 0; j < 118 + (file < 65); ++j) positions.push(random() % (bytes.length + 1));
  shuffle(positions);
  const answers = Uint32Array.from(positions, q => ref.rank[Math.min(q >>> 0, bytes.length)]);
  const queries = Buffer.alloc(4 + bytes.length + 4 * answers.length);
  queries.writeUInt32LE(bytes.length);
  bytes.copy(queries, 4);
  positions.forEach((q, i) => queries.writeUInt32LE(q >>> 0, 4 + bytes.length + 4 * i));
  return { queries, answers };
}
function check(bytes, file) {
  hash.update(bytes);
  const ref = reference(bytes);
  let queries, answers;
  if (file !== undefined) {
    ({ queries, answers } = lookup(bytes, file, ref));
    hash.update(queries.subarray(4 + bytes.length));
  }
  for (const [name, guest] of Object.entries(guests)) {
    assert.equal(guest.invoke("count", bytes), ref.count, name);
    for (const k of ["starts", "breaks", "every_other", "rank"]) {
      equal(name, k, guest.invoke(k, bytes, Uint32Array), ref[k], bytes);
    }
    if (queries) equal(name, "queries", guest.invoke("queries", queries, Uint32Array), answers, bytes);
  }
  return [ref.count, answers?.length];
}

function validate() {
  const alphabet = [0, 10, 13, 226, 128, 168, 169];
  assert.equal(fixtures.length, 18);
  for (const bytes of fixtures) check(bytes);
  for (const t of targets.filter(t => t !== "stock")) {
    const omitted = load(t + "-no-first");
    for (const bytes of fixtures) assert.equal(omitted.invoke("count", bytes), reference(bytes).count - 1);
    for (const payload of ["index", "byte", "prev", "true"]) {
      const count = load(t + "-" + payload);
      for (const bytes of fixtures) assert.equal(count.invoke("count", bytes), reference(bytes).count);
    }
  }
  const spans = [[13], [10], [13, 10], [226, 128, 168], [226, 128, 169], [226, 13, 10], [226, 128]];
  let alignment = 0;
  for (const bytes of spans) for (let pre = 0; pre < 64; ++pre) for (const post of [0, 17]) {
    check(Buffer.concat([Buffer.alloc(pre, 65), Buffer.from(bytes), Buffer.alloc(post, 120)]));
    ++alignment;
  }
  assert.equal(alignment, 896);
  for (let i = 0; i < 512; ++i) {
    const text = Buffer.alloc(random() % 1025);
    for (let j = 0; j < text.length; ++j) {
      text[j] = random() & 1 ? random() & 255 : alphabet[random() % 7];
    }
    check(text);
  }
  let short = 0;
  for (let n = 0; n <= 5; ++n) {
    const buf = Buffer.alloc(n);
    for (let i = 0; i < 7 ** n; ++i) {
      for (let j = 0, k = i; j < n; ++j, k = Math.floor(k / 7)) buf[j] = alphabet[k % 7];
      check(buf);
      ++short;
    }
  }
  assert.equal(short, 19608);
  const all = Buffer.alloc(4 * 65536);
  for (let i = 0; i < 65536; ++i) all.set([226, i >>> 8, i & 255, 0], i * 4);
  check(all);
  emit({fixtures: fixtures.length, alignment, short, random: 512, triples: 65536, targets});
  const totals = [files.length, 0, 0, 0];
  seed = 333;
  files.forEach((bytes, i) => {
    const [lines, answers] = check(bytes, i);
    totals[1] += bytes.length;
    totals[2] += lines;
    totals[3] += answers;
  });
  assert.deepEqual(totals, [108, 3785075, 75441, 239564]);
  emit({files: totals[0], bytes: totals[1], starts: totals[2], ranks: totals[3], targets, sha256: hash.digest("hex")});
}

function sweep(target, what, loops, inputs = files, expected = 75441, guest = guests[target]) {
  let total = 0, checksum = 0;
  const start = process.hrtime.bigint();
  for (let n = 0; n < loops; ++n) for (const text of inputs) {
    if (what === "count") {
      total += guest.invoke("count", text);
    } else {
      const starts = guest.invoke(what, text, Uint32Array);
      total += starts.length;
      for (const offset of starts) checksum = (checksum + offset) >>> 0;
    }
  }
  const ns = Number(process.hrtime.bigint() - start);
  assert.equal(total, loops * expected);
  return {target, what, loops, ns, checksum, pages: guest.memory.buffer.byteLength / 65536};
}

function time() {
  emit({node: process.version, v8: process.versions.v8, files: files.length, seed});
  for (const what of ["count", "starts"]) {
    for (const target of ["buffered", "streaming"]) {
      for (let i = -6; i < 40; ++i) {
        const pair = i % 2 ? ["stock", target] : [target, "stock"];
        const rows = pair.map(t => sweep(t, what, 5));
        assert.equal(rows[0].checksum, rows[1].checksum);
        emit({pair: target, what, round: i, rows});
      }
    }
    for (let i = -4; i < 15; ++i) {
      const rows = shuffle([...targets]).map(t => sweep(t, what, 1));
      assert.equal(new Set(rows.map(r => r.checksum)).size, 1);
      emit({pair: "shuffle", what, round: i, rows});
    }
  }
  // Same shuffled queries as validation. Build each index once per file.
  // Both vector targets decline rank, so time their common word fallback.
  seed = 333;
  const packets = files.map((bytes, i) => lookup(bytes, i, reference(bytes)).queries);
  for (const [what, inputs, count] of [["queries", packets, 239564], ["rank", files, 3785183]]) {
    for (let i = -4; i < 15; ++i) {
      const pair = i % 2 ? ["stock", "words"] : ["words", "stock"];
      const rows = pair.map(t => sweep(t, what, 1, inputs, count));
      assert.equal(rows[0].checksum, rows[1].checksum);
      emit({pair: "words", what, round: i, rows});
    }
  }
}

if (action === "check") validate();
else if (action === "time") time();
else if (action === "heap") {
  const packets = files.map((bytes, i) => lookup(bytes, i, reference(bytes)).queries);
  for (const [what, inputs, count] of [["count", files, 75441], ["starts", files, 75441],
                                      ["queries", packets, 239564], ["rank", files, 3785183]]) {
    const control = sweep("stock", what, 1, inputs, count);
    for (const target of targets) {
      const m = load("meter-" + target);
      const {checksum} = sweep(target, what, 1, inputs, count, m);
      assert.equal(checksum, control.checksum);
      emit({what, target, files: inputs.length, count, checksum, ...heap(m)});
    }
  }
} else throw Error("select check, time or heap");
