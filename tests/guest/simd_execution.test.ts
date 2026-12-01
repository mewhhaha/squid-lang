import { deepStrictEqual, throws } from "node:assert/strict";
import { compileAndRun, equal } from "./compile_helpers.ts";
const stdRoot = new URL("../../std", import.meta.url).pathname;

Deno.test("explicit SIMD agrees with staging, writes through aliases and supports partial application", async () => {
  await compileAndRun(`
import * as simd from "std/simd"
const plus = simd.u32_add (1, 2, 3, 4)
const operation = simd.u32_mul
const calculate = func seed => return simd.u32_sum (operation (plus (seed, seed, seed, seed)) (5, 6, 7, 8))
io const runtime = func seed => return calculate seed
io const staged = calculate 9
io const flags = func seed => return simd.u32_sum (simd.u32_xor (simd.u32_and (seed, seed, seed, seed) (1, 2, 4, 8)) (1, 2, 4, 8))
io const snapshot = func seed => return do:
  let before = #[seed, seed + 1, seed + 2, seed + 3, 99]
  let after = simd.store 1 (simd.u32_add (simd.load 0 before) (10, 20, 30, 40)) before.copy
  if after.length < 5:
    break #[]
  break #[before[1], after[0], after[1], after[2], after[3], after[4]]
io const invalid_load = func index => return simd.u32_sum (simd.load index #[1, 2, 3, 4])
io const invalid_store = func index => return simd.store index (1, 2, 3, 4) #[1, 2, 3, 4]
io const ordered = func (value: F32) => return simd.f32_sum (16777216.0, value, value, -16777216.0)
io const regrouped = func (value: F32) => return simd.f32_sum_pairwise (16777216.0, value, value, -16777216.0)
io const converted = func (value: F32) => return do:
  let (a, b, c, d) = simd.to_u32 (value, -1.0, 4294967296.0, 0.0 / 0.0)
  break #[a, b, c, d]
io const floating = func (value: F32) => return do:
  let (a, b, c, d) = simd.f32_sqrt (simd.f32_mul (value, 2.0, 3.0, 4.0) (value, 2.0, 3.0, 4.0))
  break #[a, b, c, d]
`, guest => {
    equal(guest.call("runtime", 9), 304);
    equal(guest.read("staged"), 304);
    equal(guest.call("runtime", 0xffffffff), 44);
    equal(guest.call("flags", 5), 10);
    // `simd.store` takes its array over; given a copy, it leaves `before` as it was.
    deepStrictEqual(Array.from(guest.call("snapshot", 5) as Uint32Array), [6, 5, 15, 26, 37, 48]);
    for (const index of [1, 4, 0xffffffff]) {
      throws(() => guest.call("invalid_load", index));
      throws(() => guest.call("invalid_store", index));
    }
    equal(guest.call("ordered", 1), 0);
    equal(guest.call("regrouped", 1), 1);
    deepStrictEqual(Array.from(guest.call("converted", 2.9) as Uint32Array), [2, 0, 0xffffffff, 0]);
    deepStrictEqual(Array.from(guest.call("floating", -5) as Float32Array), [5, 2, 3, 4]);
  }, { stdRoot });
});

Deno.test("automatic SIMD preserves scalar tails, wrapping arithmetic, rounding and trapping kernels", async () => {
  await compileAndRun(`
io const integers = func count => return @array.generate count (func index => return index * 4294967295 + 17)
io const floats = func count => return @array.generate count (func index => return (@u32.to_f32 index * 16777216.0 + 1.0) - @u32.to_f32 index * 16777216.0)
io const division = func count => return @array.generate count (func index => return 12 / (4 - index))
io const branching = func count => return @array.generate count (func index => return if index < 3 then index else 0)
io const captured = func count => return do:
  let values = #[10, 20, 30, 40]
  break @array.generate count (func index => return values.at index)
`, guest => {
    for (const count of [0, 1, 2, 3, 4, 5, 7, 8, 9, 31, 65, 4099]) {
      deepStrictEqual(Array.from(guest.call("integers", count) as Uint32Array), Array.from({ length: count }, (_, i) => (17 - i) >>> 0));
      deepStrictEqual(Array.from(guest.call("floats", count) as Float32Array), Array.from({ length: count }, (_, i) => Math.fround(Math.fround(Math.fround(i * 16777216) + 1) - Math.fround(i * 16777216))));
      deepStrictEqual(Array.from(guest.call("branching", count) as Uint32Array), Array.from({ length: count }, (_, i) => i < 3 ? i : 0));
    }
    deepStrictEqual(Array.from(guest.call("division", 4) as Uint32Array), [3, 4, 6, 12]);
    throws(() => guest.call("division", 5));
    deepStrictEqual(Array.from(guest.call("captured", 4) as Uint32Array), [10, 20, 30, 40]);
    throws(() => guest.call("captured", 5));
  });
});

