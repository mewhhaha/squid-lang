use super::helpers::*;

fn bits(value: AbiValue) -> Vec<u32> {
    let Array(values) = value else {
        panic!("expected array, got {value:?}")
    };
    values
        .into_iter()
        .map(|lane| match lane {
            F32(value) => value.to_bits(),
            U32(value) => value,
            _ => panic!("expected F32 or U32 lane, got {lane:?}"),
        })
        .collect()
}

#[test]
fn nan_bits_agree_across_spark_scalar_std_simd_and_staging() {
    compile_and_run(
        r#"import * as simd from "std/simd"

func make_f32 (bits: U32) : F32 => return do:
  let (x, _, _, _) = simd.f32_from_bits (bits, 0, 0, 0)
  break x

// Non-canonical negative NaN with payload 0x00012345 (0xffc12345).
const non_canon_nan: F32 = make_f32 0xffc12345
const inf: F32 = 1.0 / 0.0
const neg_inf: F32 = -1.0 / 0.0

func apply_f32_op (op: U32) -> (a: F32) -> (b: F32) : F32 => return
  if op == 0 then a + b
  else if op == 1 then a - b
  else if op == 2 then a * b
  else if op == 3 then a / b
  else if op == 4 then sqrt a
  else if op == 5 then floor a
  else if op == 6 then ceil a
  else if op == 7 then trunc a
  else if op == 8 then F32.neg (a / b)
  else if op == 9 then F32.abs a
  else if op == 10 then F32.min a b
  else if op == 11 then F32.max a b
  else if op == 12 then (if a == b then a + b else a)
  else sqrt (a * a + b * b)

// Spark SIMD path: range-affine contiguous streams over 2 inputs.
func spark_f32_op (op: U32) -> (xs: #[F32]) -> (ys: #[F32]) : #[F32] => return do:
  if ys.length < xs.length:
    break #[]
  break @spark #[apply_f32_op op xs[i] ys[i] | i <- 0..xs.length]

// Scalar loop path for exact bit-for-bit comparison.
func scalar_f32_op (op: U32) -> (xs: #[F32]) -> (ys: #[F32]) : #[F32] => return do:
  if ys.length < xs.length:
    break #[]
  break @array.generate xs.length (func (i: U32) : F32 => return if i < xs.length and i < ys.length then apply_f32_op op xs[i] ys[i] else 0.0)

const sample_a: #[F32] = #[
  0.0, -0.0, 1.5, -2.25,
  inf, neg_inf, 0.0, non_canon_nan,
  -1.0, 3.75, -3.75, 0.5,
  9.0
]
const sample_b: #[F32] = #[
  0.0, 0.0, 2.5, 4.0,
  inf, inf, inf, 1.0,
  2.0, 1.25, 2.0, -0.0,
  0.0
]

io run_spark_op (op: U32) : #[F32] => return spark_f32_op op sample_a sample_b
io run_scalar_op (op: U32) : #[F32] => return scalar_f32_op op sample_a sample_b

// Verify #run comptime staging matches runtime bit-for-bit on NaNs and non-canonicalizing ops.
const staged_nan_checks: #[F32] = #run #[
  0.0 / 0.0,
  (1.0 / 0.0) - (1.0 / 0.0),
  0.0 * (1.0 / 0.0),
  sqrt (-1.0),
  F32.neg (0.0 / 0.0),
  F32.abs (0.0 / 0.0),
  if false then (0.0 / 0.0) else -0.0,
  if true then (0.0 / 0.0) else -0.0,
  F32.min (0.0 / 0.0) 1.0,
  F32.min 1.0 (0.0 / 0.0),
]
io get_staged_nan_checks (unused: U32) : #[F32] => return staged_nan_checks

// Runtime spark SIMD over NaNs (including non-canonical 0xffc12345 from f32_from_bits).
io get_spark_nan_checks (unused: U32) : #[F32] => return do:
  let a = #[0.0, inf, 0.0, -1.0, non_canon_nan, non_canon_nan, non_canon_nan, non_canon_nan]
  let b = #[0.0, inf, inf, 1.0, 1.0, 1.0, 1.0, 1.0]
  let r0 = @spark #[a[i] / b[i] | i <- 0..4]
  let r1 = @spark #[a[i] - b[i] | i <- 0..4]
  let r2 = @spark #[a[i] * b[i] | i <- 0..4]
  let r3 = @spark #[sqrt a[i] | i <- 0..4]
  let r4 = @spark #[floor a[i] | i <- 4..8]
  let r5 = @spark #[ceil a[i] | i <- 4..8]
  let r6 = @spark #[trunc a[i] | i <- 4..8]
  let r7 = @spark #[a[i] + b[i] | i <- 4..8]
  let r8 = @spark #[F32.neg (a[i] / b[i]) | i <- 0..4]
  let r9 = @spark #[F32.abs a[i] | i <- 4..8]
  let r10 = @spark #[a[i] | i <- 4..8]
  let conds = #[false, true, false, true]
  let r11 = @spark #[if conds[i] then (0.0 / 0.0) else a[4 + i] | i <- 0..4]
  let r12 = @spark #[F32.min a[4 + i] b[4 + i] | i <- 0..4]
  let r13 = @spark #[F32.min b[4 + i] a[4 + i] | i <- 0..4]
  if r0.length < 4 or r1.length < 4 or r2.length < 4 or r3.length < 4 or r4.length < 4 or r5.length < 4 or r6.length < 4 or r7.length < 4 or r8.length < 4 or r9.length < 4 or r10.length < 4 or r11.length < 4 or r12.length < 4 or r13.length < 4:
    break #[]
  break #[
    r0[0], r1[1], r2[2], r3[3],
    r4[0], r5[0], r6[0], r7[0],
    r8[0], r9[0], r10[0], r11[0], r11[1], r12[0], r13[0]
  ]

