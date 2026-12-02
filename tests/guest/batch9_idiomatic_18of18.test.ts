import * as assert from "node:assert/strict";
import * as path from "node:path";
import { compileAndRun } from "./compile_helpers.ts";

const stdRoot = path.resolve("std");

Deno.test("Batch 9: base-100 text.append_u32 / from_u32 exactness and builder growth", async () => {
  const source = `
import * as text from "std/text"

io format_one (n: U32): #[U32] =>
  return text.from_u32 n

io format_many (count: U32): U32 =>
  let out = text.builder ()
  for i in 0 .. count:
    out := text.append_u32 (i * 7919 + 13) self
    out := text.push 44 self
  let res = text.finish out
  let total = 0
  for scalar in res:
    total := self * 31 + scalar
  return total
`;

  await compileAndRun(source, (guest) => {
    const edgeValues = [
      0, 1, 2, 9, 10, 11, 19, 20, 42, 99, 100, 101, 109, 110, 199,
      999, 1000, 1001, 9999, 10000, 65535, 99999999, 100000000,
      1000000000, 2147483647, 4294967294, 4294967295,
    ];
    for (const v of edgeValues) {
      const scalars = Array.from(guest.call("format_one", v) as Uint32Array);
      const got = String.fromCodePoint(...scalars);
      assert.equal(got, String(v), `text.from_u32(${v})`);
    }
    for (const count of [0, 1, 8, 64, 512, 1024]) {
      let expected = 0;
      for (let i = 0; i < count; i++) {
        const s = String(((Math.imul(i, 7919) + 13) >>> 0)) + ",";
        for (let k = 0; k < s.length; k++) {
          expected = (Math.imul(expected, 31) + s.charCodeAt(k)) >>> 0;
        }
      }
      assert.equal(guest.call("format_many", count), expected, `format_many(${count})`);
    }
  }, { stdRoot });
});

Deno.test("Batch 9: 16-wide dual-load SIMD for iter.zip_arrays and iter.zip_views pipelines", async () => {
  const source = `
import * as iter from "std/iter"

io dot_lengths (args: #[U32]): U32 =>
  let n_left = args.at 0
  let n_right = args.at 1
  let seed = args.at 2
  let left = spark #[(seed + i * 17) & 0x3ff | i <- 0 .. n_left]
  let right = spark #[(seed + i * 31) & 0x3ff | i <- 0 .. n_right]
  return iter.zip_arrays left right
    |> iter.map (func pair =>
      let (a, b) = pair
      return a * b)
    |> iter.sum

io dot_chained_xor (args: #[U32]): U32 =>
  let n_left = args.at 0
  let n_right = args.at 1
  let seed = args.at 2
  let left = spark #[(seed + i * 13 + 3) | i <- 0 .. n_left]
  let right = spark #[(seed + i * 29 + 7) | i <- 0 .. n_right]
  return iter.zip_arrays left right
    |> iter.map (func pair =>
      let (a, b) = pair
      return (a * b) ^ (a + b))
    |> iter.map (func x => x + 5)
    |> iter.fold (func acc -> x => acc ^ x) 0

io dot_views (args: #[U32]): U32 =>
  let n_left = args.at 0
  let n_right = args.at 1
  let off_l = args.at 2
  let off_r = args.at 3
  let left = spark #[i * 3 + 1 | i <- 0 .. n_left]
  let right = spark #[i * 5 + 2 | i <- 0 .. n_right]
  let lv = left.view off_l n_left
  let rv = right.view off_r n_right
  return iter.zip_views lv rv
    |> iter.map (func pair =>
      let (a, b) = pair
      return a * b)
    |> iter.sum
`;

  await compileAndRun(source, (guest) => {
    const pairs: Array<[number, number, number]> = [
      [0, 0, 7],
      [0, 17, 7],
      [17, 0, 7],
      [1, 1, 11],
      [15, 15, 19],
      [16, 16, 23],
      [17, 17, 29],
      [32, 32, 31],
      [33, 33, 37],
      [16, 17, 41],
      [17, 16, 43],
      [19, 37, 47],
      [37, 19, 53],
      [100, 100, 0xffff_fff0],
    ];
    for (const [nl, nr, seed] of pairs) {
      const n = Math.min(nl, nr);
      let expDot = 0;
      let expXor = 0;
      for (let i = 0; i < n; i++) {
        const al = ((seed + Math.imul(i, 17)) >>> 0) & 0x3ff;
        const ar = ((seed + Math.imul(i, 31)) >>> 0) & 0x3ff;
        expDot = (expDot + Math.imul(al, ar)) >>> 0;

        const bl = (seed + Math.imul(i, 13) + 3) >>> 0;
        const br = (seed + Math.imul(i, 29) + 7) >>> 0;
        const term = (((Math.imul(bl, br) ^ ((bl + br) >>> 0)) >>> 0) + 5) >>> 0;
        expXor = (expXor ^ term) >>> 0;
      }
      assert.equal(guest.call("dot_lengths", Uint32Array.of(nl, nr, seed)), expDot, `dot_lengths(${nl},${nr})`);
      assert.equal(guest.call("dot_chained_xor", Uint32Array.of(nl, nr, seed)), expXor, `dot_chained_xor(${nl},${nr})`);
    }
    const viewCases: Array<[number, number, number, number]> = [
      [20, 20, 0, 0],
      [25, 30, 3, 5],
      [40, 22, 7, 2],
      [18, 18, 18, 0],
    ];
    for (const [nl, nr, ol, or_] of viewCases) {
      const n = Math.min(nl - ol, nr - or_);
      let exp = 0;
      for (let i = 0; i < n; i++) {
        const a = (Math.imul(ol + i, 3) + 1) >>> 0;
        const b = (Math.imul(or_ + i, 5) + 2) >>> 0;
        exp = (exp + Math.imul(a, b)) >>> 0;
      }
      assert.equal(guest.call("dot_views", Uint32Array.of(nl, nr, ol, or_)), exp, `dot_views(${nl},${nr},${ol},${or_})`);
    }
  }, { stdRoot });
});