Deno.test("four-element Array loads and stores check one range and write through aliases", async () => {
  await compileAndRun(`
import * as simd from "std/simd"
io const edited = func (index: U32) : Array F32 => return do:
  let values = #[1.0, 2.0, 3.0, 4.0, 5.0, 6.0]
  let before = values.copy
  values := simd.store index (simd.f32_mul (simd.load index values) (2.0, 2.0, 2.0, 2.0)) values
  if index < before.length and values.length >= 6:
    break #[before[index], values[0], values[1], values[2], values[3], values[4], values[5]]
  break #[]
io const flags = func (index: U32) : U32 => return do:
  let values = #[true, false, true, true, false]
  let (a, b, c, d) = simd.load index values
  let flipped = simd.store index (d, c, b, a) values.copy
  let idx3 = index + 3
  if index < flipped.length and index < values.length and idx3 < flipped.length:
    break (if flipped[index] then 1 else 0) + (if flipped[idx3] then 2 else 0) + (if values[index] then 4 else 0)
  break 0
`, guest => {
    // `before` is a copy, so it keeps the element the store replaced.
    deepStrictEqual(Array.from(guest.call("edited", 0) as Float32Array), [1, 2, 4, 6, 8, 5, 6]);
    deepStrictEqual(Array.from(guest.call("edited", 2) as Float32Array), [3, 1, 2, 6, 8, 10, 12]);
    for (const index of [3, 4, 0xfffffffd, 0xffffffff]) throws(() => guest.call("edited", index));
    equal(guest.call("flags", 0), 1 + 2 + 4);
    equal(guest.call("flags", 1), 0);
    throws(() => guest.call("flags", 2));
  }, { stdRoot });
});

Deno.test("private SIMD values keep their lanes through loops, holders and returns", async () => {
  await compileAndRun(`
import * as simd from "std/simd"
type Holder is data = $Holder { lanes: simd.F32x4, count: U32 }
// An Array result exports guest memory, whose size the test watches.
io const exported = func (n: U32) : Array U32 => return #[n]
io const accumulate = func (n: U32) : F32 => return do:
  let acc = simd.f32_splat 0.0
  let k = simd.f32_splat 0.5
  let step = (1.0, 2.0, 3.0, 4.0)
  for i in 0..n:
    acc := simd.f32_add (simd.f32_mul acc k) step
  let (a, b, c, d) = acc
  break ((a + b) + c) + d
io const kernel = func (reps: U32) : F32 => return do:
  let values = @array.generate 64 (func i => return @u32.to_f32 i)
  for r in 0..reps:
    for block in 0..16:
      let i = block * 4
      values := simd.store i (simd.f32_add (simd.f32_mul (simd.load i values) (0.5, 0.5, 0.5, 0.5)) (0.25, 0.25, 0.25, 0.25)) values
  if values.length > 7:
    break values[7]
  break 0.0
io const mixed = func (n: U32) : F32 => return do:
  let state = (1, 2, 3, 4)
  let acc = simd.f32_splat 0.0
  for i in 0..n:
    state := simd.u32_xor state (simd.u32_shl 13 state)
    state := simd.u32_xor state (simd.u32_shr 17 state)
    let floats = simd.f32_mul (simd.to_f32 (simd.u32_shr 8 state)) (simd.f32_splat 0.0000000596)
    let chosen = simd.f32_select (simd.f32_lt floats (simd.f32_splat 0.5)) floats (simd.f32_neg floats)
    let mixed = simd.f32_shuffle (0, 5, 2, 7) chosen (simd.f32_swizzle (3, 2, 1, 0) chosen)
    acc := simd.f32_add (simd.f32_min acc (simd.f32_splat 100.0)) (simd.f32_max mixed (simd.f32_broadcast 1 mixed))
  break simd.f32_sum acc
const scaled = func (lanes: simd.F32x4) => return func (n: U32) : simd.F32x4 => return do:
  let acc = lanes
  for i in 0..n:
    acc := simd.f32_mul acc (1.5, 1.5, 1.5, 1.5)
  break acc
io const returned = func (n: U32) : F32 => return simd.f32_sum (scaled (1.0, 2.0, 3.0, 4.0) n)
io const held = func (n: U32) : F32 => return do:
  let acc = simd.f32_splat 1.0
  for i in 0..n:
    acc := simd.f32_add acc acc
  let holder = $Holder { lanes: acc, count: n }
  let $Holder { lanes, count } = holder
  let maybe = if count > 0 then $Some lanes else $Nothing
  let sum = func (offset: F32) => return simd.f32_sum (simd.f32_add lanes (offset, offset, offset, offset))
  let rows = #[lanes, acc]
  let $Some kept = maybe else:
    break sum 0.0
  break simd.f32_sum kept + sum 1.0 + simd.f32_dot rows[0] rows[1]
`, (guest) => {
    equal(guest.call("accumulate", 1000), 20);
    equal(guest.call("kernel", 2), 2.125);
    equal(guest.call("mixed", 10), guest.call("mixed", 10));
    equal(guest.call("returned", 2), 22.5);
    equal(guest.call("held", 0), 4);
    equal(guest.call("held", 3), 32 + 36 + 256);
  }, { stdRoot });
});