// std/simd relaxed_madd / relaxed_nmadd canonicalize NaN to 0x7fc00000 while
// preserving separate rounding and leaving neg/abs/min/max uncanonicalized.
io get_std_simd_nan (unused: U32) : #[F32] => return do:
  let (m0, m1, m2, m3) = simd.f32_relaxed_madd (0.0, non_canon_nan, 1.5, inf) (inf, 1.0, 2.0, 0.0) (1.0, 2.0, 3.0, 0.0)
  let (n0, n1, n2, n3) = simd.f32_relaxed_nmadd (0.0, non_canon_nan, 1.5, 2.0) (inf, 1.0, 2.0, 3.0) (1.0, 2.0, 10.0, 5.0)
  let (g0, g1, g2, g3) = simd.f32_neg (0.0 / 0.0, non_canon_nan, 1.0, -0.0)
  let (a0, a1, a2, a3) = simd.f32_abs (non_canon_nan, 0.0 / 0.0, -2.0, -0.0)
  break #[m0, m1, m2, m3, n0, n1, n2, n3, g0, g1, a0, a1]

// #run comptime evaluation of spark expressions (both array and range sources).
const staged_spark_range: #[U32] = #run (@spark #[i * 3 + 1 | i <- 0..6])
const staged_spark_arr: #[F32] = #run (@spark #[x + 1.0 | x <- #[1.0, -0.0, 0.0 / 0.0, sqrt (-1.0), 2.5]])
io get_staged_spark_range (unused: U32) : #[U32] => return staged_spark_range
io get_staged_spark_arr (unused: U32) : #[F32] => return staged_spark_arr
io get_runtime_spark_arr (unused: U32) : #[F32] => return
  @spark #[x + 1.0 | x <- #[1.0, -0.0, 0.0 / 0.0, sqrt (-1.0), 2.5]]
