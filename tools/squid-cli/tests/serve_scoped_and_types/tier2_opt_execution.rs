use super::helpers::*;

#[test]
fn inline_generate_nan_boundaries_spark_reuse_and_guard_bounds() {
    let mut guest = cli(
        r####"import * as array from "std/array"

type Vec2 is data = $Vec2 { x: F32, y: F32 }
type SoaPair is data = $SoaPair { px: #[F32], vx: #[F32] }

// 2A: inline array.generate with captures, aggregates, and early return inside closure
io gen_inline_early_return (n: U32): U32 =>
  let bias: U32 = 2
  let pts = array.generate n (func i =>
    if i == 0:
      return $Vec2 { x: 100.0, y: 200.0 }
    let v = U32.to_f32 (i + bias)
    return $Vec2 { x: v, y: v * 2.0 })
  let acc = 0.0
  for i in 0 .. pts.length:
    let $Vec2 { x, y } = pts[i]
    acc := self + x + y
  return F32.to_u32 acc

// 2A fallback: allocating generator closure (nested array inside generator)
io gen_allocating_fallback (n: U32): U32 =>
  let rows = array.generate n (func i => @array.fill 3 (i + 1))
  let total: U32 = 0
  for i in 0 .. rows.length:
    let row = rows[i]
    if row.length >= 3:
      total := self + row[0] + row[2]
  return total

// 2B: register-only F32 loop vs observable canonical NaN bit boundaries
io f32_nan_boundaries (seed: U32): #[F32] =>
  let zero = U32.to_f32 (seed & 0)
  let raw_nan = zero / zero
  let neg_nan = F32.neg (zero / zero)
  let abs_nan = F32.abs (zero / zero)
  let stored = #[zero / zero, (1.0 / zero) - (1.0 / zero)]
  // Register-only loop (Mandelbrot shape): NaN elided internally, exact count out
  let zr = 0.0
  let zi = 0.0
  let it: U32 = 0
  for ever:
    if it >= 20:
      break
    let zr2 = zr * zr
    let zi2 = zi * zi
    if zr2 + zi2 > 4.0:
      break
    let next_zi = 2.0 * zr * zi + 0.25
    zr := zr2 - zi2 + 0.5
    zi := next_zi
    it := self + 1
  return #[raw_nan, neg_nan, abs_nan, stored[0], stored[1], U32.to_f32 it]

// 2C: uniquely-owned destructured own struct + in-place spark reuse over non-multiple-of-4 length
func step_owned_pair (st: own SoaPair) -> (steps: U32): (SoaPair, U32) =>
  let $SoaPair { px, vx } = st
  let n = px.length
  for _ in 0 .. steps:
    if px.length < n or vx.length < n:
      break
    px := @spark #[px[i] + vx[i] | i <- 0 .. n]
  let sum = 0.0
  if px.length >= n:
    for i in 0 .. n:
      sum := self + px[i]
  return ($SoaPair { px, vx }, F32.to_u32 (sum * 10.0))

io spark_reuse_owned (n: U32): U32 =>
  let px = array.generate n (func i => U32.to_f32 i)
  let vx = @array.fill n 0.5
  let (_, out) = step_owned_pair ($SoaPair { px, vx }) 6
  return out

// 2C: aliased array MUST NOT be mutated by spark
io spark_aliased_no_corrupt (n: U32): U32 =>
  let px = array.generate n (func i => U32.to_f32 (i + 1))
  let saved = px
  if px.length < n:
    return 0
  px := @spark #[px[i] * 2.0 + 1.0 | i <- 0 .. n]
  let s_old = 0.0
  let s_new = 0.0
  if saved.length < n or px.length < n:
    return 0
  for i in 0 .. n:
    s_old := self + saved[i]
    s_new := self + px[i]
  return F32.to_u32 s_old * 10000 + F32.to_u32 s_new

// 2C: non-zero start / mismatched length / shifted offset fall back cleanly
io spark_reuse_guards (n: U32): U32 =>
  let px = array.generate n (func i => U32.to_f32 (i + 1))
  if px.length < n or n < 1:
    return 0
  let shifted = @spark #[px[i + 1] + 10.0 | i <- 0 .. (n - 1)]
  let sub = @spark #[px[i] * 2.0 | i <- 1 .. n]
  let acc = 0.0
  if sub.length < shifted.length:
    return 0
  for i in 0 .. shifted.length:
    acc := self + shifted[i] + sub[i]
  return F32.to_u32 acc

// 2D: length alias + if-merge CheckedArray + guard CheckedBound + OOB trap preservation
io guard_bounds_ok (n: U32): U32 =>
  let flags = @array.fill n true
  if flags.length < n:
    return 0
  if n > 0:
    flags[0] := false
  if n > 1:
    flags[1] := false
  let m: U32 = 2
  for ever:
    if m >= n:
      break
    flags[m] := false
    m := self + 2
  let count: U32 = 0
  for i in 0 .. n:
    if flags[i]:
      count := self + 1
  return count

io guard_bounds_trap (n: U32): U32 =>
  let arr = @array.fill n 7
  let bad = n + 1
  let acc: U32 = 0
  for i in 0 .. bad:
    acc := self + arr.at i
  return acc
"####,
        &BuildOptions::default(),
    );
    check(&mut guest, "gen_inline_early_return", 5u32, 354u32);
    check(&mut guest, "gen_allocating_fallback", 4u32, 20u32);
    let nan = word_bits(call(&mut guest, "f32_nan_boundaries", 0u32));
    assert_eq!(
        &nan[..6],
        &[
            0x7fc00000, 0xffc00000, 0x7fc00000, 0x7fc00000, 0x7fc00000, 0x40a00000
        ]
    );
    for (name, input, expected) in [
        ("spark_reuse_owned", 13u32, 1170u32),
        ("spark_aliased_no_corrupt", 8, 360080),
        ("spark_reuse_guards", 6, 110),
        ("guard_bounds_ok", 10, 4),
        ("guard_bounds_ok", 0, 0),
    ] {
        check(&mut guest, name, input, expected);
    }
    trap(&mut guest, "guard_bounds_trap", 5u32);
}

#[test]
fn bool_arrays_preserve_fill_update_spread_packets_records_and_rollback() {
    let mut guest = cli(
        r####"import * as flat from "std/flat"

type Flagged is data = $Flagged { flag: Bool, val: U32 }

// Byte-packed #[Bool] roundtrip + flat.encode/flat.decode on #[4; Bool]
io bool_roundtrip (xs: #[U32]): #[U32] =>
  let bs = @array.generate xs.length (func i => if i < xs.length then xs[i] != 0 else false)
  for i in 0 .. bs.length:
    bs[i] := Bool.not self
  return @array.generate bs.length (func i => if i < bs.length then (if bs[i] then 1 else 0) else 0)

io bool_flat_roundtrip (mask: U32): U32 =>
  let arr: #[4; Bool] = #[
    (mask & 1) != 0,
    (mask & 2) != 0,
    (mask & 4) != 0,
    (mask & 8) != 0,
  ]
  let words = flat.encode arr
  let dec: Maybe #[4; Bool] = flat.decode words
  if let $Some out = dec:
    let res: U32 = 0
    for i in 0 .. 4:
      if out[i]:
        res := self | (1 << i)
    return res
  return 999

// Fill, slice, spread, linearAppend, self-update on odd/even/large sizes
io bool_ops_checksum (n: U32): U32 =>
  let a = @array.fill n true
  let b = @array.fill n false
  if a.length < n or b.length < n:
    return 0
  for i in 0 .. n:
    if (i % 3) == 0:
      a[i] := false
      b[i] := true
  let s = @array.slice a 1 (if n > 2 then n - 2 else 0)
  let c = #[true, ...s, false]
  let grown = c.copy
  grown := @array.append grown true
  grown := @array.append grown false
  let acc: U32 = 0
  for i in 0 .. grown.length:
    if grown[i]:
      acc := self + (i + 1)
  for i in 0 .. b.length:
    if b[i]:
      acc := self + 1000
  return acc

// Record elements containing Bool MUST keep 4-byte flat field layout (not 1-byte!)
io record_bool_field (n: U32): U32 =>
  let xs = @array.fill n ($Flagged { flag: true, val: 0x12345678 })
  if xs.length < n:
    return 0
  for i in 0 .. n:
    if (i & 1) == 0:
      xs[i].flag := Bool.not self
      xs[i].val := i + 10
  let sum: U32 = 0
  for i in 0 .. n:
    let $Flagged { flag, val } = xs[i]
    if flag:
      sum := self + (val & 255)
    else:
      sum := self + val
  return sum

// Fork rollback on 1-byte #[Bool] must restore target byte without corrupting neighbors
io bool_fork_rollback (unused: U32): U32 =>
  let flags = #[true, false, true, false, true]
  let _ = fork flags:
    flags[1] := true
    flags[2] := false
    flags[3] := true
    return 99
  let mask: U32 = 0
  for i in 0 .. flags.length:
    if flags[i]:
      mask := self | (1 << i)
  return mask
"####,
        &BuildOptions::default(),
    );
    for n in [0u32, 1, 3, 4, 5, 17] {
        let input = words((0..n).map(|i| u32::from(i % 3 == 0)));
        check(
            &mut guest,
            "bool_roundtrip",
            input,
            words((0..n).map(|i| u32::from(i % 3 != 0))),
        );
    }
    for mask in 0..16u32 {
        check(&mut guest, "bool_flat_roundtrip", mask, mask);
    }
    check(&mut guest, "bool_ops_checksum", 7u32, 3025u32);
    check(&mut guest, "record_bool_field", 4u32, 262u32);
    check(&mut guest, "bool_fork_rollback", 0u32, 21u32);
}

#[test]
fn in_place_simd_matches_scalar_across_tails_offsets_and_overlaps() {
    let built = build(
        r####"// 1. SAXPY with affine local offset alias (matmul_64 inner-loop shape)
io saxpy_offset (n: U32): #[F32] =>
  let row: U32 = 1
  let total = n * 2
  let c = @array.fill total 1.0
  let b = @array.fill total 0.0
  if b.length < total:
    return c
  for i in 0 .. total:
    b[i] := U32.to_f32 (i + 1) * 0.5
  let row_off = row * n
  let k_off = (1 - row) * n
  let scale = 2.5
  if row_off <= c.length and n <= c.length - row_off and k_off <= b.length and n <= b.length - k_off:
    for col in 0 .. n:
      let dst = row_off + col
      c[dst] := c[dst] + scale * b[k_off + col]
  return c

// 2. U32 in-place elementwise for loop with non-zero start
io u32_subrange (n: U32): #[U32] =>
  let dst = @array.fill n 10
  let src = @array.fill n 0
  if dst.length < n or src.length < n:
    return dst
  for i in 0 .. n:
    src[i] := i * 3 + 1
  for i in 2 .. n:
    dst[i] := dst[i] + src[i] * 2
  return dst

// 3. Loop-carried forward overlap dependency a[i + 1] := a[i] + 1
//    MUST NOT mis-vectorize; runtime overlap guard must fall back to sequential scalar!
io overlap_forward (n: U32): #[U32] =>
  let a = @array.fill n 0
  if a.length > 0:
    a[0] := 1
  if a.length > 1:
    for i in 0 .. (a.length - 1):
      a[i + 1] := a[i] + 1
  return a

// 4. Loop-carried stride-2 overlap dependency a[i + 2] := a[i] + 10
io overlap_stride2 (n: U32): #[U32] =>
  let a = @array.fill n 0
  if a.length > 0:
    a[0] := 1
  if a.length > 1:
    a[1] := 2
  if a.length > 2:
    for i in 0 .. (a.length - 2):
      a[i + 2] := a[i] + 10
  return a

// 5. Out-of-bounds stream inside vectorizable for loop must trap cleanly
io oob_for_simd (n: U32): #[F32] =>
  let dst = @array.fill n 0.0
  let short = @array.fill (if n > 2 then n - 2 else 0) 1.0
  if dst.length < n:
    return dst
  for i in 0 .. n:
    dst[i] := dst[i] + short.at i
  return dst
"####,
        &BuildOptions::default(),
        CompilerMode::Session,
    );
    assert_opcode(built.wasm(), 0xfd);
    let mut guest = instantiate(&built);
    for n in [0u32, 1, 3, 4, 5, 7, 8, 13, 16] {
        let expected = (0..n)
            .map(|_| 1.0)
            .chain((0..n).map(|col| 1.0 + 2.5 * ((col + 1) as f32 * 0.5)));
        check_floats(&mut guest, "saxpy_offset", n, expected);
        check(
            &mut guest,
            "u32_subrange",
            n,
            words((0..n).map(|i| if i < 2 { 10 } else { 10 + (i * 3 + 1) * 2 })),
        );
        check(&mut guest, "overlap_forward", n, words(1..=n));
        check(
            &mut guest,
            "overlap_stride2",
            n,
            words((0..n).map(|i| i % 2 + 1 + (i / 2) * 10)),
        );
    }
    trap(&mut guest, "oob_for_simd", 12u32);
}
