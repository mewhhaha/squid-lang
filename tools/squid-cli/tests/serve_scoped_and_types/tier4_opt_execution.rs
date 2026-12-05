use super::helpers::*;

#[test]
fn deferred_nan_canonicalization_in_spark_and_maybe_vec3() {
    let built = build(
        r####"import * as simd from "std/simd"

func f32_bits (x: F32): U32 =>
  let (b, _, _, _) = simd.f32_bits (x, 0.0, 0.0, 0.0)
  return b

type Vec3 is data = $Vec3 { x: F32, y: F32, z: F32 }

// 1. SoA spark loop with deferred NaN canonicalization (steps = 0, 1, 2, 10)
io soa_deferred_nan (packed: U32): #[F32] =>
  let n = packed & 65535
  let steps = packed >> 16
  let px = @array.fill n 0.0
  let vx = @array.fill n 0.0
  if px.length < n or vx.length < n:
    return px
  let zero = U32.to_f32 (packed & 0)
  let inf = 1.0 / zero
  for i in 0 .. n:
    px[i] := U32.to_f32 (i + 1) * 0.5
    vx[i] := U32.to_f32 ((i & 3) + 1) * 0.25
  if n > 0:
    px[0] := inf
    vx[0] := 0.0 - inf
  if n > 5:
    px[5] := 0.0 - inf
    vx[5] := inf
  for _ in 0 .. steps:
    if px.length < n or vx.length < n:
      break
    px := @spark #[px[i] + vx[i] | i <- 0 .. n]
  return px

// 2. Maybe Vec3 if-let loop with deferred NaN canonicalization (preserves $Nothing and exact 0x7fc00000)
io maybe_vec3_deferred_nan (packed: U32): #[U32] =>
  let n = packed & 65535
  let steps = packed >> 16
  let pos: #[Maybe Vec3] = @array.fill n $Nothing
  let vel: #[Maybe Vec3] = @array.fill n $Nothing
  if pos.length < n or vel.length < n:
    return #[]
  let zero = U32.to_f32 (packed & 0)
  let inf = 1.0 / zero
  for i in 0 .. n:
    if (i % 2) == 0:
      let f = U32.to_f32 (i + 1)
      let x0 = if i == 2 then inf else f * 0.5
      let vx0 = if i == 2 then 0.0 - inf else 0.25
      pos[i] := $Just ($Vec3 { x: x0, y: f, z: f * 0.25 })
      vel[i] := $Just ($Vec3 { x: vx0, y: 0.5, z: 0.125 })
  for _ in 0 .. steps:
    if pos.length < n or vel.length < n:
      break
    for i in 0 .. n:
      if let $Just ($Vec3 { x, y, z }) = pos[i]:
        if let $Just ($Vec3 { x: vx, y: vy, z: vz }) = vel[i]:
          pos[i] := $Just ($Vec3 { x: x + vx, y: y + vy, z: z + vz })
  let out = @array.fill (n * 4) 0
  if pos.length < n:
    return out
  for i in 0 .. n:
    let base = i * 4
    if base < out.length and 4 <= out.length - base:
      case pos[i] of
        $Just ($Vec3 { x, y, z }) =>
          out[base] := 1
          out[base + 1] := f32_bits x
          out[base + 2] := f32_bits y
          out[base + 3] := f32_bits z
        $Nothing =>
          out[base] := 0
  return out

// 3. Conditional write depending on F32 comparison must NOT skip canonicalization
io conditional_write_nan (n: U32): #[F32] =>
  let arr = @array.fill n 0.0
  if arr.length < n:
    return arr
  let zero = U32.to_f32 (n & 0)
  let inf = 1.0 / zero
  if n > 0:
    arr[0] := inf
  for _ in 0 .. 4:
    if arr.length < n:
      break
    for i in 0 .. n:
      if arr[i] == arr[i]:
        arr[i] := arr[i] - arr[i]
  return arr
"####,
        &BuildOptions::default(),
        CompilerMode::Session,
    );
    assert_opcode(built.wasm(), 0xfd);
    let mut guest = instantiate(&built);
    for steps in [0u32, 1, 2, 10] {
        for n in [0u32, 1, 4, 16, 19] {
            let actual = word_bits(call(&mut guest, "soa_deferred_nan", (steps << 16) | n));
            assert_eq!(actual.len(), n as usize);
            for (i, bits) in actual.into_iter().enumerate() {
                let expected = match (i, steps) {
                    (0, 0) => f32::INFINITY.to_bits(),
                    (5, 0) => f32::NEG_INFINITY.to_bits(),
                    (0 | 5, _) => 0x7fc00000,
                    _ => {
                        let initial = (i + 1) as f32 * 0.5;
                        let velocity = ((i & 3) + 1) as f32 * 0.25;
                        (0..steps).fold(initial, |p, _| p + velocity).to_bits()
                    }
                };
                assert_eq!(bits, expected, "n={n}, steps={steps}, i={i}");
            }
        }
        let actual = word_bits(call(
            &mut guest,
            "maybe_vec3_deferred_nan",
            (steps << 16) | 8,
        ));
        assert_eq!(actual.len(), 32);
        for (i, lane) in actual.chunks_exact(4).enumerate() {
            assert_eq!(lane[0], u32::from(i % 2 == 0), "slot {i}");
            if i == 2 && steps > 0 {
                assert_eq!(lane[1], 0x7fc00000, "slot 2, steps={steps}");
            } else if i != 2 && i % 2 == 0 {
                let f = (i + 1) as f32;
                let [x, y, z] = (0..steps).fold([f * 0.5, f, f * 0.25], |[x, y, z], _| {
                    [x + 0.25, y + 0.5, z + 0.125]
                });
                assert_eq!(
                    &lane[1..],
                    &[x.to_bits(), y.to_bits(), z.to_bits()],
                    "slot {i}, steps={steps}"
                );
            }
        }
    }
    let conditional = word_bits(call(&mut guest, "conditional_write_nan", 4u32));
    assert_eq!(&conditional[..2], &[0x7fc00000, 0]);
}