Deno.test("three-operand SIMD wrappers select and fuse lanes", async () => {
  await compileAndRun(`
import * as simd from "std/simd"
const pick = func (h: U32) => return func (x: F32) : F32 => return do:
  let r = simd.f32_select (simd.u32_lt (simd.u32_splat h) (simd.u32_splat 8)) (simd.f32_splat x) (1.0, 2.0, 3.0, 4.0)
  let (a, b, c, d) = r
  break ((a + b) + c) + d
const bits = func (h: U32) : U32 => return do:
  let r = simd.u32_select (simd.u32_splat h) (5, 6, 7, 8) (9, 10, 11, 12)
  let (a, b, c, d) = r
  break a + b + c + d
const fused = func (x: F32) : F32 => return do:
  let r = simd.f32_relaxed_madd (simd.f32_splat x) (2.0, 2.0, 2.0, 2.0) (1.0, 1.0, 1.0, 1.0)
  let (a, b, c, d) = r
  break ((a + b) + c) + d
io const run = func (n: U32) : F32 => return do:
  let total = 0.0
  for i in 0..n:
    total := total + pick (i % 16) 0.5 + @u32.to_f32 (bits (if i % 2 == 0 then 0 else 0xFFFFFFFF)) + fused 0.25
  break total
`, (guest) => {
    // h < 8 takes x in every lane; mask 0 picks 9..12, all ones 5..8.
    equal(guest.call("run", 2), 2 * 2 + (42 + 26) + 2 * 6);
  }, { stdRoot });
});

Deno.test("four-lane values cross non-inlined direct calls, closures and recursion", async () => {
  await compileAndRun(`
import * as simd from "std/simd"
const k = func (x: F32) : F32 => return simd.f32_sum (simd.f32_add (simd.f32_splat x) (2.0, 2.0, 2.0, 2.0))
io const repro = func (n: U32) : F32 => return do:
  let total = 0.0
  for i in 0..n:
    total := total + k 0.25
  break total
// Large enough to stay out of line inside loops as well.
const step = func (v: simd.F32x4) : simd.F32x4 => return do:
  let a = simd.f32_add (simd.f32_mul v (0.5, 0.5, 0.5, 0.5)) (1.0, 2.0, 3.0, 4.0)
  let b = simd.f32_min (simd.f32_max a (simd.f32_splat 0.0)) (simd.f32_splat 100.0)
  let c = simd.f32_add (simd.f32_mul b (0.75, 0.75, 0.75, 0.75)) b
  let d = simd.f32_sub c (simd.f32_mul b (0.125, 0.125, 0.125, 0.125))
  let e = simd.f32_mul (simd.f32_add d (simd.f32_splat 0.5)) (simd.f32_splat 0.5)
  let f = simd.f32_add e (simd.f32_swizzle (3, 2, 1, 0) d)
  let g = simd.f32_max (simd.f32_min f (simd.f32_splat 1000.0)) (simd.f32_splat (0.0 - 1000.0))
  let h = simd.f32_add g (simd.f32_mul g (0.01, 0.02, 0.03, 0.04))
  break simd.f32_sub h (simd.f32_mul h (0.001, 0.002, 0.003, 0.004))
io const looped = func (n: U32) : F32 => return do:
  let acc = simd.f32_splat 1.0
  for i in 0..n:
    acc := step acc
  break simd.f32_sum acc
io const once = func (x: F32) : F32 => return simd.f32_sum (step (step (simd.f32_splat x)))
io const piped = func (n: U32) : F32 => return do:
  let acc = simd.f32_splat 1.0
  for i in 0..n:
    acc := acc |> step
  break simd.f32_sum acc
const halve = func (v: simd.F32x4) : simd.F32x4 => return if simd.f32_sum v < 1.0 then v else halve (simd.f32_mul v (0.5, 0.5, 0.5, 0.5))
io const recursive = func (n: U32) : F32 => return simd.f32_sum (halve (simd.f32_splat (@u32.to_f32 n)))
const ping = func (a: simd.F32x4) => return func (b: simd.F32x4) => return func (n: U32) : simd.F32x4 => return if n == 0 then simd.f32_add a b else pong (step b) a (n - 1)
const pong = func (a: simd.F32x4) => return func (b: simd.F32x4) => return func (n: U32) : simd.F32x4 => return if n == 0 then simd.f32_sub a b else ping a (step b) (n - 1)
io const mutual = func (n: U32) : F32 => return simd.f32_sum (ping (simd.f32_splat 1.0) (1.0, 2.0, 3.0, 4.0) n)
const hash = func (s: simd.U32x4) : simd.U32x4 => return do:
  let a = simd.u32_xor s (simd.u32_shl 13 s)
  let b = simd.u32_xor a (simd.u32_shr 17 a)
  let c = simd.u32_add (simd.u32_xor b (simd.u32_shl 5 b)) (0x9E3779B9, 0x9E3779B9, 0x9E3779B9, 0x9E3779B9)
  let d = simd.u32_mul (simd.u32_xor c (simd.u32_shr 16 c)) (0x85EBCA6B, 0x85EBCA6B, 0x85EBCA6B, 0x85EBCA6B)
  break simd.u32_select (simd.u32_lt d (simd.u32_splat 0x80000000)) d (simd.u32_not d)
io const hashed = func (n: U32) : U32 => return do:
  let s = (1, 2, 3, 4)
  for i in 0..n:
    s := hash s
  let (a, b, c, d) = s
  break a ^ b ^ c ^ d
// Closures keep the boxed ABI and box once per call.
const blend = func (w: F32) => return func (v: simd.F32x4) : simd.F32x4 => return step (simd.f32_mul v (simd.f32_splat w))
const apply = func (f: simd.F32x4 -> simd.F32x4) => return func (n: U32) : F32 => return do:
  let acc = simd.f32_splat 1.0
  for i in 0..n:
    acc := f acc
  break simd.f32_sum acc
io const direct = func (n: U32) : F32 => return do:
  let acc = simd.f32_splat 1.0
  for i in 0..n:
    acc := blend 0.5 acc
  break simd.f32_sum acc
io const partial = func (n: U32) : F32 => return do:
  let half = blend 0.5
  let acc = simd.f32_splat 1.0
  for i in 0..n:
    acc := half acc
  break simd.f32_sum acc
io const passed = func (n: U32) : F32 => return apply (blend 0.5) n
io const lanes = func (x: F32) : Array F32 => return do:
  let (a, b, c, d) = step (step (simd.f32_splat x))
  break #[a, b, c, d]
`, (guest) => {
    // Results match the boxed compiler's bits.
    const expected: Record<string, [number, number]> = {
      repro: [100, 900], looped: [100, 997.8867797851562], once: [2, 70.62612915039062], piped: [100, 997.8867797851562],
      recursive: [100, 0.78125], mutual: [5, 53.35212707519531], hashed: [100, 1213464523], direct: [100, 68.74153900146484],
      partial: [100, 68.74153900146484], passed: [100, 68.74153900146484],
    };
    for (const [name, [argument, result]] of Object.entries(expected)) equal(guest.call(name, argument), result);
    // The public Array ABI is unchanged; its lanes sum like f32_sum.
    const lanes = Array.from(guest.call("lanes", 2) as Float32Array);
    equal(lanes.reduce((sum, lane) => Math.fround(sum + lane)), 70.62612915039062);
  }, { stdRoot });
});