Deno.test("Batch 9: polymorphic dispatch solving, associated strength reduction, and 16-wide masked range SIMD", async () => {
  const source = `
func transform value => if value % 5 == 0 then $Nothing else $Some (value * 3 + 1)
func transform_pos value => if value % 7 == 0 then $Some (value * 5 + 2) else $Nothing

io opt_callee (args: #[U32]): U32 =>
  let seed = args.at 0
  let n = args.at 1
  let total = 0
  for i in 0 .. n:
    let v = transform (seed + i)
    if let $Some x = v:
      total := self + x
  return total

io opt_pos_xor (args: #[U32]): U32 =>
  let seed = args.at 0
  let n = args.at 1
  let total = 0
  for i in 0 .. n:
    let v = transform_pos (seed + i)
    if let $Some x = v:
      total := self ^ (x * 3 + i)
  return total

io opt_inline (args: #[U32]): U32 =>
  let start = args.at 0
  let end_ = args.at 1
  let seed = args.at 2
  let total = 0
  for i in start .. end_:
    if let $Some x = (if (seed + i) % 3 == 0 then $Nothing else $Some ((seed + i) * 7 + 1)):
      total := self + x
  return total

io direct_masked (args: #[U32]): U32 =>
  let start = args.at 0
  let end_ = args.at 1
  let seed = args.at 2
  let total = 0
  for i in start .. end_:
    if (seed + i) % 11 != 0:
      total := self + (i * 2 + 1)
  return total
`;

  await compileAndRun(source, (guest) => {
    const seeds = [0, 1, 4, 5, 42, 0xffff_fff0, 0xffff_ffff];
    const counts = [0, 1, 4, 5, 15, 16, 17, 31, 32, 33, 100];
    for (const seed of seeds) {
      for (const n of counts) {
        let expCallee = 0;
        let expPosXor = 0;
        for (let i = 0; i < n; i++) {
          const v = (seed + i) >>> 0;
          if (v % 5 !== 0) {
            expCallee = (expCallee + ((Math.imul(v, 3) + 1) >>> 0)) >>> 0;
          }
          if (v % 7 === 0) {
            const x = (Math.imul(v, 5) + 2) >>> 0;
            expPosXor = (expPosXor ^ ((Math.imul(x, 3) + i) >>> 0)) >>> 0;
          }
        }
        assert.equal(guest.call("opt_callee", Uint32Array.of(seed, n)), expCallee, `opt_callee(${seed},${n})`);
        assert.equal(guest.call("opt_pos_xor", Uint32Array.of(seed, n)), expPosXor, `opt_pos_xor(${seed},${n})`);
      }
    }
    const ranges: Array<[number, number, number]> = [
      [0, 0, 5],
      [10, 5, 5],
      [3, 4, 9],
      [3, 25, 17],
      [5, 45, 0xffff_fff8],
    ];
    for (const [start, end_, seed] of ranges) {
      let expInline = 0;
      let expDirect = 0;
      for (let i = start; i < end_; i++) {
        const v = (seed + i) >>> 0;
        if (v % 3 !== 0) {
          expInline = (expInline + ((Math.imul(v, 7) + 1) >>> 0)) >>> 0;
        }
        if (v % 11 !== 0) {
          expDirect = (expDirect + ((Math.imul(i, 2) + 1) >>> 0)) >>> 0;
        }
      }
      assert.equal(guest.call("opt_inline", Uint32Array.of(start, end_, seed)), expInline, `opt_inline(${start},${end_},${seed})`);
      assert.equal(guest.call("direct_masked", Uint32Array.of(start, end_, seed)), expDirect, `direct_masked(${start},${end_},${seed})`);
    }
  }, { stdRoot });
});