#[test]
fn variant_tag_changes_and_checked_bounds_hoisting() {
    let mut guest = cli(
        r####"type Vec3 is data = $Vec3 { x: F32, y: F32, z: F32 }

// 4B-1: same-tag overwrite skips tag store; different-tag overwrite MUST still write tag
io tag_skip_and_change (n: U32): #[U32] =>
  let pool: #[Maybe Vec3] = @array.fill n $Nothing
  if pool.length < n:
    return #[]
  for i in 0 .. n:
    let f = U32.to_f32 (i + 1)
    pool[i] := $Just ($Vec3 { x: f, y: f * 2.0, z: f * 3.0 })
  for i in 0 .. n:
    if let $Just ($Vec3 { x, y, z }) = pool[i]:
      if (i % 2) == 0:
        pool[i] := $Just ($Vec3 { x: x + 10.0, y: y + 20.0, z: z + 30.0 })
      else:
        pool[i] := $Nothing
  let out = @array.fill n 0
  if out.length < n:
    return out
  for i in 0 .. n:
    case pool[i] of
      $Just ($Vec3 { x, y, z }) =>
        out[i] := F32.to_u32 (x + y + z)
      $Nothing =>
        out[i] := 999999
  return out

// 4B-2: range loop CheckedLe (a.length <= b.length fast path + slow-path trap when b is shorter)
io range_pair_sum (packed: U32): U32 =>
  let na = packed & 65535
  let nb = packed >> 16
  let a = @array.fill na 0
  let b = @array.fill nb 0
  if a.length < na or b.length < nb:
    return 0
  for i in 0 .. na:
    a[i] := i + 1
  for i in 0 .. nb:
    b[i] := (i + 1) * 10
  let sum: U32 = 0
  let lim = a.length
  if lim > a.length or lim > b.length:
    return @panic "oob"
  for i in 0 .. lim:
    sum := self + a[i] + b[i]
  return sum

// 4B-2: for-ever early-exit CheckedLe (mid <= src.length && hi <= src.length fast path + trap when hi > src.length)
io merge_bounds_check (packed: U32): U32 =>
  let n = packed & 255
  let mid = (packed >> 8) & 255
  let hi = (packed >> 16) & 255
  let src = @array.fill n 0
  if src.length < n:
    return 0
  for idx in 0 .. n:
    src[idx] := idx * 3 + 1
  let i: U32 = 0
  let j = mid
  let sum: U32 = 0
  for ever:
    if i >= mid or j >= hi:
      break
    if i >= src.length or j >= src.length:
      return @panic "oob"
    if src[i] <= src[j]:
      sum := self + src[i]
      i := self + 1
    else:
      sum := self + src[j]
      j := self + 1
  return sum
"####,
        &BuildOptions::default(),
    );
    check(
        &mut guest,
        "tag_skip_and_change",
        6u32,
        words([66, 999999, 78, 999999, 90, 999999]),
    );
    for nb in [5u32, 9] {
        check(&mut guest, "range_pair_sum", (nb << 16) | 5, 165u32);
    }
    trap(&mut guest, "range_pair_sum", (4u32 << 16) | 5);
    check(
        &mut guest,
        "merge_bounds_check",
        (8u32 << 16) | (4 << 8) | 8,
        22u32,
    );
    trap(
        &mut guest,
        "merge_bounds_check",
        (8u32 << 16) | (6 << 8) | 6,
    );
}