Deno.test("four-lane workers match fresh builds across retained edits", async () => {
  const { createZigProjectCompiler } = await import("../../host/zig_project_client.ts");
  const { instantiateGuest } = await import("../../host/guest.ts");
  const directory = await Deno.makeTempDir({ prefix: "squid-simd-workers-" });
  const entry = `${directory}/main.sq`;
  const helper = `${directory}/helper.sq`;
  const program = `import * as simd from "std/simd"
import * as helper from "./helper"
io const run = func (n: U32) : F32 => return do:
  let acc = simd.f32_splat 1.0
  for i in 0..n:
    acc := helper.step acc
  break simd.f32_sum acc + helper.extra n
`;
  // An extra helper instance in some revisions moves every worker's index.
  const sources = (bias: number) => ({
    [entry]: program,
    [helper]: `import * as simd from "std/simd"
const step = func (v: simd.F32x4) : simd.F32x4 => return do:
  let a = simd.f32_add (simd.f32_mul v (0.5, 0.5, 0.5, 0.5)) (${bias}.0, 2.0, 3.0, 4.0)
  let b = simd.f32_min (simd.f32_max a (simd.f32_splat 0.0)) (simd.f32_splat 100.0)
  let c = simd.f32_add (simd.f32_mul b (0.75, 0.75, 0.75, 0.75)) b
  let d = simd.f32_sub c (simd.f32_mul b (0.125, 0.125, 0.125, 0.125))
  let e = simd.f32_mul (simd.f32_add d (simd.f32_splat 0.5)) (simd.f32_splat 0.5)
  let f = simd.f32_add e (simd.f32_swizzle (3, 2, 1, 0) d)
  let g = simd.f32_max (simd.f32_min f (simd.f32_splat 1000.0)) (simd.f32_splat (0.0 - 1000.0))
  break simd.f32_sub g (simd.f32_mul g (0.001, 0.002, 0.003, 0.004))
const twice = func (v: simd.F32x4) : simd.F32x4 => return step (step v)
const extra = func (n: U32) : F32 => return simd.f32_sum (${bias === 5 ? "twice" : "step"} (simd.f32_splat (@u32.to_f32 n)))
`,
  });
  try {
    const options = {
      executable: Deno.args[0] ?? new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname, entry,
      prelude: new URL("../../std/prelude.sq", import.meta.url).pathname, stdRoot,
    };
    const retained = await createZigProjectCompiler(options);
    const results = new Map<number, unknown>();
    try {
      for (const bias of [3, 5, 3, 3]) {
        const built = await retained.build({ sources: sources(bias) });
        const fresh = await createZigProjectCompiler(options);
        try {
          const ordinary = await fresh.build({ sources: sources(bias) });
          if (!built.success || !ordinary.success) throw new Error(JSON.stringify({ built, ordinary }));
          deepStrictEqual(built.bytes, ordinary.bytes);
          const guest = await instantiateGuest(built.bytes);
          try {
            const result = guest.call("run", 2);
            equal(typeof result, "number");
            if (results.has(bias)) equal(result, results.get(bias));
            results.set(bias, result);
          } finally { guest.dispose(); }
        } finally { await fresh.dispose(); }
      }
    } finally { await retained.dispose(); }
  } finally { await Deno.remove(directory, { recursive: true }); }
});