Deno.test("Batch 9: constant-prefix advance and zero-swap binary tail for 2-carry shift recurrences", async () => {
  const source = `
io fib_prefix_rem (seed: U32): U32 =>
  let a = 0
  let b = 1
  for _ in 0 .. (24 + seed % 16):
    let next = a + b
    a := b
    b := next
  return a

io fib_prefix_mask (seed: U32): U32 =>
  let a = 2
  let b = 1
  for _ in 0 .. (19 + (seed & 31)):
    let next = a + b
    a := b
    b := next
  return a ^ b

io xor_prefix_rem (seed: U32): U32 =>
  let a = 0x1234_5678
  let b = 0x9abc_def1
  for _ in 0 .. (7 + seed % 9):
    let next = a ^ b
    a := b
    b := next
  return a

io fib_dynamic (args: #[U32]): U32 =>
  let start = args.at 0
  let end_ = args.at 1
  let a = args.at 2
  let b = args.at 3
  for _ in start .. end_:
    let next = a + b
    a := b
    b := next
  return a
`;

  function refRec(a0: number, b0: number, steps: number, isXor: boolean): [number, number] {
    let a = a0 >>> 0;
    let b = b0 >>> 0;
    for (let i = 0; i < steps; i++) {
      const next = isXor ? ((a ^ b) >>> 0) : ((a + b) >>> 0);
      a = b;
      b = next;
    }
    return [a, b];
  }

  await compileAndRun(source, (guest) => {
    for (const seed of [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 23, 31, 32, 0xffff_ffff]) {
      const [fA] = refRec(0, 1, 24 + (seed % 16), false);
      assert.equal(guest.call("fib_prefix_rem", seed), fA, `fib_prefix_rem(${seed})`);

      const [lA, lB] = refRec(2, 1, 19 + (seed & 31), false);
      assert.equal(guest.call("fib_prefix_mask", seed), (lA ^ lB) >>> 0, `fib_prefix_mask(${seed})`);

      const [xA] = refRec(0x1234_5678, 0x9abc_def1, 7 + (seed % 9), true);
      assert.equal(guest.call("xor_prefix_rem", seed), xA, `xor_prefix_rem(${seed})`);
    }
    const dynCases: Array<[number, number, number, number]> = [
      [0, 0, 0, 1],
      [5, 2, 7, 11],
      [0, 1, 0, 1],
      [0, 2, 0, 1],
      [0, 3, 0, 1],
      [0, 4, 0, 1],
      [0, 5, 0, 1],
      [0, 6, 0, 1],
      [0, 7, 0, 1],
      [0, 8, 0, 1],
      [0, 9, 0, 1],
      [0, 15, 0, 1],
      [0, 16, 0, 1],
      [0, 17, 0, 1],
      [3, 43, 0xffff_fffe, 0xffff_ffff],
    ];
    for (const [s, e, a0, b0] of dynCases) {
      const steps = e > s ? e - s : 0;
      const [expA] = refRec(a0, b0, steps, false);
      assert.equal(guest.call("fib_dynamic", Uint32Array.of(s, e, a0, b0)), expA, `fib_dynamic(${s},${e})`);
    }
  }, { stdRoot });
});

