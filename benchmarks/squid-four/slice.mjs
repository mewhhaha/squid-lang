// Compare complete parser/binder records, including ordered errors and repeated
// answers from a shared tree. The observer never goes in the end-to-end build.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { join } from "node:path";
import { loadGuest } from "../../tests/cli/instance.mjs";
import { heap } from "./meter.mjs";

const [root, ...names] = process.argv.slice(2);
const action = names.at(-1)?.startsWith("--") ? names.pop() : "--check";
assert.ok(["--heap", "--time", "--check"].includes(action));
assert(names.length >= 2 && names[0] === "stock");
const sources = [
  ["empty.ts", ""],
  ["uses.ts", 'import {shared} from "./shared"; export const x = shared + 1;'],
  ["bad.ts", "function f(x: {a: string { let = (1 + ; ]"],
  ["duplicate.ts", "let x=1; let x=2; class X {} class X {}"],
  ["decorators.js", "@a export @b class A { private static x: boolean; readonly y: number; }"],
  ["plain.js", "export default class X { static x=1; async run() {} }"],
  ["typed.js", "interface J {j: string} public function f<T>(x:T):T{return x}"],
  ["comment.js", "/** @param {{x: y} o @param [a= @type {Array\<] } */\nfunction f() {}"],
  ["nested.ts", "const a = 1; function f(a: number){ let x = a; {let x=8;return () => x+a} }"],
  ["exports.ts", "export default 0; export default 1;"],
  ["m.tsx", "export default <div a={null} a={x}>{broken(}</div>"],
  ["template.ts", "/* unterminated"],
  ["unis.ts", "const λ=1;\u2028let λ=2;\r\n\u2029let \\u03bb=0;"],
  ["broken.ts", Buffer.from([0xe2, 0x80, 10, 0, 0xff, 13, 10, 125])],
  ["large.ts", Array.from({length: 1024}, (_, i) => "let key" + i + " = " + i + ";").join("\n")],
];
let seed = 333;
const random = () => (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0);
const lexemes = ["x", "let", "class", "export", "{", "}", "(", ")", "=", "[", "]", "/*", "*/", "?", "interface", "=>",
  "function", "public", "true", "return", "1", ":", "var", "\"x\"", "\\u0078", "=", ":", "+", "\r", "\u2029"];
for (let i = 0; i < 128; i++) {
  const count = 10 + random() % 70;
  const source = Array.from({length: count}, () => lexemes[random() % lexemes.length]).join(" ");
  sources.push([i % 2 ? "sample.js" : "sample.ts", source]);
}
const packets = sources.map(([name, text]) => Buffer.concat([Buffer.from(name + "\n"), Buffer.from(text)]));
const emit = row => process.stdout.write(JSON.stringify(row) + "\n");

function diagnostics(m) {
  let checked = 0;
  for (let size = 0; size <= 5; ++size) for (let row = 0; row < 4 ** size; ++row) {
    const starts = Uint32Array.from({length: size}, (_, i) => (row >> (2*i)) & 3);
    const prefix = [[0, 1], [1, 2]];
    for (const pos of starts) if (prefix.at(-1)[0] !== pos) prefix.push([pos, pos + 9]);
    const want = [prefix.length + 1, ...prefix.flat(), 2, 3, 0, 0, 1, 1, prefix.length, 2, 2, 1];
    assert.deepEqual([...m.invoke("diagnostics", starts, Uint32Array)], want);
    checked++;
  }
  return checked;
}
function tables(m) {
  let reads = 0;
  for (const n of [...Array.from({length: 129}, (_, i) => i), 255, 256, 511, 512, 1024, 4096]) {
    const symbols = new Map(Array.from({length: n}, (_, i) => [i, i + 1]));
    const out = [];
    for (let i = 0; i < 3; i++) {
      if (i === 1) symbols.set(0, 88);
      if (i === 2) symbols.set(n, 99);
      out.push(symbols.size);
      for (let k = 0; k < n + 2; k++) {
        const value = symbols.get(k) ?? 0;
        out.push(value, value, 0, 0);
        reads += 4;
      }
    }
    assert.deepEqual(m.invoke("collisions", n, Uint32Array), Uint32Array.from(out));
  }
  return reads;
}
function inspect(words, totals) {
  let at = 1;
  for (let j = 0; j < 2; ++j) {
    at++;  // root
    totals.parse += words[at++];
    totals.script += words[at++];
    at += 1 + 3 * words[at];
    totals.unclosed += words[at];
    at += 1 + 4 * words[at];
    const errors = words[at++];
    totals.bind += errors;
    for (let i = 0; i < errors; ++i) at += 4 + 3 * words[at + 3];
  }
  totals.nodes += words[0];
  totals.queries += words.at(-1);
  assert(at + 5 * words[0] < words.length);
}
function measure(program, entry, type) {
  const targets = new Map(names.map(tag => {
    const file = (action === "--heap" ? "meter-" : "") + program + ".wasm";
    return [tag, loadGuest(join(root, tag, file), { serialDispatch: true })];
  }));
  let expected;
  for (let round = action === "--time" ? -6 : 0; round < (action === "--time" ? 24 : 1); ++round) {
    const at = Math.floor((round + 6) / 2) % names.length;
    const order = names.slice(at).concat(names.slice(0, at));
    for (const tag of round % 2 ? order.reverse() : order) {
      const m = targets.get(tag);
      let checksum = 0, bytes = 0;
      const start = process.hrtime.bigint();
      for (const input of packets) {
        const words = m.invoke(entry, input, type);
        bytes += words.byteLength;
        for (const x of words) checksum = (checksum + x) >>> 0;
      }
      const wall_us = Number(process.hrtime.bigint() - start) / 1000;
      expected ??= {bytes, checksum};
      assert.deepEqual({bytes, checksum}, expected);
      const result = {program, tag, cases: packets.length, output_bytes: bytes, checksum};
      emit(action === "--time" ? {...result, round, wall_us} : {...result, ...heap(m)});
    }
  }
}
for (const [program, entry, type] of [
  ["slice", "observe", Uint32Array], ["parser", "parser_run", Uint8Array], ["bind", "bind_run", Uint8Array],
]) {
  if (action !== "--check") {
    measure(program, entry, type);
    continue;
  }
  const reference = [];
  for (const name of names) {
    const m = loadGuest(join(root, name, program + ".wasm"), { serialDispatch: true });
    const stats = {};
    if (program === "slice") {
      stats.insertions = diagnostics(m);
      stats.table_reads = tables(m);
      stats.tree = {nodes: 0, queries: 0, parse: 0, script: 0, unclosed: 0, bind: 0};
    }
    const hash = createHash("sha256");
    let bytes = 0;
    for (let i = 0; i < packets.length; ++i) {
      const actual = m.invoke(entry, packets[i], type);
      if (name === names[0]) reference.push(actual);
      else assert.deepEqual(actual, reference[i], name + " " + entry + " " + i);
      if (stats.tree) inspect(actual, stats.tree);
      hash.update(actual);
      bytes += actual.byteLength;
    }
    if (stats.tree) for (const [k, v] of Object.entries(stats.tree)) assert(v > 0, k);
    emit({program, name, cases: packets.length, ...stats, bytes, sha256: hash.digest("hex")});
  }
}