// Every lane of a four-lane operation must have the bits of the scalar kernel
// it replaces, including NaN, signed zero, subnormals and shift counts >= 32.
const kernels = `
import * as simd from "std/simd"

const floats = #[0.0, -0.0, 1.0, -1.0, 0.0 / 0.0, 1.0 / 0.0, -1.0 / 0.0, 0.5, -0.5, 1e-45, 3.0, -3.0]
const integers = #[0, 1, 2, 31, 32, 33, 0x80000000, 0xFFFFFFFF, 0x7FFFFFFF, 12345, 64, 5]
const float_at = func (index: U32) : F32 => return floats[index % floats.length]
const integer_at = func (index: U32) : U32 => return integers[index % integers.length]
const float_quad = func (start: U32) : simd.F32x4 => return (float_at start, float_at (start + 1), float_at (start + 2), float_at (start + 3))
const integer_quad = func (start: U32) : simd.U32x4 => return (integer_at start, integer_at (start + 1), integer_at (start + 2), integer_at (start + 3))
const mask = func (holds: Bool) : U32 => return if holds then 0xFFFFFFFF else 0

const float_vector = func (op: U32) => return func (a: simd.F32x4) => return func (b: simd.F32x4) : simd.F32x4 => return
  if op == 0 then simd.f32_min a b
  else if op == 1 then simd.f32_max a b
  else if op == 2 then simd.f32_add a b
  else if op == 3 then simd.f32_mul a b
  else if op == 4 then simd.f32_select (simd.f32_lt a b) a b
  else simd.f32_div a b
const float_scalar = func (op: U32) => return func (x: F32) => return func (y: F32) : F32 => return
  if op == 0 then F32.min x y
  else if op == 1 then F32.max x y
  else if op == 2 then x + y
  else if op == 3 then x * y
  else if op == 4 then (if x < y then x else y)
  else x / y
const float_compare = func (op: U32) => return func (a: simd.F32x4) => return func (b: simd.F32x4) : simd.U32x4 => return
  if op == 0 then simd.f32_eq a b
  else if op == 1 then simd.f32_ne a b
  else if op == 2 then simd.f32_lt a b
  else if op == 3 then simd.f32_le a b
  else if op == 4 then simd.f32_gt a b
  else simd.f32_ge a b
const float_holds = func (op: U32) => return func (x: F32) => return func (y: F32) : Bool => return
  if op == 0 then x == y
  else if op == 1 then x != y
  else if op == 2 then x < y
  else if op == 3 then x <= y
  else if op == 4 then x > y
  else x >= y
const integer_vector = func (op: U32) => return func (a: simd.U32x4) => return func (b: simd.U32x4) : simd.U32x4 => return
  if op == 0 then simd.u32_min a b
  else if op == 1 then simd.u32_max a b
  else if op == 2 then simd.u32_eq a b
  else if op == 3 then simd.u32_ne a b
  else if op == 4 then simd.u32_lt a b
  else if op == 5 then simd.u32_le a b
  else if op == 6 then simd.u32_gt a b
  else if op == 7 then simd.u32_ge a b
  else if op == 8 then simd.u32_andnot a b
  else if op == 9 then simd.u32_select a b (simd.u32_not b)
  else simd.u32_not a
const integer_scalar = func (op: U32) => return func (x: U32) => return func (y: U32) : U32 => return
  if op == 0 then min x y
  else if op == 1 then max x y
  else if op == 2 then mask (x == y)
  else if op == 3 then mask (x != y)
  else if op == 4 then mask (x < y)
  else if op == 5 then mask (x <= y)
  else if op == 6 then mask (x > y)
  else if op == 7 then mask (x >= y)
  else if op == 8 then x & (y ^ 0xFFFFFFFF)
  else if op == 9 then (y & x) | ((y ^ 0xFFFFFFFF) & (x ^ 0xFFFFFFFF))
  else x ^ 0xFFFFFFFF
const shifted = func (op: U32) => return func (count: U32) => return func (a: simd.U32x4) : simd.U32x4 => return
  if op == 0 then simd.u32_shl count a
  else if op == 1 then simd.u32_shr count a
  else simd.u32_sar count a

io const vector_floats = func (op: U32) : Array F32 => return do:
  let out: Array F32 = #[]
  for i in 0..floats.length:
    for j in 0..floats.length:
      let (a, b, c, d) = float_vector op (float_quad i) (float_quad j)
      out := #[...out, a, b, c, d]
  break out
io const scalar_floats = func (op: U32) : Array F32 => return do:
  let out: Array F32 = #[]
  for i in 0..floats.length:
    for j in 0..floats.length:
      for k in 0..4:
        out := #[...out, float_scalar op (float_at (i + k)) (float_at (j + k))]
  break out
io const vector_float_masks = func (op: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..floats.length:
    for j in 0..floats.length:
      let (a, b, c, d) = float_compare op (float_quad i) (float_quad j)
      out := #[...out, a, b, c, d]
  break out
io const scalar_float_masks = func (op: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..floats.length:
    for j in 0..floats.length:
      for k in 0..4:
        out := #[...out, mask (float_holds op (float_at (i + k)) (float_at (j + k)))]
  break out
io const vector_integers = func (op: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..integers.length:
    for j in 0..integers.length:
      let (a, b, c, d) = integer_vector op (integer_quad i) (integer_quad j)
      out := #[...out, a, b, c, d]
  break out
io const scalar_integers = func (op: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..integers.length:
    for j in 0..integers.length:
      for k in 0..4:
        out := #[...out, integer_scalar op (integer_at (i + k)) (integer_at (j + k))]
  break out
io const vector_shifts = func (op: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..integers.length:
    for j in 0..integers.length:
      let (a, b, c, d) = shifted op (integer_at j) (integer_quad i)
      out := #[...out, a, b, c, d]
  break out
io const scalar_shifts = func (op: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..integers.length:
    for j in 0..integers.length:
      for k in 0..4:
        let x = integer_at (i + k)
        let count = integer_at j
        out := #[...out, if op == 0 then x << count else x >> count]
  break out
io const float_table = func (unused: U32) : Array F32 => return floats
io const lane_bits = func (unused: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..floats.length:
    let (a, b, c, d) = simd.f32_bits (float_quad i)
    out := #[...out, a, b, c, d]
  break out
io const lane_floats = func (unused: U32) : Array F32 => return do:
  let out: Array F32 = #[]
  for i in 0..integers.length:
    let (a, b, c, d) = simd.f32_from_bits (integer_quad i)
    out := #[...out, a, b, c, d]
  break out
io const reductions = func (unused: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..integers.length:
    let lanes = integer_quad i
    out := #[...out, if simd.any_true lanes then 1 else 0, if simd.all_true lanes then 1 else 0]
  break out
const staged_float_table = vector_floats 0
const staged_mask_table = vector_float_masks 1
const staged_integer_table = vector_integers 9
const staged_shift_table = vector_shifts 2
io const staged_floats = func (unused: U32) : Array F32 => return staged_float_table
io const staged_masks = func (unused: U32) : Array U32 => return staged_mask_table
io const staged_integers = func (unused: U32) : Array U32 => return staged_integer_table
io const staged_shifts = func (unused: U32) : Array U32 => return staged_shift_table
`;

