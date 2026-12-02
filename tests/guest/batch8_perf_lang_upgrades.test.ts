import * as assert from "node:assert/strict";
import * as path from "node:path";
import { compileAndRun } from "./compile_helpers.ts";

const stdRoot = path.resolve("std");

Deno.test("Batch 8: packed SoA spark/par_spark/par_reduce, FBIP reuse safety, and uniform F32 NaN canonicalization", async () => {
  const source = `
type Body is data = $Body { x: F32, y: F32, z: F32, mass: F32 }

func make_body (i: U32): Body =>
  let f = (i % 1024).to_f32 * 0.01
  return $Body {
    x: f,
    y: f * 0.5 - 2.0,
    z: f * 0.25,
    mass: 1.0 + (i % 16).to_f32 * 0.25
  }

func step_body (b: Body) -> (dt: F32): Body =>
  let inv_m = 1.0 / b.mass
  let nx = b.x + (b.z * inv_m - 0.02 * b.x) * dt
  let ny = b.y + (-9.81 * b.mass * inv_m) * dt
  let nz = b.z - 0.01 * b.x * dt
  return $Body { x: nx, y: ny, z: nz, mass: b.mass }

func step_body_alt (b: Body): Body =>
  return $Body { x: b.x + 1.0, y: b.y - 1.0, z: b.z * 2.0, mass: b.mass + 0.5 }

io soa_pipeline (n: U32): U64 =>
  let init = spark %[make_body i | i <- 0 .. n]
  let cur: *%[Body] = freeze init
  let dt: F32 = 0.016
  for _ in 0 .. 4:
    let next = par_spark %[step_body b dt | b <- cur]
    cur := freeze next
  return par_reduce 0u64 (func a -> b => a + b) #[(b.x.to_bits.to_u64 ^ (b.y.to_bits.to_u64 << 32u64)) | b <- cur]

io soa_alias_safety (n: U32): U64 =>
  let init = spark %[make_body i | i <- 0 .. n]
  let cur: *%[Body] = freeze init
  let a: *%[Body] = freeze (par_spark %[step_body b 0.016 | b <- cur])
  let b2: *%[Body] = freeze (par_spark %[step_body_alt b | b <- cur])
  let ha = par_reduce 0u64 (func x -> y => x + y) #[(p.x.to_bits.to_u64 ^ (p.mass.to_bits.to_u64 << 32u64)) | p <- a]
  let hb = par_reduce 0u64 (func x -> y => x + y) #[(p.x.to_bits.to_u64 ^ (p.mass.to_bits.to_u64 << 32u64)) | p <- b2]
  return ha ^ hb

type PairF is data = $PairF { a: F32, b: F32 }

io soa_nan_canonical (n: U32): U32 =>
  let ps = spark %[$PairF {
    a: if i % 3 == 0 then (0.0 / 0.0) else (i.to_f32 - 3.5),
    b: if i % 4 == 1 then (0.0 / 0.0) else (-0.0)
  } | i <- 0 .. n]
  let fp: *%[PairF] = freeze ps
  let out = par_spark %[$PairF { a: (p.a + 1.0) * 0.5, b: -p.b } | p <- fp]
  let fo: *%[PairF] = freeze out
  let bad = 0
  let i = 0
  for p in fo:
    let ref_a = (if i % 3 == 0 then (0.0 / 0.0) else (i.to_f32 - 3.5))
    let ref_b = (if i % 4 == 1 then (0.0 / 0.0) else (-0.0))
    let exp_a = ((ref_a + 1.0) * 0.5).to_bits
    let exp_b = (-ref_b).to_bits
    let ab = p.a.to_bits
    let bb = p.b.to_bits
    if ab != exp_a or bb != exp_b:
      bad := self + 1
    if (ab & 0x7f800000) == 0x7f800000 and ab != 0x7fc00000:
      bad := self + 1
    i := self + 1
  return bad
`;
  await compileAndRun(
    source,
    (guest) => {
      const f32 = Math.fround;
      const f32Bits = (v: number): bigint => {
        const buf = new ArrayBuffer(4);
        const dv = new DataView(buf);
        dv.setFloat32(0, f32(v), true);
        const u = dv.getUint32(0, true);
        if ((u & 0x7f800000) === 0x7f800000 && (u & 0x007fffff) !== 0) return 0x7fc00000n;
        return BigInt(u);
      };
      const mask64 = (v: bigint) => BigInt.asUintN(64, v);

      for (const n of [0, 1, 3, 4, 5, 7, 16, 17, 65]) {
        let bodies = Array.from({ length: n }, (_, i) => {
          const f = f32(f32(i % 1024) * f32(0.01));
          return {
            x: f,
            y: f32(f32(f * f32(0.5)) - f32(2.0)),
            z: f32(f * f32(0.25)),
            mass: f32(f32(1.0) + f32(f32(i % 16) * f32(0.25))),
          };
        });
        const dt = f32(0.016);
        const step = (b: typeof bodies[0]) => {
          const invM = f32(f32(1.0) / b.mass);
          return {
            x: f32(b.x + f32(f32(f32(b.z * invM) - f32(f32(0.02) * b.x)) * dt)),
            y: f32(b.y + f32(f32(f32(f32(-9.81) * b.mass) * invM) * dt)),
            z: f32(b.z - f32(f32(f32(0.01) * b.x) * dt)),
            mass: b.mass,
          };
        };
        const aliasA = bodies.map(step);
        const aliasB = bodies.map((b) => ({
          x: f32(b.x + f32(1.0)),
          y: f32(b.y - f32(1.0)),
          z: f32(b.z * f32(2.0)),
          mass: f32(b.mass + f32(0.5)),
        }));
        let expHa = 0n;
        let expHb = 0n;
        for (let i = 0; i < n; i++) {
          expHa = mask64(expHa + (f32Bits(aliasA[i].x) ^ (f32Bits(aliasA[i].mass) << 32n)));
          expHb = mask64(expHb + (f32Bits(aliasB[i].x) ^ (f32Bits(aliasB[i].mass) << 32n)));
        }
        assert.equal(BigInt.asUintN(64, guest.call("soa_alias_safety", n) as bigint), expHa ^ expHb, `soa_alias_safety(${n})`);

        for (let t = 0; t < 4; t++) bodies = bodies.map(step);
        let expSum = 0n;
        for (const b of bodies) {
          expSum = mask64(expSum + (f32Bits(b.x) ^ (f32Bits(b.y) << 32n)));
        }
        assert.equal(BigInt.asUintN(64, guest.call("soa_pipeline", n) as bigint), expSum, `soa_pipeline(${n})`);
        assert.equal(guest.call("soa_nan_canonical", n), 0, `soa_nan_canonical(${n})`);
      }
    },
    { stdRoot },
  );
});