Deno.test("Batch 9: 4-wide SIMD constant-divisor U32 div/rem and array.generate vectorization", async () => {
  const source = `
import * as array from "std/array"

io div_rem_spark (vals: #[U32]): #[U32] =>
  return spark #[
    (x / 1 + x % 1)
      ^ ((x / 3) ^ (x % 3))
      ^ ((x / 5) ^ (x % 5))
      ^ ((x / 7) ^ (x % 7))
      ^ ((x / 9) ^ (x % 9))
      ^ ((x / 10) ^ (x % 10))
      ^ ((x / 641) ^ (x % 641))
      ^ ((x / 0x7fff_ffff) ^ (x % 0x7fff_ffff))
      ^ ((x / 0x8000_0001) ^ (x % 0x8000_0001))
      ^ ((x / 0xffff_ffff) ^ (x % 0xffff_ffff))
    | x <- vals
  ]

io gen_u32 (args: #[U32]): #[U32] =>
  let n = args.at 0
  let seed = args.at 1
  return array.generate n (func i => return (seed + i / 7) % 16)

io gen_u8 (n: U32): #[U8] =>
  return array.generate n (func i => return U32.to_u8 ((i / 3 + i % 5) & 255))

io gen_bool (n: U32): #[U32] =>
  let arr = array.generate n (func i => return (i % 7) < 3)
  return spark #[if b then 1 else 0 | b <- arr]

io gen_f32_nan (n: U32): #[U32] =>
  let arr = array.generate n (func i =>
    let z: F32 = 0.0
    return if i % 3 == 0 then z / z else i.to_f32 * 0.5)
  return spark #[x.to_bits | x <- arr]
`;

  await compileAndRun(source, (guest) => {
    const dividends = Uint32Array.of(
      0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 14, 15, 16,
      640, 641, 642, 1281, 1282, 65535, 65536, 1000000,
      0x7fff_fffe, 0x7fff_ffff, 0x8000_0000, 0x8000_0001, 0x8000_0002,
      0xffff_fffd, 0xffff_fffe, 0xffff_ffff, 123456789,
    );
    const divs = [1, 3, 5, 7, 9, 10, 641, 0x7fff_ffff, 0x8000_0001, 0xffff_ffff];
    const got = Array.from(guest.call("div_rem_spark", dividends) as Uint32Array);
    assert.equal(got.length, dividends.length);
    for (let i = 0; i < dividends.length; i++) {
      const x = dividends[i] >>> 0;
      let exp = ((Math.floor(x / 1) + (x % 1)) >>> 0);
      for (let di = 1; di < divs.length; di++) {
        const d = divs[di];
        const q = Math.floor(x / d) >>> 0;
        const r = (x % d) >>> 0;
        exp = (exp ^ ((q ^ r) >>> 0)) >>> 0;
      }
      assert.equal(got[i], exp, `div_rem_spark[${i}] (x=${x})`);
    }

    for (const n of [0, 1, 3, 4, 5, 15, 16, 17, 35]) {
      const seed = 42;
      const u32Got = Array.from(guest.call("gen_u32", Uint32Array.of(n, seed)) as Uint32Array);
      assert.equal(u32Got.length, n);
      for (let i = 0; i < n; i++) {
        assert.equal(u32Got[i], ((seed + Math.floor(i / 7)) >>> 0) % 16, `gen_u32(${n})[${i}]`);
      }

      const u8Got = Array.from(guest.call("gen_u8", n) as Uint8Array);
      assert.equal(u8Got.length, n);
      for (let i = 0; i < n; i++) {
        assert.equal(u8Got[i], (Math.floor(i / 3) + (i % 5)) & 255, `gen_u8(${n})[${i}]`);
      }

      const boolRaw = Array.from(guest.call("gen_bool", n) as Uint32Array);
      assert.equal(boolRaw.length, n);
      for (let i = 0; i < n; i++) {
        assert.equal(boolRaw[i], (i % 7) < 3 ? 1 : 0, `gen_bool(${n})[${i}]`);
      }

      const f32Bits = Array.from(guest.call("gen_f32_nan", n) as Uint32Array);
      assert.equal(f32Bits.length, n);
      const dv = new DataView(new ArrayBuffer(4));
      for (let i = 0; i < n; i++) {
        if (i % 3 === 0) {
          assert.equal(f32Bits[i], 0x7fc0_0000, `gen_f32_nan(${n})[${i}] canonical NaN`);
        } else {
          dv.setFloat32(0, i * 0.5, true);
          assert.equal(f32Bits[i], dv.getUint32(0, true), `gen_f32_nan(${n})[${i}]`);
        }
      }
    }
  }, { stdRoot });
});