#[test]
fn register_blocked_matmul_preserves_tails_nan_aliasing_and_traps() {
    let built = build(
        r####"io matmul_rect (packed: U32): #[F32] =>
  let rows = packed & 255
  let inner = (packed >> 8) & 255
  let cols = (packed >> 16) & 255
  let a = @array.fill (rows * inner) 0.0
  let b = @array.fill (inner * cols) 0.0
  let c = @array.fill (rows * cols) 1.5
  let s: U32 = 12345
  for i in 0 .. a.length:
    s := self * 1664525 + 1013904223
    a[i] := U32.to_f32 (s & 63) * 0.125
  for i in 0 .. b.length:
    s := self * 1664525 + 1013904223
    b[i] := U32.to_f32 (s & 63) * 0.125
  for row in 0 .. rows:
    let row_off_a = row * inner
    let row_off_c = row * cols
    if row_off_a <= a.length and inner <= a.length - row_off_a and row_off_c <= c.length and cols <= c.length - row_off_c:
      for k in 0 .. inner:
        let aik = a[row_off_a + k]
        let k_off = k * cols
        if k_off <= b.length and cols <= b.length - k_off:
          for col in 0 .. cols:
            let dst = row_off_c + col
            c[dst] := c[dst] + aik * b[k_off + col]
  return c

// NaN canonicalization at both SIMD tile column (col=5) and scalar tail column (col=17)
io matmul_nan (m: U32): #[F32] =>
  let a = @array.fill (2 * 2) 1.0
  let b = @array.fill (2 * m) 1.0
  let c = @array.fill (2 * m) 0.0
  let zero = U32.to_f32 (m & 0)
  let inf = 1.0 / zero
  if a.length < 4:
    return c
  a[0] := inf
  if m > 5 and 5 < b.length:
    b[5] := 0.0
  if m > 17 and 17 < b.length:
    b[17] := 0.0
  for row in 0 .. 2:
    let row_off_a = row * 2
    let row_off_c = row * m
    if row_off_a <= a.length and 2 <= a.length - row_off_a and row_off_c <= c.length and m <= c.length - row_off_c:
      for k in 0 .. 2:
        let aik = a[row_off_a + k]
        let k_off = k * m
        if k_off <= b.length and m <= b.length - k_off:
          for col in 0 .. m:
            let dst = row_off_c + col
            c[dst] := c[dst] + aik * b[k_off + col]
  return c

// Aliased c == b MUST fall back to exact sequential semantics
io matmul_aliased (n: U32): #[F32] =>
  let a = @array.fill (n * n) 0.5
  let c = @array.fill (n * n) 0.0
  for i in 0 .. c.length:
    c[i] := U32.to_f32 (i + 1) * 0.25
  for row in 0 .. n:
    let row_off = row * n
    if row_off <= a.length and n <= a.length - row_off and row_off <= c.length and n <= c.length - row_off:
      for k in 0 .. n:
        let aik = a[row_off + k]
        let k_off = k * n
        if k_off <= c.length and n <= c.length - k_off:
          for col in 0 .. n:
            let dst = row_off + col
            c[dst] := c[dst] + aik * c[k_off + col]
  return c

// OOB b MUST fall back and trap cleanly
io matmul_oob (m: U32): F32 =>
  let a = @array.fill 4 1.0
  let b = @array.fill (m + 1) 1.0
  let c = @array.fill (2 * m) 0.0
  for row in 0 .. 2:
    let row_off = row * m
    if row_off <= c.length and m <= c.length - row_off:
      for k in 0 .. 2:
        let aik = a.at (row * 2 + k)
        let k_off = k * m
        for col in 0 .. m:
          let dst = row_off + col
          c[dst] := c[dst] + aik * b.at (k_off + col)
  return c.at 0
"####,
        &BuildOptions::default(),
        CompilerMode::Session,
    );
    assert_opcode(built.wasm(), 0xfd);
    let mut guest = instantiate(&built);
    for (rows, inner, cols) in [
        (2usize, 3, 1),
        (2, 4, 15),
        (3, 5, 16),
        (2, 6, 17),
        (3, 4, 31),
        (2, 8, 32),
        (2, 5, 35),
    ] {
        let packed = ((cols << 16) | (inner << 8) | rows) as u32;
        let mut state = 12345u32;
        let mut samples = std::iter::from_fn(|| {
            state = state.wrapping_mul(1664525).wrapping_add(1013904223);
            Some((state & 63) as f32 * 0.125)
        });
        let a: Vec<_> = samples.by_ref().take(rows * inner).collect();
        let b: Vec<_> = samples.take(inner * cols).collect();
        let mut c = vec![1.5f32; rows * cols];
        for row in 0..rows {
            for k in 0..inner {
                for col in 0..cols {
                    c[row * cols + col] += a[row * inner + k] * b[k * cols + col];
                }
            }
        }
        assert_eq!(
            word_bits(call(&mut guest, "matmul_rect", packed)),
            c.into_iter().map(f32::to_bits).collect::<Vec<_>>(),
            "{rows}x{inner}x{cols}"
        );
    }
    let nan_words = word_bits(call(&mut guest, "matmul_nan", 19u32));
    assert_eq!(nan_words[5], 0x7fc00000, "SIMD tile");
    assert_eq!(nan_words[17], 0x7fc00000, "scalar tail");
    let mut alias: Vec<_> = (1..=256).map(|i| i as f32 * 0.25).collect();
    for row in 0..16 {
        for k in 0..16 {
            for col in 0..16 {
                let product = 0.5 * alias[k * 16 + col];
                alias[row * 16 + col] += product;
            }
        }
    }
    assert_eq!(
        word_bits(call(&mut guest, "matmul_aliased", 16u32)),
        alias.into_iter().map(f32::to_bits).collect::<Vec<_>>()
    );
    trap(&mut guest, "matmul_oob", 16u32);
}