Deno.test("Batch 8: 2D and 3D spark / par_spark with non-zero starts, empty dims, and unrolled/dynamic dim 2", async () => {
  const source = `
io grid2d (args: #[U32]): U32 =>
  if args.length < 4:
    return 0
  let y0 = args[0]
  let y1 = args[1]
  let x0 = args[2]
  let x1 = args[3]
  let a = spark #[y * 100 + x | y <- y0 .. y1, x <- x0 .. x1]
  let b = par_spark #[y * 100 + x | y <- y0 .. y1, x <- x0 .. x1]
  if a.length != b.length:
    return 0xffffffff
  let acc = a.length
  for i in 0 .. a.length:
    if i < b.length and a[i] != b[i]:
      return 0xfffffffe
    acc := self * 31 + a[i]
  return acc

io grid3d_const3 (args: #[U32]): U32 =>
  if args.length < 2:
    return 0
  let h = args[0]
  let w = args[1]
  let a = spark #[((oy * w + ox) * 3 + ch) & 255 | oy <- 0 .. h, ox <- 0 .. w, ch <- 0 .. 3]
  let b = par_spark #[((oy * w + ox) * 3 + ch) & 255 | oy <- 0 .. h, ox <- 0 .. w, ch <- 0 .. 3]
  if a.length != b.length:
    return 0xffffffff
  let acc = a.length
  for i in 0 .. a.length:
    if i < b.length and a[i] != b[i]:
      return 0xfffffffe
    acc := self * 131 + a[i]
  return acc

io grid3d_dyn (args: #[U32]): U32 =>
  if args.length < 4:
    return 0
  let h = args[0]
  let w = args[1]
  let c0 = args[2]
  let c1 = args[3]
  let b = par_spark #[oy * 1000 + ox * 10 + ch | oy <- 0 .. h, ox <- 0 .. w, ch <- c0 .. c1]
  let acc = b.length
  for i in 0 .. b.length:
    acc := self * 17 + b[i]
  return acc
`;
  await compileAndRun(
    source,
    (guest) => {
      const ref2d = (y0: number, y1: number, x0: number, x1: number) => {
        const vals: number[] = [];
        for (let y = y0; y < y1; y++) for (let x = x0; x < x1; x++) vals.push((y * 100 + x) >>> 0);
        let acc = vals.length >>> 0;
        for (const v of vals) acc = (Math.imul(acc, 31) + v) >>> 0;
        return acc;
      };
      for (const [y0, y1, x0, x1] of [[0, 0, 0, 5], [0, 5, 0, 0], [5, 2, 0, 3], [2, 6, 3, 8], [0, 1, 0, 1]]) {
        assert.equal(guest.call("grid2d", Uint32Array.of(y0, y1, x0, x1)), ref2d(y0, y1, x0, x1));
      }

      for (const [h, w] of [[0, 4], [4, 0], [1, 1], [5, 7]]) {
        const vals: number[] = [];
        for (let oy = 0; oy < h; oy++) {
          for (let ox = 0; ox < w; ox++) {
            for (let ch = 0; ch < 3; ch++) vals.push(((oy * w + ox) * 3 + ch) & 255);
          }
        }
        let acc = vals.length >>> 0;
        for (const v of vals) acc = (Math.imul(acc, 131) + v) >>> 0;
        assert.equal(guest.call("grid3d_const3", Uint32Array.of(h, w)), acc);
      }

      for (const [h, w, c0, c1] of [[2, 3, 0, 0], [2, 3, 1, 5], [3, 2, 4, 2], [2, 2, 0, 6]]) {
        const vals: number[] = [];
        for (let oy = 0; oy < h; oy++) {
          for (let ox = 0; ox < w; ox++) {
            for (let ch = c0; ch < c1; ch++) vals.push((oy * 1000 + ox * 10 + ch) >>> 0);
          }
        }
        let acc = vals.length >>> 0;
        for (const v of vals) acc = (Math.imul(acc, 17) + v) >>> 0;
        assert.equal(guest.call("grid3d_dyn", Uint32Array.of(h, w, c0, c1)), acc);
      }
    },
    { stdRoot },
  );
});

