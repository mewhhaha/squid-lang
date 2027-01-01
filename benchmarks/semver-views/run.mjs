import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { join } from "node:path";
import { loadGuest } from "../../tests/cli/instance.mjs";

const [dir, suite, rounds, ...tags] = process.argv.slice(2);
const real = suite === "semver";
const load = name => loadGuest(join(dir, name + ".wasm"));
const guests = Object.fromEntries(tags.map(tag => [tag, load(tag)]));
const packet = (...fields) => Buffer.from(fields.join("#"));
const invoke = (g, bytes) => g.invoke("observe", bytes) >>> 0;
let checks = 0;
function check(bytes, expected) {
  for (const [tag, g] of Object.entries(guests)) {
    assert.equal(invoke(g, bytes), expected, tag + " " + bytes);
  }
  checks++;
}

if (real) {
  // Independent expected membership, including serial next_minor then earliest.
  const cases = [
    ["", "1.0.0", true], ["||", "1", true], ["*", "0.0.0-0", true],
    ["<*", "0.0.0-0", false], ["1 || *", "2", true],
    ["<=21.34.x-0", "21.35.0-0", false], ["<=21.34.x-0", "21.34.99", true],
    ["1.2 - 3.4", "3.4.99", true], ["1.2 - 3.4", "3.5.0", false],
    ["^0.2.3", "0.3.0", false], ["~1.2.3", "1.2.4", true],
    ["=1.2.3+meta", "1.2.3+other", true], [">1.2.3-9", "1.2.3-10", true],
    ["<1.2.3-100000000000000000000", "1.2.3-99999999999999999999", true],
    ["=4294967295.0.0", "4294967295.0.0", true],
    [">1.0.0 <=2.0.0 || =3.0.0", "1", false],
  ];
  for (const [range, x, hit] of cases) check(packet(1, "one", range, "", x, x), hit ? 2 : 1);
  for (const [op, pred] of Object.entries({
    "<": d => d < 0, "<=": d => d <= 0, "=": d => d === 0,
    ">": d => d > 0, ">=": d => d >= 0,
  })) {
    for (let bound = 0; bound < 8; bound++) {
      for (let i = 0; i < 10; i++) {
        const a = op + bound + ".0.0", b = ">=8.0.0 <9.0.0";
        const x = i + ".0.0", result = pred(i - bound) || i === 8;
        check(packet(1, "both", a, b, x, x), result ? 2 : 1);
        check(packet(1, "one", a + " || " + b, "", x, x), result ? 2 : 1);
      }
    }
  }
  check(packet(1, "one", "* || bad", "", 1, 1), 4000000002);
  check(packet(1, "both", "*", "bad", 1, 1), 4000000003);
  check(packet(1, "one", "*", "", "01", 1), 4000000004);
} else {
  const rows = [[], [0], [1], [1, 0], [0, 1], [0, 0], [1, 1]];
  const encode = groups => groups.map(r => r.length ? r.join(",") : "*").join("|");
  function visit(groups) {
    const yes = !groups.length || groups.some(r => r.every(x => x === 1));
    for (let i = 0; i <= groups.length; i++) {
      check(packet(1, "both", encode(groups.slice(0, i)), encode(groups.slice(i)), 1, 0), yes ? 2 : 1);
    }
    check(packet(1, "one", encode(groups), "", 1, 0), yes ? 2 : 1);
    if (groups.length < 3) for (const r of rows) visit([...groups, r]);
  }
  visit([]);
  // Sentinel 99 traps when reached. Neither row suffix nor right span may run early.
  check(packet(1, "both", "0,99|1", "99", 1, 1), 2);
  check(packet(1, "one", "0,99", "", 1, 1), 1);
  check(packet(1, "both", "*", "bad", 1, 1), 4000000003);
  for (const tag of tags) {
    for (const [a, b] of [["1,99", ""], ["0", "99"]]) {
      assert.throws(() => invoke(load(tag), packet(1, "both", a, b, 1, 1)), /divide by zero/);
    }
  }
}

const miss = real ? ">=1.0.0 <2.0.0" : "3,2";
const hit = real ? "=3.0.0" : "3";
const sep = real ? " || " : "|";
const prefix = Array(12).fill(miss).join(sep);
const count = 4096;
const samples = {};
for (const [label, mode, a, b, even, odd] of [
  ["single", "one", prefix + sep + hit, "", true, false],
  ["first", "both", hit, prefix, true, true],
  ["last", "both", prefix, hit, true, false],
  ["miss", "both", prefix, miss, false, false],
]) {
  const input = n => packet(String(n).padStart(4, "0"), mode, a, b, 3, label === "first" ? 3 : 4);
  const bytes = input(count);
  let expected = 0;
  for (let i = 0; i < count; i++) {
    expected = (Math.imul(expected, 31) + ((i % 2 ? odd : even) ? 2 : 1)) >>> 0;
  }
  check(bytes, expected);
  const data = samples[label] = {};
  for (const tag of tags) {
    const record = data[tag] = {ms: []};
    if (!existsSync(join(dir, tag + "-meter.wasm"))) continue;
    for (const n of [0, count]) {
      const meter = load(tag + "-meter");
      assert.equal(invoke(meter, input(n)), n ? expected : 0);
      record[n ? "batch" : "setup"] = Object.fromEntries(
        ["allocations", "growths", "bytes", "peak"].map(key => {
          const read = meter.guest["meter_" + key];
          return [key, (read(0) >>> 0) + (read(1) >>> 0) * 2 ** 32];
        }));
    }
  }
  for (let r = -6; r < Number(rounds); r++) {
    const pos = (r + 6) % tags.length;
    const order = tags.slice(pos).concat(tags.slice(0, pos));
    for (const tag of r % 2 ? order.reverse() : order) {
      const start = process.hrtime.bigint();
      const actual = invoke(guests[tag], bytes);
      const ms = Number(process.hrtime.bigint() - start) / 1e6;
      assert.equal(actual, expected);
      if (r >= 0) data[tag].ms.push(ms);
    }
  }
}
console.log(JSON.stringify({checks, count, samples}));