const words = (value: unknown) => {
  const view = value as Float32Array | Uint32Array;
  return Array.from(new Uint32Array(view.buffer, view.byteOffset, view.length));
};
const integerTable = [0, 1, 2, 31, 32, 33, 0x80000000, 0xffffffff, 0x7fffffff, 12345, 64, 5];
const floatBits = (value: number) => new Uint32Array(Float32Array.of(value).buffer)[0];

Deno.test("explicit SIMD lanes are bit-identical to their scalar kernels and to staging", async () => {
  await compileAndRun(kernels, guest => {
    for (let op = 0; op <= 5; op++) {
      deepStrictEqual(words(guest.call("vector_floats", op)), words(guest.call("scalar_floats", op)), `float operation ${op}`);
      deepStrictEqual(words(guest.call("vector_float_masks", op)), words(guest.call("scalar_float_masks", op)), `float comparison ${op}`);
    }
    for (let op = 0; op <= 10; op++) deepStrictEqual(words(guest.call("vector_integers", op)), words(guest.call("scalar_integers", op)), `integer operation ${op}`);
    for (let op = 0; op <= 1; op++) deepStrictEqual(words(guest.call("vector_shifts", op)), words(guest.call("scalar_shifts", op)), `shift ${op}`);
    // The prelude's min/max pick the right operand for NaN and equal zeros.
    const minimum = guest.call("vector_floats", 0) as Float32Array;
    deepStrictEqual(floatBits(minimum[4 * 13 + 0]), floatBits(-0)); // min(-0, -0) from i=1, j=1
    deepStrictEqual(floatBits(minimum[4 * (0 * 12 + 1)]), floatBits(-0)); // min(+0, -0) chooses -0
    deepStrictEqual(floatBits(minimum[4 * (1 * 12 + 0)]), floatBits(0)); // min(-0, +0) chooses +0
    // Arithmetic shifts copy the sign bit; counts wrap modulo 32.
    const arithmetic = words(guest.call("vector_shifts", 2));
    const expected: number[] = [];
    for (let i = 0; i < 12; i++) {
      for (let j = 0; j < 12; j++) {
        for (let k = 0; k < 4; k++) expected.push((integerTable[(i + k) % 12] | 0) >> (integerTable[j] & 31) >>> 0);
      }
    }
    deepStrictEqual(arithmetic, expected);
    // Compare with the guest's own table: F32 arithmetic NaNs canonicalize to 0x7fc00000.
    const table = words(guest.call("float_table", 0));
    deepStrictEqual(table[4], 0x7fc00000);
    deepStrictEqual(table.slice(0, 4).concat(table.slice(5)), [0, -0, 1, -1, Infinity, -Infinity, 0.5, -0.5, 1e-45, 3, -3].map(floatBits));
    deepStrictEqual(words(guest.call("lane_bits", 0)), Array.from({ length: 48 }, (_, n) => table[(Math.floor(n / 4) + n % 4) % 12]));
    deepStrictEqual(words(guest.call("lane_floats", 0)), Array.from({ length: 48 }, (_, n) => integerTable[(Math.floor(n / 4) + n % 4) % 12] >>> 0));
    deepStrictEqual(Array.from(guest.call("reductions", 0) as Uint32Array), Array.from({ length: 12 }, (_, i) => {
      const lanes = [0, 1, 2, 3].map(k => integerTable[(i + k) % 12]);
      return [lanes.some(lane => lane !== 0) ? 1 : 0, lanes.every(lane => lane !== 0) ? 1 : 0];
    }).flat());
    deepStrictEqual(words(guest.call("staged_floats", 0)), words(guest.call("vector_floats", 0)));
    deepStrictEqual(words(guest.call("staged_masks", 0)), words(guest.call("vector_float_masks", 1)));
    deepStrictEqual(words(guest.call("staged_integers", 0)), words(guest.call("vector_integers", 9)));
    deepStrictEqual(words(guest.call("staged_shifts", 0)), words(guest.call("vector_shifts", 2)));
  }, { stdRoot });
});