Deno.test("Batch 8: 64B affine U8 spark, 64B widening U8->U64/U32 sum, 32B AVX2 byte scan, and wrap-free index proofs", async () => {
  const source = `
io u8_affine_and_sum (args: #[U32]): U64 =>
  if args.length < 2:
    return 0u64
  let start = args[0]
  let n = args[1]
  let buf = spark #[((i * 73 + 19) & 255).to_u8 | i <- start .. (start + n)]
  let cbuf = spark #[42u8 | _ <- 0 .. n]
  let s64: U64 = 0u64
  for i in 0 .. buf.length:
    s64 := self + buf[i].to_u64
  let s32: U32 = 0
  for i in 0 .. cbuf.length:
    s32 := self + cbuf[i].to_u32
  return s64 ^ (s32.to_u64 << 32u64)

io scan_literal_mem0 (args: #[U32]): U32 =>
  if args.length < 3:
    return 0
  let len = args[0]
  let match_pos = args[1]
  let end_arg = args[2]
  let hay = spark #[
    if match_pos + 5 < len and i == match_pos then 69u8
    else if match_pos + 5 < len and i == match_pos + 1 then 82u8
    else if match_pos + 5 < len and i == match_pos + 2 then 82u8
    else if match_pos + 5 < len and i == match_pos + 3 then 79u8
    else if match_pos + 5 < len and i == match_pos + 4 then 82u8
    else if match_pos + 5 < len and i == match_pos + 5 then 58u8
    else if len >= 7 and i == 1 then 69u8
    else if len >= 7 and i == 2 then 82u8
    else if len >= 7 and i == 3 then 82u8
    else if len >= 7 and i == 4 then 79u8
    else if len >= 7 and i == 5 then 82u8
    else if len >= 7 and i == 6 then 33u8
    else 65u8
  | i <- 0 .. len]
  let limit = if end_arg < hay.length then end_arg else hay.length
  if limit > hay.length or limit < 6:
    return 0
  let scan_end = limit - 5
  let i = 0
  let hits = 0
  for ever:
    if i >= scan_end:
      break
    if hay[i] == 69u8:
      if hay[i + 1] == 82u8 and hay[i + 2] == 82u8 and hay[i + 3] == 79u8 and hay[i + 4] == 82u8 and hay[i + 5] == 58u8:
        hits := self + 1
    i := self + 1
  return hits
`;
  await compileAndRun(
    source,
    (guest) => {
      for (const start of [0, 7, 251]) {
        for (const n of [0, 1, 15, 16, 17, 63, 64, 65, 127, 128, 129, 257, 1000]) {
          let s64 = 0n;
          for (let k = 0; k < n; k++) {
            const i = (start + k) >>> 0;
            s64 += BigInt((Math.imul(i, 73) + 19) & 255);
          }
          const s32 = BigInt(Math.imul(n, 42) >>> 0);
          assert.equal(BigInt.asUintN(64, guest.call("u8_affine_and_sum", Uint32Array.of(start, n)) as bigint), s64 ^ (s32 << 32n), `u8_affine(${start}, ${n})`);
        }
      }

      for (const [len, pos, endArg, exp] of [
        [0, 0, 0, 0],
        [5, 0, 5, 0],
        [6, 0, 6, 1],
        [32, 0, 32, 1],
        [32, 26, 32, 1],
        [33, 27, 33, 1],
        [64, 31, 64, 1],
        [64, 32, 64, 1],
        [65, 59, 65, 1],
        [120, 77, 120, 1],
        [120, 77, 80, 0],
        [120, 999, 120, 0],
      ]) {
        assert.equal(guest.call("scan_literal_mem0", Uint32Array.of(len, pos, endArg)), exp, `scanLit(${len}, ${pos}, ${endArg})`);
      }
    },
    { stdRoot },
  );
});