"#,
        &BuildOptions::default(),
        |guest, _| {
            for op in 0..=13 {
                assert_eq!(
                    bits(call(guest, "run_spark_op", U32(op))),
                    bits(call(guest, "run_scalar_op", U32(op))),
                    "op {op}"
                );
            }
            let nan = 0x7fc00000;
            assert_eq!(
                bits(call(guest, "get_staged_nan_checks", U32(0))),
                [
                    nan, nan, nan, nan, 0xffc00000, nan, 0x80000000, nan, 0x3f800000, nan,
                ]
            );
            assert_eq!(
                bits(call(guest, "get_spark_nan_checks", U32(0))),
                [
                    nan, nan, nan, nan, nan, nan, nan, nan, 0xffc00000, 0x7fc12345, 0xffc12345,
                    0xffc12345, nan, 0x3f800000, 0xffc12345,
                ]
            );
            assert_eq!(
                bits(call(guest, "get_std_simd_nan", U32(0))),
                [
                    nan, nan, 0x40c00000, nan, nan, nan, 0x40e00000, 0xbf800000, 0xffc00000,
                    0x7fc12345, 0x7fc12345, nan,
                ]
            );
            assert_eq!(
                bits(call(guest, "get_staged_spark_range", U32(0))),
                [1, 4, 7, 10, 13, 16]
            );
            assert_eq!(
                bits(call(guest, "get_staged_spark_arr", U32(0))),
                bits(call(guest, "get_runtime_spark_arr", U32(0)))
            );
        },
    );
}