Deno.test("Batch 9: Stein binary GCD strength reduction for Euclidean U32 remainder loops", async () => {
  const cleanSource = `
io gcd_not_ne (args: #[U32]): U32 =>
  let left = args.at 0
  let right = args.at 1
  for ever:
    if Bool.not (right != 0):
      break
    let remainder = left % right
    left := right
    right := remainder
  return left + right

io gcd_eq_zero (args: #[U32]): U32 =>
  let a = args.at 0
  let b = args.at 1
  for ever:
    if b == 0:
      break
    let r = a % b
    a := b
    b := r
  return a ^ (b << 1)

io gcd_not_kw (args: #[U32]): U32 =>
  let a = args.at 0
  let b = args.at 1
  for ever:
    if not (0 != b):
      break
    let r = a % b
    a := b
    b := r
  return a
`;
  function refGcd(a: number, b: number): number {
    let x = a >>> 0;
    let y = b >>> 0;
    while (y !== 0) {
      const r = x % y;
      x = y;
      y = r;
    }
    return x >>> 0;
  }

  await compileAndRun(cleanSource, (guest) => {
    const edges = [
      0, 1, 2, 3, 4, 7, 8, 12, 15, 16, 42, 100, 7919, 104729,
      0x7fff_ffff, 0x8000_0000, 0x8000_0001, 0xffff_fffe, 0xffff_ffff,
    ];
    for (const a of edges) {
      for (const b of edges) {
        const exp = refGcd(a, b);
        assert.equal(guest.call("gcd_not_ne", Uint32Array.of(a, b)), exp, `gcd_not_ne(${a},${b})`);
        assert.equal(guest.call("gcd_eq_zero", Uint32Array.of(a, b)), exp, `gcd_eq_zero(${a},${b})`);
        assert.equal(guest.call("gcd_not_kw", Uint32Array.of(a, b)), exp, `gcd_not_kw(${a},${b})`);
      }
    }
  }, { stdRoot });
});


Deno.test("Batch 9: 16-wide Hillis-Steele i32x4 SIMD for iter.scan_state associative scan-reduce", async () => {
  const source = `
import * as iter from "std/iter"

io scan_add_sum (vals: #[U32]): U32 =>
  return iter.from_array vals
    |> iter.scan_state 0 (func acc -> value => return acc + value)
    |> iter.sum

io scan_add_init_fold (vals: #[U32]): U32 =>
  return iter.from_array vals
    |> iter.scan_state 0x9e37_79b9 (func st -> value => return st + value)
    |> iter.fold (func acc -> x => return acc + x) 0x1234_5678

io scan_add_xor_fold (vals: #[U32]): U32 =>
  return iter.from_array vals
    |> iter.scan_state 77 (func st -> value => return value + st)
    |> iter.fold (func acc -> x => return acc ^ x) 0x55aa_1133

io scan_xor_sum (vals: #[U32]): U32 =>
  return iter.from_array vals
    |> iter.scan_state 0xdead_beef (func st -> value => return st ^ value)
    |> iter.sum

io scan_xor_xor_own (vals: #[U32]): U32 =>
  return iter.from_array vals
    |> iter.scan_state 0x1357_9bdf (func st -> value => return st ^ value)
    |> iter.fold_own (func (acc: own U32) -> x => return x ^ acc) 0x2468_ace0
`;

  function refScan(vals: Uint32Array, initSt: number, scanXor: boolean, initAcc: number, redXor: boolean): number {
    let st = initSt >>> 0;
    let acc = initAcc >>> 0;
    for (let i = 0; i < vals.length; i++) {
      st = (scanXor ? (st ^ vals[i]) : (st + vals[i])) >>> 0;
      acc = (redXor ? (acc ^ st) : (acc + st)) >>> 0;
    }
    return acc >>> 0;
  }

  await compileAndRun(source, (guest) => {
    const lengths = [0, 1, 2, 3, 4, 7, 15, 16, 17, 31, 32, 33, 47, 48, 49, 64, 129, 257];
    for (const n of lengths) {
      const vals = new Uint32Array(n);
      for (let i = 0; i < n; i++) {
        vals[i] = ((Math.imul(i + 1, 0x9e37_79b1) ^ (i * 17)) + (i % 3 === 0 ? 0x8000_0001 : 0)) >>> 0;
      }
      assert.equal(guest.call("scan_add_sum", vals), refScan(vals, 0, false, 0, false), `scan_add_sum(n=${n})`);
      assert.equal(
        guest.call("scan_add_init_fold", vals),
        refScan(vals, 0x9e37_79b9, false, 0x1234_5678, false),
        `scan_add_init_fold(n=${n})`,
      );
      assert.equal(
        guest.call("scan_add_xor_fold", vals),
        refScan(vals, 77, false, 0x55aa_1133, true),
        `scan_add_xor_fold(n=${n})`,
      );
      assert.equal(
        guest.call("scan_xor_sum", vals),
        refScan(vals, 0xdead_beef, true, 0, false),
        `scan_xor_sum(n=${n})`,
      );
      assert.equal(
        guest.call("scan_xor_xor_own", vals),
        refScan(vals, 0x1357_9bdf, true, 0x2468_ace0, true),
        `scan_xor_xor_own(n=${n})`,
      );
    }
  }, { stdRoot });
});