Deno.test("Batch 8: 16-wide iter stream SIMD, 8-col tiled matmul + aliasing, unrolled/dynamic binary search, and 2-carry unroll", async () => {
  const source = `
import * as array from "std/array"
import * as iter from "std/iter"

io stream_map_sum (args: #[U32]): U32 =>
  if args.length < 2:
    return 0
  let seed = args[0]
  let n = args[1]
  let xs = spark #[(seed + i * 7919) & 0xffff | i <- 0 .. n]
  let a = iter.from_array xs |> iter.sum
  let b = iter.from_array xs |> iter.map (func v => return v * v + 3) |> iter.sum
  let c = iter.from_array xs
    |> iter.map (func v => return v + 5)
    |> iter.map (func v => return v * 7)
    |> iter.sum
  return a ^ b ^ c

io matmul_check (args: #[U32]): U32 =>
  if args.length < 2:
    return 0
  let size = args[0]
  let seed = args[1]
  if size > 64:
    return 0
  let total_cells = size * size
  let left = spark #[(seed + i * 17) & 255 | i <- 0 .. total_cells]
  let right = spark #[(seed + i * 31) & 255 | i <- 0 .. total_cells]
  let output = array.fill total_cells 0
  if left.length < total_cells or right.length < total_cells or output.length < total_cells:
    return panic "size"
  for row in 0 .. size:
    for col in 0 .. size:
      let total = 0
      for k in 0 .. size:
        let li = row * size + k
        let ri = k * size + col
        if li < left.length and ri < right.length:
          total := self + left[li] * right[ri]
      let oi = row * size + col
      if oi < output.length:
        output[oi] := total
  return iter.from_array output |> iter.sum

io matmul_self_alias (args: #[U32]): U32 =>
  if args.length < 2:
    return 0
  let size = args[0]
  let seed = args[1]
  if size > 64:
    return 0
  let total_cells = size * size
  let a = spark #[(seed + i * 13) & 63 | i <- 0 .. total_cells]
  let out = array.fill total_cells 0
  if a.length < total_cells or out.length < total_cells:
    return panic "size"
  for row in 0 .. size:
    for col in 0 .. size:
      let total = 0
      for k in 0 .. size:
        let li = row * size + k
        let ri = k * size + col
        if li < a.length and ri < a.length:
          total := self + a[li] * a[ri]
      let oi = row * size + col
      if oi < out.length:
        out[oi] := total
  return iter.from_array out |> iter.sum

const MAT12: U32 = 12

io matmul_tiled12 (seed: U32): U32 =>
  let left = spark #[(seed + i * 17) & 255 | i <- 0 .. (MAT12 * MAT12)]
  let right = spark #[(seed + i * 31) & 255 | i <- 0 .. (MAT12 * MAT12)]
  let output = array.fill (MAT12 * MAT12) 0
  if left.length < MAT12 * MAT12 or right.length < MAT12 * MAT12 or output.length < MAT12 * MAT12:
    return panic "size"
  for row in 0 .. MAT12:
    for col in 0 .. MAT12:
      let total = 0
      for k in 0 .. MAT12:
        total := self + left[row * MAT12 + k] * right[k * MAT12 + col]
      output[row * MAT12 + col] := total
  return iter.from_array output |> iter.sum

io bsearch_const_unroll (needle: U32): U32 =>
  let values = spark #[i * 3 | i <- 0 .. 16]
  return case array.binary_search_u32 needle values of
    $Some idx => idx + 1
    $Nothing => 0

io bsearch_dynamic (args: #[U32]): U32 =>
  if args.length < 2:
    return 0
  let n = args[0]
  let needle = args[1]
  let values = spark #[i * 3 | i <- 0 .. n]
  return case array.binary_search_u32 needle values of
    $Some idx => idx + 1
    $Nothing => 0

io fib_pair_unroll (n: U32): U32 =>
  let a = 0
  let b = 1
  for _ in 0 .. n:
    let next = a + b
    a := b
    b := next
  return a
`;
  await compileAndRun(
    source,
    (guest) => {
      for (const n of [0, 1, 3, 4, 15, 16, 17, 31, 32, 33, 100]) {
        let a = 0, b = 0, c = 0;
        for (let i = 0; i < n; i++) {
          const v = ((13 + Math.imul(i, 7919)) & 0xffff) >>> 0;
          a = (a + v) >>> 0;
          b = (b + (Math.imul(v, v) + 3)) >>> 0;
          c = (c + Math.imul((v + 5) >>> 0, 7)) >>> 0;
        }
        assert.equal(guest.call("stream_map_sum", Uint32Array.of(13, n)), (a ^ b ^ c) >>> 0, `stream_map_sum(${n})`);
      }

      for (const size of [1, 2, 3, 4, 7, 8, 9, 12, 16, 24]) {
        const L = Array.from({ length: size * size }, (_, i) => (7 + i * 17) & 255);
        const R = Array.from({ length: size * size }, (_, i) => (7 + i * 31) & 255);
        let sum = 0;
        for (let r = 0; r < size; r++) {
          for (let c = 0; c < size; c++) {
            let t = 0;
            for (let k = 0; k < size; k++) t = (t + Math.imul(L[r * size + k], R[k * size + c])) >>> 0;
            sum = (sum + t) >>> 0;
          }
        }
        assert.equal(guest.call("matmul_check", Uint32Array.of(size, 7)), sum, `matmul_check(${size})`);

        const A = Array.from({ length: size * size }, (_, i) => (5 + i * 13) & 63);
        let sumA = 0;
        for (let r = 0; r < size; r++) {
          for (let c = 0; c < size; c++) {
            let t = 0;
            for (let k = 0; k < size; k++) t = (t + Math.imul(A[r * size + k], A[k * size + c])) >>> 0;
            sumA = (sumA + t) >>> 0;
          }
        }
        assert.equal(guest.call("matmul_self_alias", Uint32Array.of(size, 5)), sumA, `matmul_self_alias(${size})`);
      }
      {
        const size = 12;
        const L = Array.from({ length: size * size }, (_, i) => (11 + i * 17) & 255);
        const R = Array.from({ length: size * size }, (_, i) => (11 + i * 31) & 255);
        let sum = 0;
        for (let r = 0; r < size; r++) {
          for (let c = 0; c < size; c++) {
            let t = 0;
            for (let k = 0; k < size; k++) t = (t + Math.imul(L[r * size + k], R[k * size + c])) >>> 0;
            sum = (sum + t) >>> 0;
          }
        }
        assert.equal(guest.call("matmul_tiled12", 11), sum, "matmul_tiled12(11)");
      }

      for (const needle of [0, 1, 3, 21, 22, 45, 46, 100]) {
        const exp = needle % 3 === 0 && needle / 3 < 16 ? needle / 3 + 1 : 0;
        assert.equal(guest.call("bsearch_const_unroll", needle), exp, `bsearch_const(${needle})`);
      }
      for (const n of [0, 1, 2, 3, 4, 5, 7, 8, 15, 16, 17, 65]) {
        for (const needle of [0, 1, 3, Math.max(0, (n - 1) * 3), n * 3]) {
          const exp = needle % 3 === 0 && needle / 3 < n ? needle / 3 + 1 : 0;
          assert.equal(guest.call("bsearch_dynamic", Uint32Array.of(n, needle)), exp, `bsearch_dyn(${n}, ${needle})`);
        }
      }

      for (const n of [0, 1, 2, 3, 7, 8, 9, 15, 16, 17, 45, 64]) {
        let a = 0, b = 1;
        for (let i = 0; i < n; i++) {
          const next = (a + b) >>> 0;
          a = b;
          b = next;
        }
        assert.equal(guest.call("fib_pair_unroll", n), a, `fib_pair_unroll(${n})`);
      }
    },
    { stdRoot },
  );
});
