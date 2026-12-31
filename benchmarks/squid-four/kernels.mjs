// Compare identical ordinary Squid kernels with and without primitive lowering.
// Only the "upstream" collector calls the pinned client's own scanner.
import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { loadGuest } from "../../tests/cli/instance.mjs";
import { reference } from "./lines.mjs";
import { heap } from "./meter.mjs";

const [action, lib, dir] = process.argv.slice(2);
const emit = row => process.stdout.write(JSON.stringify(row) + "\n");
const build = JSON.parse(readFileSync(join(dir, "build.json")));
const tags = part => Object.keys(build[part]);
const load = (part, tag) => loadGuest(join(dir, part + "-" + tag + ".wasm"));
const files = readdirSync(lib).filter(s => s.endsWith(".d.ts")).sort().map(f => readFileSync(join(lib, f)));
const size = 1 << 16;
function values(n) {
  let a = 0, b = 1, x = 33, y = 7, filtered = 0, sum = 0;
  for (let i = 0; i < n; ++i) {
    [a, b] = [b, (a + b) >>> 0];
    x = (Math.imul(x, 1664525) + 1013904223) >>> 0;
    y = ((y ^ (y >>> 9)) + 15) >>> 0;
    filtered += +(((Math.imul(i, 1664525) + 1013904223) & 7) < 3);
    sum = (sum + 2 * (Math.imul(i, i) + n)) >>> 0;
  }
  return {
    recurrence: { permute: n % 2 ? 7319 : 1973, fibonacci: a, affine: x, scramble: y },
    reduction: { direct: n, exact: n, twice: n, explicit: n, selected: Math.ceil(n / 2),
                 filtered_count: filtered, mapped_sum: sum },
  };
}

function check() {
  const cases = [...Array(129).keys(), 197, 2003, size].map(i => [i, values(i)]);
  for (const part of ["recurrence", "reduction"]) for (const tag of tags(part)) {
    const guest = load(part, tag);
    let checked = 0, mismatches = 0, first;
    for (const [n, answers] of cases) for (const [name, expected] of Object.entries(answers[part])) {
      const actual = guest.invoke(name, n) >>> 0;
      if (expected !== actual) {
        // Preserve the pinned compiler's result as a negative control.
        assert.equal(tag, "stock");
        assert.equal(name, "permute");
        first ??= {n, actual, expected};
        ++mismatches;
      }
      ++checked;
    }
    if (tag === "stock" && part === "recurrence") assert.deepEqual(first, {n: 8, actual: 7373, expected: 1973});
    emit({part, tag, checked, mismatches, first});
  }
  const guests = tags("collect").map(tag => load("collect", tag));
  function verify(text) {
    const ref = reference(text);
    for (const g of guests) {
      assert.equal(g.invoke("count", text), ref.count);
      assert.deepEqual(g.invoke("starts", text, Uint32Array), ref.starts);
    }
    return ref.count;
  }
  const alphabet = [0, 10, 13, 226, 128, 168, 169];
  let short = 0;
  for (let length = 0; length < 6; ++length) {
    for (let i = 0; i < 7 ** length; ++i) {
      const text = Buffer.alloc(length);
      for (let j = 0, k = i; j < length; ++j, k = Math.floor(k / 7)) text[j] = alphabet[k % 7];
      verify(text);
      ++short;
    }
  }
  const all = Buffer.alloc(4 * 65536);
  for (let i = 0; i < 65536; ++i) all.set([226, i >>> 8, i & 255, 0], i * 4);
  verify(all);
  const bytes = files.reduce((total, text) => total + text.length, 0);
  const starts = files.reduce((total, text) => total + verify(text), 0);
  assert.deepEqual([short, files.length, bytes, starts], [19608, 108, 3785075, 75441]);
  emit({part: "collect", targets: tags("collect"), short, triples: 65536, files: files.length, bytes, starts});
  for (const name of ["count", "starts"]) {
    const control = sweep(name, guests[0]);
    for (const tag of tags("collect")) {
      const meter = load("meter-collect", tag);
      assert.equal(sweep(name, meter), control);
      emit({part: "collect", tag, name, ...heap(meter)});
    }
  }
}

function sweep(name, guest) {
  let total = 0, sum = 0;
  for (const text of files) {
    if (name === "count") total += guest.invoke(name, text);
    else {
      const offsets = guest.invoke(name, text, Uint32Array);
      for (const x of offsets) sum = (sum + x) >>> 0;
      total += offsets.length;
    }
  }
  assert.equal(total, 75441);
  return total + sum;
}

function time() {
  const expected = values(size);
  for (const part of ["recurrence", "reduction", "collect"]) {
    const order = tags(part);
    const guests = Object.fromEntries(order.map(tag => [tag, load(part, tag)]));
    for (const name of part === "collect" ? ["count", "starts"] : Object.keys(expected[part])) {
      if (name === "permute") continue; // An incorrect answer is not a timing control.
      const oracle = part === "collect" ? sweep(name, guests.stock) : expected[part][name];
      const runs = 2 * order.length;
      for (let round = -4; round < runs; ++round) {
        const first = (round + runs) % order.length;
        const rotated = order.slice(first).concat(order.slice(0, first));
        for (const tag of round >= order.length ? rotated.reverse() : rotated) {
          const g = guests[tag];
          const batch = part === "collect" || tag.endsWith("-bits") ? 1 :
            (part === "reduction" && ["rebuild", "substitute"].includes(tag) &&
             ["direct", "exact", "twice", "explicit"].includes(name) ? 100000 : 32);
          let answer = 0;
          const begin = process.hrtime.bigint();
          for (let i = 0; i < batch; ++i) {
            answer += part === "collect" ? sweep(name, g) : g.invoke(name, size) >>> 0;
          }
          const ns = Number(process.hrtime.bigint() - begin);
          assert.equal(answer, batch * oracle, tag + "/" + name);
          emit({part, tag, name, round, ns, batch, ns_per_call: ns / batch, oracle});
        }
      }
    }
  }
}

if (action === "check") check();
else if (action === "time") time();
else throw Error("select check or time");