Deno.test("SIMD lane movement, dot products and relaxed multiply-add", async () => {
  await compileAndRun(`
import * as simd from "std/simd"
import { Vec3 } from "std/vector"
const staged_nmadd = simd.f32_relaxed_nmadd (1.5, 1.0, 2.0, 3.0) (3.0, 0.1, 0.5, 0.25) (1.0, 0.2, -1.0, 0.0)
const staged_signed = simd.to_u32_signed (simd.f32_from_bits (0xBFF33333, 0xCF000000, 0x7FC00000, 0x4F000000))
io const staged_signed_words = func () : Array U32 => return do:
  let (a, b, c, d) = staged_signed
  break #[a, b, c, d]
io const staged_negative = func () : Array F32 => return do:
  let (a, b, c, d) = staged_nmadd
  break #[a, b, c, d]
io const signed_words = func () : Array U32 => return do:
  let left = (0xFFFFFFFF, 0x80000000, 0, 0x7FFFFFFF)
  let right = (0, 0xFFFFFFFF, 0x80000000, 0)
  let (a, b, c, d) = simd.u32_lt_signed left right
  let (e, f, g, h) = simd.u32_min_signed left right
  let (i, j, k, l) = simd.u32_max_signed left right
  let (m, n, o, p) = simd.u32_div (9, 10, 11, 12) (2, 3, 4, 5)
  break #[a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p]
io const divide = func (denominator: U32) : U32 => return do:
  let (_, quotient, _, _) = simd.u32_div (8, 9, 10, 11) (1, denominator, 2, 3)
  break quotient
io const signed_floats = func () : Array F32 => return do:
  let (a, b, c, d) = simd.to_f32_signed (0xFFFFFFFF, 0x80000000, 0, 0x7FFFFFFF)
  break #[a, b, c, d]
io const signed_convert_words = func () : Array U32 => return do:
  let (a, b, c, d) = simd.to_u32_signed (simd.f32_from_bits (0xBFF33333, 0xCF000000, 0x7FC00000, 0x4F000000))
  break #[a, b, c, d]
io const moved = func (seed: F32) : Array F32 => return do:
  let left = (seed, 1.0, 2.0, 3.0)
  let right = (4.0, 5.0, 6.0, 7.0)
  let (a, b, c, d) = simd.f32_shuffle (1, 4, 3, 6) left right
  let (e, f, g, h) = simd.f32_swizzle (3, 2, 1, 0) left
  let (i, j, k, l) = simd.f32_broadcast 2 left
  let (m, n, o, p) = simd.f32_shuffle (7, 7, 0, 0) left right
  break #[a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p]
io const moved_words = func (seed: U32) : Array U32 => return do:
  let (a, b, c, d) = simd.u32_shuffle (0, 5, 2, 7) (seed, 1, 2, 3) (4, 5, 6, 7)
  let (e, f, g, h) = simd.u32_swizzle (1, 1, 3, 0) (seed, 1, 2, 3)
  let (i, j, k, l) = simd.u32_broadcast 0 (seed, 1, 2, 3)
  break #[a, b, c, d, e, f, g, h, i, j, k, l]
io const dots = func (seed: F32) : Array F32 => return do:
  let left = (seed, 0.1, 1e30, -3.5)
  let right = (0.3, seed, -1e30, 2.25)
  let (ax, ay, az, aw) = left
  let (bx, by, bz, bw) = right
  let vector = $Vec3 { x: ax, y: ay, z: az }.dot($Vec3 { x: bx, y: by, z: bz })
  break #[simd.f32_dot3 left right, vector, simd.f32_dot left right, ((ax * bx + ay * by) + az * bz) + aw * bw]
io const madd = func (seed: F32) : Array F32 => return do:
  let (a, b, c, d) = simd.f32_relaxed_madd (seed, 1.0, 2.0, 3.0) (3.0, 0.1, 0.5, 0.25) (1.0, 0.2, -1.0, 0.0)
  break #[a, b, c, d]
io const nmadd = func (seed: F32) : Array F32 => return do:
  let (a, b, c, d) = simd.f32_relaxed_nmadd (seed, 1.0, 2.0, 3.0) (3.0, 0.1, 0.5, 0.25) (1.0, 0.2, -1.0, 0.0)
  break #[a, b, c, d]
`, guest => {
    deepStrictEqual(Array.from(guest.call("moved", 9) as Float32Array), [1, 4, 3, 6, 3, 2, 1, 9, 2, 2, 2, 2, 7, 7, 9, 9]);
    deepStrictEqual(Array.from(guest.call("moved_words", 9) as Uint32Array), [9, 5, 2, 7, 1, 1, 3, 9, 9, 9, 9, 9]);
    deepStrictEqual(Array.from(guest.call("signed_words", null) as Uint32Array), [0xFFFFFFFF, 0xFFFFFFFF, 0, 0, 0xFFFFFFFF, 0x80000000, 0x80000000, 0, 0, 0xFFFFFFFF, 0, 0x7FFFFFFF, 4, 3, 2, 2]);
    equal(guest.call("divide", 3), 3);
    let zeroTraps = false;
    try { guest.call("divide", 0); } catch (error) { zeroTraps = error instanceof WebAssembly.RuntimeError; }
    equal(zeroTraps, true);
    deepStrictEqual(Array.from(guest.call("signed_floats", null) as Float32Array), [-1, -2147483648, 0, 2147483648]);
    deepStrictEqual(Array.from(guest.call("signed_convert_words", null) as Uint32Array), [0xFFFFFFFF, 0x80000000, 0, 0x7FFFFFFF]);
    deepStrictEqual(Array.from(guest.call("staged_signed_words", null) as Uint32Array), [0xFFFFFFFF, 0x80000000, 0, 0x7FFFFFFF]);
    for (const seed of [0.7, -0, 1e-30]) {
      const [dot3, vector, dot4, scalar] = words(guest.call("dots", seed));
      equal(dot3, vector);
      equal(dot4, scalar);
    }
    // Each lane is either fused or separately rounded, depending on the host.
    const lanes = Array.from(guest.call("madd", 1.5) as Float32Array);
    const inputs = [[1.5, 3, 1], [1, 0.1, 0.2], [2, 0.5, -1], [3, 0.25, 0]].map(lane => lane.map(Math.fround));
    inputs.forEach(([a, b, c], index) => {
      const fused = Math.fround(a * b + c);
      const separate = Math.fround(Math.fround(a * b) + c);
      if (lanes[index] !== fused && lanes[index] !== separate) throw new Error(`lane ${index}: ${lanes[index]}`);
    });
    const negative = Array.from(guest.call("nmadd", 1.5) as Float32Array);
    for (const output of [negative, Array.from(guest.call("staged_negative", null) as Float32Array)]) {
      inputs.forEach(([a, b, c], index) => {
        const fused = Math.fround(-a * b + c);
        const separate = Math.fround(Math.fround(-a * b) + c);
        if (output[index] !== fused && output[index] !== separate) throw new Error(`negative lane ${index}: ${output[index]}`);
      });
    }
  }, { stdRoot });
});

