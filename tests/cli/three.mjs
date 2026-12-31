// Compare three independently compiled ABI 8 guests to a host oracle. This
// also detects mistakes shared by the old backend and one of the new targets.
import assert from "node:assert/strict";
import { loadGuest } from "./instance.mjs";

const guests = process.argv.slice(2).map(path => loadGuest(path));
let checked = 0;
function check(name, value, expected) {
  for (const guest of guests) {
    const actual = guest.invoke(name, value);
    assert.equal(actual, expected | 0, name + " " + value);
  }
  ++checked;
}

let seed = 233;
const next = () => seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
const values = [...Array(258).keys(), 65535, 65536, 0x7fffffff, 0x80000000, 0xffffffff];
for (let i = 0; i < 8192; ++i) values.push(next());
for (const n of values) {
  const x = n ^ 99, y = (x + Math.imul(n, 31)) >>> 0;
  check("plus", n, n + 3);
  check("mix", n, n < y && n !== 0 ? x : y);
  check("choose", n, n === 33 ? 17 : n > 40 ? n + 11 : 3);
  check("narrow", n, (n ^ (((n + 211) & 255) >>> (n & 7))) & 255);
  const a = (n - 39) | 0, b = Math.imul(n, -5);
  check("signed", n, (n | 0) < 0 ? -a : a >> 3);
  check("mask", n, ((b << n) ^ (n >>> b)) | (b & n));
  check("merge", n, (n & 1) === 0 ? 2 * n - 5 : 2 * n + 103);
  const mask = n < 128 ? 0xaaaaffff00001111n : 0x0123456789abcdefn;
  const shift = BigInt(n & 63);
  const bits = BigInt.asUintN(64, (BigInt(n) << shift) + (mask >> shift) * 0x01000001n);
  check("wide", n, Number(BigInt.asIntN(32, (bits >> 32n) ^ bits)));
  const large = BigInt(n | 0) * -0x11111111n, small = large >> 11n;
  check("signed_wide", n, Number(BigInt.asIntN(32, large < small ? large : small + 17n)));
  check("ranges", n, n === 0 || n === 3 || (n >= 7 && n <= 13) ? 11 : n >= 5 && n <= 14 ? 9 : n + 4);
  check("products", n, n > 16 ? 4 * n + 2 : 2 * n - 4);
  check("modes", n, n < 33 ? 91 : 18);
  check("value", n, n < 7 ? 9 : n - 2);
  check("fallback", n, n < 7 ? 9 : n - 2);
  check("points", n, n * 3 + (n % 2 ? 12 : 5));
  check("find", n, n > 19 ? 348 : 4 + n * (n - 1) / 2);
  check("magnitude", n, Math.abs(n | 0));
  check("quotient", n, Math.floor(n / ((n >>> 17) | 1)) + n % 97);
  check("signed_parts", n, Math.trunc((n | 0) / -11) + (n | 0) % 7);
  check("high", n, Number((BigInt(n) << 21n) / 1000003n));
  const left = BigInt.asUintN(32, BigInt(n) << (shift & 31n) | BigInt(n) >> (32n - (shift & 31n)));
  const right = BigInt.asUintN(64, BigInt(n) >> shift | BigInt(n) << (64n - shift));
  for (const [width, value] of [[32, left], [64, right]]) {
    const digits = value.toString(2).padStart(width, "0");
    const leading = digits.match(/^0*/)[0].length, trailing = digits.match(/0*$/)[0].length;
    check("bits" + width, n, leading + 100 * trailing + 10000 * digits.replaceAll("0", "").length);
  }
  if (n < 258) {
    let m = 1;
    for (let i = 0; i < Math.min(30, n); ++i) m = (m * 3 + i) >>> 0;
    let acc = m;
    for (let i = 0; i < (m & 31); i += 2) acc = (acc * 2 + i) >>> 0;
    let result = (m + acc) >>> 0;
    for (let i = 1; i < Math.min(7, acc & 15); ++i) result = (result - i) >>> 0;
    check("chain", n, n === 19 ? m : (acc & 15) > 7 ? result : result + 3);
    // At 8 the old range unroller first rewrote (19,73) to (73,73).
    check("swap", n, n % 2 ? 7319 : 1973);
    check("cyclic", n, n % 2 ? 7319 : 1973);
    check("total", n, Math.floor(Math.min(173, n) / 2) ** 2);
    check("count", n, 33 + 3 * n);
  }
}

function scan(text) {
  let total = 1, lf = 0, crlf = 0;
  for (let i = 0; i < text.length; ++i) {
    if (text[i] === 10) ++lf;
    if (text[i] === 13 && text[i + 1] === 10) ++crlf;
    if (text[i] === 10 || (text[i] === 13 && text[i + 1] !== 10) ||
        (text[i] === 226 && text[i + 1] === 128 && [168, 169].includes(text[i + 2]))) ++total;
  }
  check("count_lines", text, total);
  check("count_lf", text, lf);
  check("count_only", text, text.length);
  check("count_crlf", text, crlf);
  check("first_lf", text, lf ? text.indexOf(10) : text.length);
  check("sample", text, text.length ? text[0] * 256 + text.at(-1) : 17);
  check("get", Uint32Array.from(text), text[7] ?? 3);
  for (const [name, ok, value] of [
    ["composite", !text.length || text[0] < text.length, !text.length ? 999 : text[text[0]]],
    ["discarded", text.length > 7, 3],
  ]) {
    if (ok) check(name, text, value);
    else {
      for (const g of guests) assert.throws(() => g.invoke(name, text), WebAssembly.RuntimeError);
      ++checked;
    }
  }
}
const alphabet = [0, 10, 13, 226, 128, 168, 169];
for (let length = 0; length <= 4; ++length) {
  for (let i = 0; i < alphabet.length ** length; ++i) {
    let code = i;
    const bytes = Buffer.alloc(length);
    for (let j = 0; j < length; ++j) {
      bytes[j] = alphabet[code % alphabet.length];
      code = Math.floor(code / alphabet.length);
    }
    scan(bytes);
  }
}
for (let i = 0; i < 128; ++i) {
  const input = Buffer.alloc(next() % 1025);
  for (let j = 0; j < input.length; ++j) input[j] = next() >>> 24;
  scan(input);
}
console.log(JSON.stringify({ checked, guests: guests.length }));