#[test]
fn checked_growth_nested_inlining_and_spark_alias_safety() {
    let mut guest = cli(
        r####"func leaf_push (arr: own #[U32]) -> (v: U32): (#[U32], U32) =>
  arr := @storage.push self v
  let n = arr.length
  return (arr, n)

func mid_push (arr: own #[U32]) -> (v: U32): (#[U32], U32) =>
  let (arr2, n) = leaf_push arr v
  let last = n - 1
  let val = if n > 0 and last < arr2.length then arr2[last] + n else 0
  return (arr2, val)

func top_push (arr: own #[U32]) -> (v: U32): (#[U32], U32) =>
  return mid_push arr (v * 2)

io nested_grow_ops (n: U32): U32 =>
  let arr: #[U32] = #[]
  let acc: U32 = 0
  for i in 0 .. n:
    let (next_arr, delta) = top_push arr (i + 1)
    arr := next_arr
    acc := self + delta
    if i < arr.length:
      arr[i] := arr[i] + 1
  if arr.length >= 2:
    let last = @storage.pop arr
    acc := self + last
    arr := @storage.truncate self (arr.length - 1)
  for i in 0 .. arr.length:
    acc := self + arr[i]
  return acc

io nested_grow_oob (n: U32): U32 =>
  let arr: #[U32] = #[]
  for i in 0 .. n:
    arr := @storage.push self i
  arr := @storage.truncate self (n - 1)
  return arr.at (n - 1)

func step_spark (px: #[F32]) -> (vx: #[F32]): #[F32] =>
  if vx.length < px.length:
    return #[]
  return @spark #[px[i] + vx[i] | i <- 0 .. px.length]

// Uniquely-owned array forwarded into inlined spark helper (in-place reuse!)
io spark_inline_unique (n: U32): #[F32] =>
  let px = @array.fill n 0.0
  let vx = @array.fill n 0.0
  if px.length < n or vx.length < n:
    return #[]
  for i in 0 .. n:
    px[i] := U32.to_f32 (i + 1)
    vx[i] := 0.5
  let out = px
  for _ in 0 .. 8:
    out := step_spark out vx
  return out

// Aliased array passed to inlined spark helper MUST NOT corrupt alias 'saved'!
io spark_inline_aliased (n: U32): #[F32] =>
  let px = @array.fill n 0.0
  let vx = @array.fill n 0.0
  if px.length < n or vx.length < n:
    return #[]
  for i in 0 .. n:
    px[i] := U32.to_f32 (i + 1)
    vx[i] := 10.0
  let saved = px
  let out = px
  for _ in 0 .. 4:
    out := step_spark out vx
  let res = @array.fill (n * 2) 0.0
  if saved.length < n or out.length < n or res.length < n:
    return res
  for i in 0 .. n:
    res[i] := saved[i]
    let j = n + i
    if j < res.length:
      res[j] := out[i]
  return res

// Direct spark inside loop referencing outer loop-invariant array MUST NOT overwrite outer array!
io spark_direct_invariant_safe (n: U32): #[F32] =>
  let vx = @array.fill n 10.0
  let out = @array.fill n 1.0
  for _ in 0 .. 4:
    if out.length < n or vx.length < n:
      break
    out := @spark #[out[i] + vx[i] | i <- 0 .. n]
  return out
"####,
        &BuildOptions::default(),
    );
    check(&mut guest, "nested_grow_ops", 4u32, 47u32);
    trap(&mut guest, "nested_grow_oob", 4u32);
    check_floats(
        &mut guest,
        "spark_inline_unique",
        19u32,
        (1..=19).map(|i| i as f32 + 4.0),
    );
    let actual = word_bits(call(&mut guest, "spark_inline_aliased", 18u32));
    assert_eq!(
        &actual[..18],
        &(1..=18).map(|i| (i as f32).to_bits()).collect::<Vec<_>>(),
        "saved alias"
    );
    assert_eq!(
        &actual[18..36],
        &(1..=18)
            .map(|i| (i as f32 + 40.0).to_bits())
            .collect::<Vec<_>>(),
        "updated output"
    );
    check_floats(&mut guest, "spark_direct_invariant_safe", 17u32, [41.0; 17]);
}

#[test]
fn exact_float_doubling_and_unrolled_scalar_loop_and_strided_fill() {
    let mut guest = cli(
        r####"import * as simd from "std/simd"

// 4E-1: 2.0 * x and x * 2.0 bit-identical across signed zero, subnormal, Inf, NaN
io mul_two_bits (bits: U32): #[U32] =>
  let (x, _, _, _) = simd.f32_from_bits (bits, 0, 0, 0)
  let a = 2.0 * x
  let b = x * 2.0
  let (ab, bb, _, _) = simd.f32_bits (a, b, 0.0, 0.0)
  return #[ab, bb]

// 4E-2: 2x unrolled pure-scalar for-ever loop across odd/even limits and early exit
io forever_unroll2 (limit: U32): U32 =>
  let zr = 0.25
  let zi = 0.125
  let it: U32 = 0
  for ever:
    if it >= limit:
      break
    let zr2 = zr * zr
    let zi2 = zi * zi
    if zr2 + zi2 > 4.0:
      break
    let next_zi = 2.0 * zr * zi + 0.3
    zr := zr2 - zi2 + 0.2
    zi := next_zi
    it := self + 1
  return it * 1000 + F32.to_u32 ((zr + zi + 10.0) * 100.0)

// 4E-3: 4x unrolled strided fill on Bool, U32, and F32 across strides and limits
io strided_fill_bool (packed: U32): #[U32] =>
  let n = packed & 255
  let start = (packed >> 8) & 255
  let stride = (packed >> 16) & 255
  let flags = @array.fill n true
  if flags.length < n:
    return #[]
  let m = start
  for ever:
    if m >= n:
      break
    flags[m] := false
    m := self + stride
  let out = @array.fill n 0
  if out.length < n:
    return out
  for i in 0 .. n:
    if flags[i]:
      out[i] := 1
  return out

io strided_fill_u32 (packed: U32): #[U32] =>
  let n = packed & 255
  let start = (packed >> 8) & 255
  let stride = (packed >> 16) & 255
  let xs = @array.fill n 7
  if xs.length < n:
    return xs
  let m = start
  for ever:
    if m >= n:
      break
    xs[m] := 42
    m := self + stride
  return xs

io strided_fill_oob (n: U32): U32 =>
  let flags = @array.fill n true
  let limit = n + 3
  let m: U32 = 0
  for ever:
    if m >= limit:
      break
    flags := self.replace m false
    m := self + 2
  return 0
"####,
        &BuildOptions::default(),
    );
    for (input, expected) in [
        (0u32, 0u32),
        (0x80000000, 0x80000000),
        (1, 2),
        (0x80000001, 0x80000002),
        (0x3fc00000, 0x40400000),
        (0xc0500000, 0xc0d00000),
        (0x7f800000, 0x7f800000),
        (0xff800000, 0xff800000),
        (0x7fc00000, 0x7fc00000),
    ] {
        assert_eq!(
            word_bits(call(&mut guest, "mul_two_bits", input)),
            [expected; 2],
            "{input:#x}"
        );
    }
    for limit in [0u32, 1, 2, 3, 4, 5, 16, 17, 100] {
        let (mut zr, mut zi, mut it) = (0.25f32, 0.125f32, 0);
        while it < limit {
            let (zr2, zi2) = (zr * zr, zi * zi);
            if zr2 + zi2 > 4.0 {
                break;
            }
            let next_zi = (2.0 * zr) * zi + 0.3;
            zr = (zr2 - zi2) + 0.2;
            zi = next_zi;
            it += 1;
        }
        check(
            &mut guest,
            "forever_unroll2",
            limit,
            it * 1000 + (((zr + zi) + 10.0) * 100.0) as u32,
        );
    }
    for (n, start, stride) in [
        (0u32, 0, 1),
        (1, 0, 1),
        (4, 0, 1),
        (5, 0, 1),
        (17, 2, 3),
        (25, 4, 2),
        (30, 0, 7),
        (15, 3, 50),
    ] {
        let packed = (stride << 16) | (start << 8) | n;
        let mut boolean = vec![1; n as usize];
        let mut words_out = vec![7; n as usize];
        for i in (start..n).step_by(stride as usize) {
            boolean[i as usize] = 0;
            words_out[i as usize] = 42;
        }
        check(&mut guest, "strided_fill_bool", packed, words(boolean));
        check(&mut guest, "strided_fill_u32", packed, words(words_out));
    }
    trap(&mut guest, "strided_fill_oob", 10u32);
}