// Pending the owner's decision on literal SIMD lane selectors (tasks/DELETE_SCOPED.md).
Deno.test.ignore("SIMD lane selectors must be literals at a direct call", async () => {
  const { compileExpectedFailure } = await import("./compile_helpers.ts");
  for (const body of [
    "simd.f32_sum (simd.f32_swizzle (lane, 0, 0, 0) (1.0, 2.0, 3.0, 4.0))",
    "simd.f32_sum (simd.f32_broadcast lane (1.0, 2.0, 3.0, 4.0))",
    "simd.f32_sum (simd.f32_shuffle (8, 0, 1, 2) (1.0, 2.0, 3.0, 4.0) (5.0, 6.0, 7.0, 8.0))",
    "simd.u32_sum (simd.u32_swizzle (0, 4, 1, 2) (1, 2, 3, 4)) + lane",
    "simd.f32_sum (@simd.f32x4.swizzle (lane, 1, 2, 3) (1.0, 2.0, 3.0, 4.0))",
  ]) {
    await compileExpectedFailure(`
import * as simd from "std/simd"
io const run = func (lane: U32) => return ${body}
`, "simd_lane_literal", undefined, { stdRoot });
  }
});

Deno.test("SIMD loads obey the offset and end of a borrowed slice", async () => {
  await compileAndRun(`
import * as simd from "std/simd"
func lanes (rows: &[U32]) -> (i: U32): U32 => return simd.u32_sum (simd.load i rows)
io answer (i: U32): U32 => return do:
  let rows = #[100, 1, 2, 4, 8, 200]
  return lanes (&rows[1..5]) i
`, guest => {
    equal(guest.call("answer", 0), 15);
    for (const index of [1, 4, 0xfffffffe, 0xffffffff]) throws(() => guest.call("answer", index));
  }, {stdRoot});
});
