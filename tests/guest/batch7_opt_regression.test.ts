import * as assert from "node:assert/strict";
import * as path from "node:path";
import { compileAndRun } from "./compile_helpers.ts";

const stdRoot = path.resolve("std");

Deno.test("Batch A/B: U8 spark SIMD, 2-arm select, pow2 affine SIMD, 4x scalar & dot unroll, 8x histogram", async () => {
  const source = `
import * as array from "std/array"
import * as text from "std/text"
import * as bytes from "std/bytes"

io check_u8_spark (n: U32): U32 =>
  let buf = spark #[((i * 73 + 19) & 255).to_u8 | i <- 0 .. n]
  let shifted = spark #[(b + 7u8) ^ 0x5au8 | b <- buf]
  let acc = 0
  for i in 0 .. shifted.length:
    acc := self * 31 + shifted[i].to_u32
  return acc

io check_two_arm_select (seed: U32): U32 =>
  let values = spark #[i * 3 | i <- 0 .. 17]
  let sum = 0
  for q in 0 .. 55:
    let needle = (seed + q) % 55
    let low = 0
    let high = values.length
    for ever:
      if not (low < high):
        break
      let mid = low + (high - low) / 2
      if values[mid] < needle:
        low := mid + 1
      else:
        high := mid
    if low < values.length and values[low] == needle:
      sum := self + low + 1
  return sum

io check_lcg_pow2 (n: U32): U32 =>
  let state = 12345
  let total = 0
  for _ in 0 .. n:
    state := self * 1664525 + 1013904223
    total := self + state / 65536
  return total ^ state

io check_fib_unroll (n: U32): U32 =>
  let a = 0
  let b = 1
  for _ in 0 .. n:
    let next = a + b
    a := b
    b := next
  return a

io check_strided_dot (size: U32): U32 =>
  let left = spark #[(i * 17 + 3) & 255 | i <- 0 .. (size * size)]
  let right = spark #[(i * 31 + 5) & 255 | i <- 0 .. (size * size)]
  let sum = 0
  for r in 0 .. size:
    for c in 0 .. size:
      let total = 0
      for k in 0 .. size:
        total := self + (left.at (r * size + k)) * (right.at (k * size + c))
      sum := self + total
  return sum

io check_histogram_unroll (n: U32): U32 =>
  let bins = array.fill 256 0
  if bins.length < 256:
    return panic "bins"
  let state = 77
  for _ in 0 .. n:
    state := self * 1664525 + 1013904223
    let bin = state / 65536 % 256
    bins[bin] := bins[bin] + 1
  let total = 0
  for i in 0 .. 256:
    total := self + bins[i] * (i + 1)
  return total ^ state

io check_text_and_bytes (seed: U32): U32 =>
  let b = text.builder ()
  b := text.append_u32 0 self
  b := text.push 44 self
  b := text.append_u32 seed self
  b := text.push 44 self
  b := text.append_u32 4294967295 self
  let t = text.finish b
  let h = 0
  for ch in t:
    h := self * 31 + ch
  let raw = spark #[((i * 13 + 7) & 255).to_u8 | i <- 0 .. 40]
  let found = case bytes.index_of_byte_view (raw.at 29) 5 35 (&raw[0 .. 40]) of
    $Some idx => idx
    $Nothing => 999
  return h ^ found
`;

  await compileAndRun(
    source,
    (guest) => {
      // U8 spark across empty, tail (<4), unaligned (19), and >16 (67) lengths
      for (const n of [0, 3, 19, 67]) {
        let acc = 0;
        for (let i = 0; i < n; i++) {
          const b = (Math.imul(i, 73) + 19) & 0xff;
          const s = ((b + 7) & 0xff) ^ 0x5a;
          acc = (Math.imul(acc, 31) + s) >>> 0;
        }
        assert.equal(guest.call("check_u8_spark", n), acc);
      }

      // 2-arm pure if_stmt select binary search
      for (const seed of [0, 7, 100]) {
        let sum = 0;
        for (let q = 0; q < 55; q++) {
          const needle = (seed + q) % 55;
          if (needle % 3 === 0 && needle / 3 < 17) {
            sum = (sum + needle / 3 + 1) >>> 0;
          }
        }
        assert.equal(guest.call("check_two_arm_select", seed), sum);
      }

      // Power-of-two div 16-wide SIMD LCG across tail (0, 3, 15, 16, 17, 100)
      for (const n of [0, 3, 15, 16, 17, 100]) {
        let state = 12345;
        let total = 0;
        for (let i = 0; i < n; i++) {
          state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
          total = (total + (state >>> 16)) >>> 0;
        }
        assert.equal(guest.call("check_lcg_pow2", n), (total ^ state) >>> 0);
      }

      // 4x scalar loop unroll (Fibonacci) across 0, 1, 2, 3, 4, 5, 39
      for (const n of [0, 1, 2, 3, 4, 5, 39]) {
        let a = 0;
        let b = 1;
        for (let i = 0; i < n; i++) {
          const next = (a + b) >>> 0;
          a = b;
          b = next;
        }
        assert.equal(guest.call("check_fib_unroll", n), a);
      }

      // 4x strided U32 dot-product across sizes 1, 3, 4, 7, 12
      for (const size of [1, 3, 4, 7, 12]) {
        const left = new Uint32Array(size * size);
        const right = new Uint32Array(size * size);
        for (let i = 0; i < size * size; i++) {
          left[i] = (Math.imul(i, 17) + 3) & 0xff;
          right[i] = (Math.imul(i, 31) + 5) & 0xff;
        }
        let sum = 0;
        for (let r = 0; r < size; r++) {
          for (let c = 0; c < size; c++) {
            let total = 0;
            for (let k = 0; k < size; k++) {
              total = (total + Math.imul(left[r * size + k], right[k * size + c])) >>> 0;
            }
            sum = (sum + total) >>> 0;
          }
        }
        assert.equal(guest.call("check_strided_dot", size), sum);
      }

      // 8x affine histogram unroll across 0, 3, 7, 8, 9, 131
      for (const n of [0, 3, 7, 8, 9, 131]) {
        const bins = new Uint32Array(256);
        let state = 77;
        for (let i = 0; i < n; i++) {
          state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
          const bin = (state >>> 16) & 0xff;
          bins[bin] = (bins[bin] + 1) >>> 0;
        }
        let total = 0;
        for (let i = 0; i < 256; i++) {
          total = (total + Math.imul(bins[i], i + 1)) >>> 0;
        }
        assert.equal(guest.call("check_histogram_unroll", n), (total ^ state) >>> 0);
      }

      // Zero-alloc text.append_u32 + SIMD bytes.index_of_byte_view
      const expectedText = "0,987654,4294967295";
      let h = 0;
      for (let i = 0; i < expectedText.length; i++) {
        h = (Math.imul(h, 31) + expectedText.charCodeAt(i)) >>> 0;
      }
      const raw = new Uint8Array(40);
      for (let i = 0; i < 40; i++) raw[i] = (i * 13 + 7) & 0xff;
      let expectedFound = 999;
      for (let i = 5; i < 35; i++) {
        if (raw[i] === raw[29]) {
          expectedFound = i;
          break;
        }
      }
      assert.equal(guest.call("check_text_and_bytes", 987654), (h ^ expectedFound) >>> 0);
    },
    { stdRoot },
  );
});