#[test]
fn unsigned_ops_bool_masks_affine_streams_and_wrapping_fallback() {
    compile_and_run(
        r#"func mix_u32 (x: U32) -> (k: U32) : U32 => return do:
  let a = (x * 0x9e3779b9) ^ (x >> k)
  let b = U32.bit_not (a & 0x0f0f0f0f) | (a << 3)
  let c = min a b
  let d = max a b
  break c + (d - x)

io spark_u32 (n: U32) : #[U32] => return do:
  let shift: U32 = 5
  break @spark #[mix_u32 (i + 0xfffffffd) shift | i <- 0..n]

io scalar_u32 (n: U32) : #[U32] => return do:
  let shift: U32 = 5
  break @array.generate n (func (i: U32) : U32 => return mix_u32 (i + 0xfffffffd) shift)

// Strict Bool mask normalization: #[Bool] load -> not/and/or/eq/ne/if -> #[Bool] store.
// Verify stored words in linear memory are STRICTLY 0 or 1 (never 0xffffffff) by
// testing exact scalar equality against true (1) and false (0); 0xffffffff returns 99!
io spark_bool_strict (n: U32) : #[U32] => return do:
  let a = @spark #[(i & 1) == 0 | i <- 0..n]
  let b = @spark #[(i & 2) != 0 | i <- 0..n]
  if a.length < n or b.length < n:
    break #[]
  let flag: Bool = (n & 1) == 1
  let c = @spark #[if flag then ((Bool.not a[i]) and b[i]) or (a[i] == b[i]) else (a[i] != b[i]) | i <- 0..n]
  break @array.generate n (func (i: U32) : U32 => return
    if i < c.length then (if c[i] == true then 1 else if c[i] == false then 0 else 99) else 99)

// Range-affine stream with offset + wrapping-safe fallback!
const table: #[U32] = #[10, 20, 30, 40, 50, 60, 70, 80, 90]

io affine_normal (offset: U32) : #[U32] => return do:
  if offset > 3:
    break #[]
  break @spark #[table[offset + i] + table[i + 1] | i <- 0..6]

// Unsigned wrap: offset = 0xfffffffe, start = 2 -> offset + start wraps to 0!
// Pre-loop proof detects wrap (base_idx < offset) and falls back to scalar loop.
io affine_wrap_ok (unused: U32) : #[U32] => return do:
  let off: U32 = 0xfffffffe
  break @spark #[table.at (off + i) | i <- 2..7]

// Conditional short-array guard: arr.len == 3 < 8 -> pre-loop proof fails,
// falls back cleanly to scalar loop so out-of-bounds lane NEVER executes!
io affine_short_guarded (unused: U32) : #[U32] => return do:
  let short = #[11, 22, 33]
  break @spark #[if i < short.length then short[i] else 99 | i <- 0..8]

// Array-generator gather falls back to scalar cleanly.
io gather_fallback (unused: U32) : #[U32] => return do:
  let idxs = #[4, 1, 7, 0, 2]
  break @spark #[if x < table.length then table[x] else 0 | x <- idxs]

// Integer division and trapping logical RHS fall back to scalar preserving exact trap order.
io guarded_div (xs: #[U32]) : #[U32] => return
  @spark #[if x != 0 then 100 / x else 0 | x <- xs]

io guarded_and_div (xs: #[U32]) : #[U32] => return do:
  let flags = @spark #[x != 0 and (100 / x > 10) | x <- xs]
  break @spark #[if f then 1 else 0 | f <- flags]

io trap_div (xs: #[U32]) : #[U32] => return
  @spark #[100 / x | x <- xs]

// Nested spark: outer scalar fallback, inner vectorized, escape-safe.
io nested_spark (unused: U32) : #[U32] => return do:
  let rows = @spark #[@spark #[r * 10 + c | c <- 0..5] | r <- 0..3]
  if rows.length < 3:
    break #[]
  let r0 = rows[0]
  let r1 = rows[1]
  let r2 = rows[2]
  if r0.length < 5 or r1.length < 3 or r2.length < 5:
    break #[]
  break #[r0[0], r0[4], r1[2], r2[4]]
"#,
        &BuildOptions::default(),
        |guest, _| {
            for n in [0, 1, 2, 3, 4, 5, 7, 8, 9, 17, 33] {
                assert_eq!(
                    bits(call(guest, "spark_u32", U32(n))),
                    bits(call(guest, "scalar_u32", U32(n))),
                    "u32 len {n}"
                );
                let expected = (0..n)
                    .map(|i| {
                        let a = i & 1 == 0;
                        let b = i & 2 != 0;
                        u32::from(if n & 1 == 1 {
                            (!a && b) || a == b
                        } else {
                            a != b
                        })
                    })
                    .collect::<Vec<_>>();
                assert_eq!(
                    bits(call(guest, "spark_bool_strict", U32(n))),
                    expected,
                    "bool len {n}"
                );
            }
            for (name, input, expected) in [
                ("affine_normal", U32(2), &[50, 70, 90, 110, 130, 150][..]),
                ("affine_wrap_ok", U32(0), &[10, 20, 30, 40, 50]),
                (
                    "affine_short_guarded",
                    U32(0),
                    &[11, 22, 33, 99, 99, 99, 99, 99],
                ),
                ("gather_fallback", U32(0), &[50, 20, 80, 10, 30]),
                ("guarded_div", words([0, 2, 0, 5, 4]), &[0, 50, 0, 20, 25]),
                ("guarded_and_div", words([0, 2, 0, 20, 5]), &[0, 1, 0, 0, 1]),
            ] {
                assert_eq!(bits(call(guest, name, input)), expected);
            }
            runtime_trap(guest, "trap_div", words([2, 5, 0, 4]));
            assert_eq!(bits(call(guest, "nested_spark", U32(0))), [0, 4, 12, 24]);
        },
    );
}

#[test]
fn spark_work_counters_and_replay_after_unpatchable_and_inlined_edits() {
    let v1 = r#"func scale_helper (x: F32) : F32 => return x * 2.0 + 3.0
func unrelated (n: U32) : U32 => return n + 10
io simd_map (xs: #[F32]) : #[F32] => return @spark #[scale_helper x + 1.0 | x <- xs]
io fallback_map (xs: #[U32]) : #[U32] => return @spark #[100 / x | x <- xs]
io call_unrelated (n: U32) : U32 => return unrelated n
"#;
    let (_project, mut client) = open_project([("main.sq", v1)], BuildOptions::default());
    let check_map = |guest: &mut GuestInstance, expected| {
        assert_eq!(
            call(guest, "simd_map", floats([1., 2., 3., 4., 5.])),
            floats(expected)
        );
    };
    let b1 = client.build().unwrap();
    b1.assert_ok();
    assert_eq!(stat(&b1, "sparksVectorized"), 1);
    assert_eq!(stat(&b1, "sparksScalarFallback"), 1);
    assert!(b1.wasm().contains(&0xfd), "expected Wasm SIMD prefix");
    let mut g1 = guest(&b1);
    check_map(&mut g1, [6., 8., 10., 12., 14.]);
    assert_eq!(call(&mut g1, "call_unrelated", U32(5)), U32(15));

    let v2 = v1.replace("scale_helper x + 1.0", "scale_helper x + 5.0");
    let b2 = overlay(&mut client, &[("main.sq", &v2)]);
    b2.assert_ok();
    assert!(
        b2.metrics
            .raw_stats
            .as_ref()
            .unwrap()
            .get("relocatedOperands")
            .is_none()
    );
    check_map(&mut guest(&b2), [10., 12., 14., 16., 18.]);

    let v3 = v2.replace("x * 2.0 + 3.0", "x * 4.0 + 7.0");
    let b3 = overlay(&mut client, &[("main.sq", &v3)]);
    b3.assert_ok();
    assert!(
        b3.metrics
            .raw_stats
            .as_ref()
            .unwrap()
            .get("relocatedOperands")
            .is_none()
    );
    check_map(&mut guest(&b3), [16., 20., 24., 28., 32.]);

    let v4 = v3.replace("return n + 10", "return n + 20");
    let b4 = overlay(&mut client, &[("main.sq", &v4)]);
    b4.assert_ok();
    assert_eq!(stat(&b4, "relocatedOperands"), 1);
    let mut g4 = guest(&b4);
    assert_eq!(call(&mut g4, "call_unrelated", U32(5)), U32(25));
    check_map(&mut g4, [16., 20., 24., 28., 32.]);
}

fn pos(i: u32) -> [f32; 3] {
    let fp = (i + 1) as f32;
    [fp * 0.5, fp * 1.25, fp * 2.0]
}

fn vel(i: u32) -> [f32; 3] {
    let fv = ((i & 7) + 1) as f32;
    [fv * 0.25, fv * 0.5, fv * 0.75]
}

#[test]
fn aos_simd_direct_indirect_alias_nan_reductions_and_range_push() {
    compile_and_run(
        r#"
type Pos is data = $Pos { x: F32, y: F32, z: F32 }
type Vel is data = $Vel { vx: F32, vy: F32, vz: F32 }
type PairU32 = { a: U32, b: U32 }

func make_pos (n: U32): #[Pos] =>
  let ps: #[Pos] = #[]
  for i in 0..n:
    let f = U32.to_f32 (i + 1)
    ps := self.push ($Pos { x: f * 0.5, y: f * 1.25, z: f * 2.0 })
  return ps

func make_vel (n: U32): #[Vel] =>
  let vs: #[Vel] = #[]
  for i in 0..n:
    let f = U32.to_f32 ((i & 7) + 1)
    vs := self.push ($Vel { vx: f * 0.25, vy: f * 0.5, vz: f * 0.75 })
  return vs

// 1. Contiguous k==3 cross-nominal AoS SIMD (Pos += Vel and Pos += Vel * dt)
io aos3_add (n: U32): #[F32] =>
  let ps = make_pos n
  let vs = make_vel n
  let len = min ps.length vs.length
  for _ in 0..4:
    if ps.length < len or vs.length < len:
      break
    for i in 0..len:
      let $Pos { x, y, z } = ps[i]
      let $Vel { vx, vy, vz } = vs[i]
      ps[i] := $Pos { x: x + vx, y: y + vy, z: z + vz }
  if ps.length < len:
    return #[]
  let out: #[F32] = #[]
  for i in 0..len:
    let $Pos { x, y, z } = ps[i]
    out := self.push x
    out := self.push y
    out := self.push z
  return out

io aos3_fma (n: U32): #[F32] =>
  let ps = make_pos n
  let vs = make_vel n
  let dt: F32 = 0.5
  let len = min ps.length vs.length
  if ps.length < len or vs.length < len:
    return #[]
  for i in 0..len:
    let $Pos { x, y, z } = ps[i]
    let $Vel { vx, vy, vz } = vs[i]
    ps[i] := $Pos { x: x + vx * dt, y: y + vy * dt, z: z + vz * dt }
  let out: #[F32] = #[]
  for i in 0..len:
    let $Pos { x, y, z } = ps[i]
    out := self.push x
    out := self.push y
    out := self.push z
  return out

// 2. Shape 2 indirect ids[k] AoS SIMD: contiguous, non-zero offset contiguous, sparse increasing, unsorted+duplicates
io aos3_indirect (ids: #[U32]): #[F32] =>
  let n: U32 = 24
  let ps = make_pos n
  let vs = make_vel n
  for _ in 0..5:
    for k in 0..ids.length:
      let id = ids[k]
      if id >= ps.length or id >= vs.length:
        return @panic "oob"
      let $Pos { x, y, z } = ps[id]
      let $Vel { vx, vy, vz } = vs[id]
      ps[id] := $Pos { x: x + vx, y: y + vy, z: z + vz }
  if ps.length < n:
    return #[]
  let out: #[F32] = #[]
  for i in 0..n:
    let $Pos { x, y, z } = ps[i]
    out := self.push x
    out := self.push y
    out := self.push z
  return out

// Self-aliasing indirect update (ps[id] += ps[id])
io aos3_indirect_self_alias (ids: #[U32]): #[F32] =>
  let ps = make_pos 12
  for _ in 0..3:
    for k in 0..ids.length:
      let id = ids[k]
      if id >= ps.length:
        return @panic "oob"
      let $Pos { x, y, z } = ps[id]
      ps[id] := $Pos { x: x + x, y: y + y, z: z + z }
  if ps.length < 12:
    return #[]
  let out: #[F32] = #[]
  for i in 0..12:
    let $Pos { x, y, z } = ps[i]
    out := self.push x
    out := self.push y
    out := self.push z
  return out

// Canonical NaN check through k==3 AoS SIMD + outer deferred-NaN loop
io aos3_nan_canon (_: U32): #[F32] =>
  let inf: F32 = 1.0 / 0.0
  let ps: #[Pos] = #[]
  let vs: #[Vel] = #[]
  for _ in 0..8:
    ps := self.push ($Pos { x: inf, y: 1.0, z: 0.0 })
    vs := self.push ($Vel { vx: -inf, vy: 2.0, vz: 3.0 })
  for _ in 0..3:
    if ps.length < 8 or vs.length < 8:
      break
    for i in 0..8:
      let $Pos { x, y, z } = ps[i]
      let $Vel { vx, vy, vz } = vs[i]
      ps[i] := $Pos { x: x + vx, y: y + vy, z: z + vz }
  if ps.length < 8:
    return #[]
  let $Pos { x, y, z } = ps[7]
  return #[x, y, z]

// 3. #[T] SIMD reductions (+ and ^, U32/U64/record) & fast range-push (auto-grow, non-empty, const, AoS record)
io arr_simd_red_and_fast_push (n: U32): #[U32] =>
  let a: #[U32] = #[]
  for i in 0..n:
    a := self.push (i * 7 + 3)
  let b: #[U32] = #[100, 200]
  for i in 0..n:
    b := self.push 9
  let pairs: #[PairU32] = #[]
  for i in 0..n:
    pairs := self.push { a: i + 1, b: i * 2 + 3 }
  let u64s: #[U64] = #[]
  for i in 0..n:
    u64s := self.push (i.to_u64 * 3u64 + 2u64)

  let sum_a: U32 = 0
  for x in a:
    sum_a := self + x
  let xor_a: U32 = 0
  for x in a:
    xor_a := self ^ x
  let sum_b: U32 = 0
  for x in b:
    sum_b := self + x
  let sum_p: U32 = 0
  for { a: pa, b: pb } in pairs:
    sum_p := self + pa + pb
  let sum_64: U64 = 0u64
  for x in u64s:
    sum_64 := self + x
  let xor_64: U64 = 0u64
  for x in u64s:
    xor_64 := self ^ x

  return #[a.length, sum_a, xor_a, sum_b, sum_p, sum_64.to_u32, xor_64.to_u32]
"#,
        &BuildOptions::default(),
        |guest, _| {
            for n in [0, 1, 3, 4, 5, 7, 8, 9, 12, 16, 33] {
                let mut add = Vec::new();
                let mut fma = Vec::new();
                for i in 0..n {
                    let mut p = pos(i);
                    let v = vel(i);
                    fma.extend((0..3).map(|lane| p[lane] + v[lane] * 0.5));
                    for _ in 0..4 {
                        for lane in 0..3 {
                            p[lane] += v[lane];
                        }
                    }
                    add.extend(p);
                }
                assert_eq!(call(guest, "aos3_add", U32(n)), floats(add), "n={n}");
                assert_eq!(call(guest, "aos3_fma", U32(n)), floats(fma), "n={n}");
            }
            for ids in [
                vec![],
                vec![0, 1, 2],
                (0..24).collect(),
                (5..17).collect(),
                vec![1, 4, 7, 10, 13, 16, 19, 22],
                vec![3, 1, 3, 0, 3, 2, 1, 3, 11],
            ] {
                let mut ps: Vec<_> = (0..24).map(pos).collect();
                for _ in 0..5 {
                    for &id in &ids {
                        let v = vel(id);
                        for lane in 0..3 {
                            ps[id as usize][lane] += v[lane];
                        }
                    }
                }
                assert_eq!(
                    call(guest, "aos3_indirect", words(ids.iter().copied())),
                    floats(ps.into_iter().flatten()),
                    "ids={ids:?}"
                );
            }
            runtime_trap(guest, "aos3_indirect", words([0, 1, 24]));
            for ids in [(0..8).collect::<Vec<_>>(), vec![2, 2, 5, 2]] {
                let mut ps: Vec<_> = (0..12).map(pos).collect();
                for _ in 0..3 {
                    for &id in &ids {
                        for p in &mut ps[id as usize] {
                            *p += *p;
                        }
                    }
                }
                assert_eq!(
                    call(guest, "aos3_indirect_self_alias", words(ids)),
                    floats(ps.into_iter().flatten())
                );
            }
            assert_eq!(
                bits(call(guest, "aos3_nan_canon", U32(0))),
                [0x7fc00000, 0x40e00000, 0x41100000]
            );
            for n in [0, 1, 3, 15, 16, 17, 33, 65] {
                let (mut sum_a, mut xor_a, mut sum_b, mut sum_p) = (0u32, 0, 300u32, 0u32);
                let (mut sum64, mut xor64) = (0u64, 0);
                for i in 0..n {
                    let v = i * 7 + 3;
                    sum_a = sum_a.wrapping_add(v);
                    xor_a ^= v;
                    sum_b = sum_b.wrapping_add(9);
                    sum_p = sum_p.wrapping_add((i + 1) + (i * 2 + 3));
                    let v64 = u64::from(i) * 3 + 2;
                    sum64 = sum64.wrapping_add(v64);
                    xor64 ^= v64;
                }
                assert_eq!(
                    call(guest, "arr_simd_red_and_fast_push", U32(n)),
                    words([n, sum_a, xor_a, sum_b, sum_p, sum64 as u32, xor64 as u32]),
                    "n={n}"
                );
            }
        },
    );
}
