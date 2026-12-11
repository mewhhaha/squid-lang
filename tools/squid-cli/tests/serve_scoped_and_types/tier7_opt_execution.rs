use super::helpers::*;

#[test]
fn simd_reduction_on_maybe_vec3_pools() {
    let built = build(
        r####"
type Pos is data = $Pos { z: F32, x: F32, y: F32 }

func make_pool (n: U32) -> (mode: U32): #[Maybe Pos] =>
  let out: #[Maybe Pos] = #[]
  for i in 0 .. n:
    let present = if mode == 0 then true
      else if mode == 1 then (i % 3 != 1)
      else if mode == 2 then false
      else (i % 4 == 0 or i % 4 == 3)
    if present:
      let f = U32.to_f32 (i + 1)
      let x = if mode == 3 and i == 4 then 0.0 / 0.0 else f * 0.25
      let y = if mode == 3 and i == 8 then -100.0 else f * 0.5
      let z = f * 0.125
      out := @storage.push self ($Just ($Pos { z, x, y }))
    else:
      out := @storage.push self $Nothing
  return out

func sum_simd (pos: #[Maybe Pos]) -> (scale: F32): U32 =>
  let sum: U32 = 0
  for i in 0 .. pos.length:
    if let $Just ($Pos { x, y, z }) = pos[i]:
      sum := self + F32.to_u32 ((x + y + z) * scale)
  return sum

func xor_simd (pos: #[Maybe Pos]): U32 =>
  let acc: U32 = 0
  for i in 0 .. pos.length:
    if let $Just ($Pos { x, y, z }) = pos[i]:
      acc := self ^ F32.to_u32 ((x + y - z) * 8.0)
  return acc

func sum_scalar_ref (pos: #[Maybe Pos]) -> (scale: F32): U32 =>
  let sum: U32 = 0
  let i: U32 = 0
  for ever:
    if i >= pos.length:
      break
    if let $Just ($Pos { x, y, z }) = pos[i]:
      sum := self + F32.to_u32 ((x + y + z) * scale)
    i := self + 1
  return sum

func xor_scalar_ref (pos: #[Maybe Pos]): U32 =>
  let acc: U32 = 0
  let i: U32 = 0
  for ever:
    if i >= pos.length:
      break
    if let $Just ($Pos { x, y, z }) = pos[i]:
      acc := self ^ F32.to_u32 ((x + y - z) * 8.0)
    i := self + 1
  return acc

io check_all (packed: U32): U32 =>
  let n = packed >> 4
  let mode = packed & 15
  let pool = make_pool n mode
  let s1 = sum_simd pool 16.0
  let s2 = sum_scalar_ref pool 16.0
  let x1 = xor_simd pool
  let x2 = xor_scalar_ref pool
  return if s1 == s2 and x1 == x2 then s1 ^ x1 else 0xdeadbeef

io oob_sum (n: U32): U32 =>
  let pool = make_pool n 0
  let sum: U32 = 0
  let lim = n + 1
  if lim > pool.length:
    return @panic "oob"
  for i in 0 .. lim:
    if let $Just ($Pos { x, y, z }) = pool[i]:
      sum := self + F32.to_u32 ((x + y + z) * 16.0)
  return sum
"####,
        &BuildOptions::default(),
        CompilerMode::Session,
    );
    assert_opcode(built.wasm(), 0xfd0d); // i8x16.shuffle
    let mut guest = instantiate(&built);
    for n in [0u32, 1, 3, 4, 5, 7, 16, 17, 65] {
        for mode in 0..4 {
            assert_ne!(
                call(&mut guest, "check_all", (n << 4) | mode),
                AbiValue::U32(0xdeadbeef),
                "n={n}, mode={mode}"
            );
        }
    }
    trap(&mut guest, "oob_sum", 12u32);
}

#[test]
fn dead_fill_elision_preserves_partial_overwrites_and_self_reads() {
    let mut guest = session(
        r####"
io full_overwrite (n: U32): U32 =>
  let a = @array.fill n 99
  let b = @array.fill n 77
  let c = @array.fill n 5
  if a.length < n or b.length < n or c.length < n:
    return 0
  for i in 0 .. n:
    a[i] := i * 3 + 1
    b[i] := i * 5 + 2
  let sum: U32 = 0
  for i in 0 .. n:
    sum := self + a[i] + b[i] + c[i]
  return sum

io conditional_must_keep_fill (n: U32): U32 =>
  let a = @array.fill n 7
  if a.length < n:
    return 0
  for i in 0 .. n:
    if i % 2 == 0:
      a[i] := i
  let sum: U32 = 0
  for i in 0 .. n:
    sum := self + a[i]
  return sum

io self_read_must_keep_fill (n: U32): U32 =>
  let a = @array.fill n 11
  if a.length < n:
    return 0
  for i in 0 .. n:
    a[i] := a[i] + i
  let sum: U32 = 0
  for i in 0 .. n:
    sum := self + a[i]
  return sum
"####,
        &BuildOptions::default(),
    );
    for n in [0u32, 1, 4, 17] {
        check(
            &mut guest,
            "full_overwrite",
            n,
            (0..n).map(|i| (i * 3 + 1) + (i * 5 + 2) + 5).sum::<u32>(),
        );
        check(
            &mut guest,
            "conditional_must_keep_fill",
            n,
            (0..n).map(|i| if i % 2 == 0 { i } else { 7 }).sum::<u32>(),
        );
        check(
            &mut guest,
            "self_read_must_keep_fill",
            n,
            (0..n).map(|i| 11 + i).sum::<u32>(),
        );
    }
}

#[test]
fn multi_array_simd_and_exact_left_to_right_f32_reduction() {
    let mut guest = session(
        r####"
import * as simd from "std/simd"

func f32_bits (x: F32): U32 =>
  let (b, _, _, _) = simd.f32_bits (x, 0.0, 0.0, 0.0)
  return b

io multi_init (packed: U32): U32 =>
  let n = packed >> 4
  let seed = packed & 15
  let px = @array.fill n 0.0
  let vx = @array.fill n 0.0
  let ax = @array.fill n 0.0
  if px.length < n or vx.length < n or ax.length < n:
    return 0
  let base = U32.to_f32 (seed & 15)
  for i in 0 .. n:
    let fi = U32.to_f32 (i & 1023)
    px[i] := base + fi * 0.01
    vx[i] := fi * 0.02
    ax[i] := 0.5 - fi * 0.001
  let sp: F32 = 0.0
  for i in 0 .. n:
    sp := self + px[i]
  let sv: F32 = 0.0
  for i in 0 .. n:
    sv := self + vx[i]
  let sa: F32 = 0.0
  for i in 0 .. n:
    sa := self + ax[i]
  return f32_bits (sp + sv + sa)

io multi_init_ref (packed: U32): U32 =>
  let n = packed >> 4
  let seed = packed & 15
  let px = @array.fill n 0.0
  let vx = @array.fill n 0.0
  let ax = @array.fill n 0.0
  if px.length < n or vx.length < n or ax.length < n:
    return 0
  let base = U32.to_f32 (seed & 15)
  let i: U32 = 0
  for ever:
    if i >= n:
      break
    let fi = U32.to_f32 (i & 1023)
    px[i] := base + fi * 0.01
    vx[i] := fi * 0.02
    ax[i] := 0.5 - fi * 0.001
    i := self + 1
  let sp: F32 = 0.0
  let j: U32 = 0
  for ever:
    if j >= n:
      break
    sp := self + px[j]
    j := self + 1
  let sv: F32 = 0.0
  let k: U32 = 0
  for ever:
    if k >= n:
      break
    sv := self + vx[k]
    k := self + 1
  let sa: F32 = 0.0
  let l: U32 = 0
  for ever:
    if l >= n:
      break
    sa := self + ax[l]
    l := self + 1
  return f32_bits (sp + sv + sa)

io exact_f32_sum_order (n: U32): U32 =>
  let xs = @array.fill n 0.0
  if xs.length < n:
    return 0
  for i in 0 .. n:
    xs[i] := if i == 0 then 16777216.0 else 0.75
  let s1: F32 = 0.0
  for i in 0 .. n:
    s1 := self + xs[i]
  let s2: F32 = 0.0
  let j: U32 = 0
  for ever:
    if j >= n:
      break
    s2 := self + xs[j]
    j := self + 1
  return if f32_bits s1 == f32_bits s2 then f32_bits s1 else 0xdeadbeef

io f32_sum_nan_canon (n: U32): U32 =>
  let xs = @array.fill n 1.0
  if xs.length < n:
    return 0
  if n > 3:
    xs[3] := 0.0 / 0.0
  let s: F32 = 0.0
  for i in 0 .. n:
    s := self + xs[i]
  return f32_bits s

io f32_sum_oob (n: U32): U32 =>
  let xs = @array.fill n 1.0
  let s: F32 = 0.0
  let lim = n + 1
  if lim > xs.length:
    return @panic "oob"
  for i in 0 .. lim:
    s := self + xs[i]
  return f32_bits s
"####,
        &BuildOptions::default(),
    );
    for n in [0u32, 1, 3, 4, 7, 8, 9, 15, 16, 17, 35, 65] {
        let input = (n << 4) | 9;
        let expected = call(&mut guest, "multi_init_ref", input);
        assert_eq!(call(&mut guest, "multi_init", input), expected, "n={n}");
        assert_ne!(
            call(&mut guest, "exact_f32_sum_order", n),
            AbiValue::U32(0xdeadbeef),
            "n={n}"
        );
    }
    check(&mut guest, "f32_sum_nan_canon", 20u32, 0x7fc00000u32);
    trap(&mut guest, "f32_sum_oob", 16u32);
}

#[test]
fn branchless_merge_handles_odd_tails_and_preserves_sort_order() {
    let mut guest = session(
        r####"
func merge_u32 (src: #[U32]) -> (dst: own #[U32]) -> (lo: U32) -> (mid: U32) -> (hi: U32): #[U32] =>
  if mid > src.length or hi > src.length or hi > dst.length or mid > hi:
    return @panic "oob"
  let i = lo
  let j = mid
  let k = lo
  for ever:
    if i >= mid or j >= hi:
      break
    if k >= dst.length:
      return @panic "oob"
    if src[i] <= src[j]:
      dst[k] := src[i]
      i := self + 1
    else:
      dst[k] := src[j]
      j := self + 1
    k := self + 1
  for ever:
    if i >= mid:
      break
    if k >= dst.length:
      return @panic "oob"
    dst[k] := src[i]
    i := self + 1
    k := self + 1
  for ever:
    if j >= hi:
      break
    if k >= dst.length:
      return @panic "oob"
    dst[k] := src[j]
    j := self + 1
    k := self + 1
  return dst

io sort_u32_hash (packed: U32): U32 =>
  let n = packed >> 8
  let seed = packed & 255
  let a = @array.fill n 0
  let b = @array.fill n 0
  if a.length < n:
    return 0
  let s = seed | 1
  for i in 0 .. n:
    s := self * 1664525 + 1013904223
    a[i] := s
  let width: U32 = 1
  let in_b = false
  for ever:
    if width >= n:
      break
    let lo: U32 = 0
    let step = width << 1
    for ever:
      if lo >= n:
        break
      let mid = if lo + width > n then n else lo + width
      let hi = if lo + step > n then n else lo + step
      b := merge_u32 a self lo mid hi
      lo := self + step
    width := self << 1
    if width >= n:
      in_b := true
      break
    let lo2: U32 = 0
    let step2 = width << 1
    for ever:
      if lo2 >= n:
        break
      let mid2 = if lo2 + width > n then n else lo2 + width
      let hi2 = if lo2 + step2 > n then n else lo2 + step2
      a := merge_u32 b self lo2 mid2 hi2
      lo2 := self + step2
    width := self << 1
  let sorted = if in_b then b else a
  let hash: U32 = 0
  for i in 0 .. sorted.length:
    if i > 0 and sorted[i] < sorted[i - 1]:
      return 0xdeadbeef
    hash := (self * 31) ^ sorted[i]
  return hash
"####,
        &BuildOptions::default(),
    );
    for n in [0u32, 1, 2, 3, 4, 5, 7, 8, 9, 16, 17, 63, 64, 129] {
        assert_ne!(
            call(&mut guest, "sort_u32_hash", (n << 8) | 42),
            AbiValue::U32(0xdeadbeef),
            "n={n}"
        );
    }
}

#[test]
fn four_k_matmul_emits_load_splat_and_matches_scalar() {
    let built = build(
        r####"
import * as simd from "std/simd"

func f32_bits (x: F32): U32 =>
  let (b, _, _, _) = simd.f32_bits (x, 0.0, 0.0, 0.0)
  return b

io check_matmul (packed: U32): U32 =>
  let rows = (packed >> 16) & 255
  let n = (packed >> 8) & 255
  let m = packed & 255
  if rows > 16 or n > 16 or m > 16:
    return 0
  let a = @array.fill 256 0.0
  let b = @array.fill 256 0.0
  let c1 = @array.fill 256 0.0
  let c2 = @array.fill 256 0.0
  let s: U32 = 12345
  let rn = rows * n
  let nm = n * m
  let rm = rows * m
  for i in 0 .. rn:
    s := self * 1664525 + 1013904223
    a[i] := U32.to_f32 (s & 127) * 0.0625
  for i in 0 .. nm:
    s := self * 1664525 + 1013904223
    b[i] := U32.to_f32 (s & 127) * 0.0625
  for row in 0 .. rows:
    let ro = row * n
    let co = row * m
    for k in 0 .. n:
      let aik = a[ro + k]
      let ko = k * m
      for col in 0 .. m:
        let dst = co + col
        c1[dst] := c1[dst] + aik * b[ko + col]
  let r: U32 = 0
  for ever:
    if r >= rows:
      break
    let k: U32 = 0
    for ever:
      if k >= n:
        break
      let aik = a[r * n + k]
      let col: U32 = 0
      for ever:
        if col >= m:
          break
        let dst = r * m + col
        c2[dst] := c2[dst] + aik * b[k * m + col]
        col := self + 1
      k := self + 1
    r := self + 1
  for i in 0 .. rm:
    if f32_bits c1[i] != f32_bits c2[i]:
      return 0xdeadbeef
  return 1
"####,
        &BuildOptions::default(),
        CompilerMode::Session,
    );
    assert_opcode(built.wasm(), 0xfd09); // v128.load32_splat
    let mut guest = instantiate(&built);
    for (rows, n, m) in [
        (4u32, 1, 8),
        (4, 2, 8),
        (4, 3, 8),
        (4, 4, 8),
        (4, 5, 11),
        (6, 7, 16),
        (8, 16, 16),
    ] {
        assert_eq!(
            call(&mut guest, "check_matmul", (rows << 16) | (n << 8) | m),
            AbiValue::U32(1),
            "{rows}x{n}x{m}"
        );
    }
}

#[test]
fn vector_streams_preserve_view_offsets_prefixes_and_tails() {
    // Use direct closures so the early-exit flag in std/iter cannot mask scalar fallback.
    let built = build(
        r#"
io zipped (xs: #[U32]): U32 =>
  let mul = func (p: (U32, U32)) =>
    let (a, b) = p
    return a * b
  let sum = func (acc: U32) -> (x: U32) => acc + x
  let step = func (acc: U32) -> (p: (U32, U32)) =>
    let v = mul p
    let next = sum acc v
    return next
  if xs.length == 0:
    return 0
  let ys = xs.view 1 xs.length
  let total: U32 = 0
  for i in 0..ys.length:
    if i < xs.length:
      let next = step total (xs[i], ys[i])
      total := next
  return total

io scanned (xs: #[U32]): U32 =>
  let add = func (a: U32) -> (b: U32) => a + b
  let xor = func (a: U32) -> (b: U32) => a ^ b
  let step = func (p: (U32, U32)) -> (x: U32) =>
    let (state, acc) = p
    let prefix = add state x
    let next = xor acc prefix
    return (prefix, next)
  let pair: (U32, U32) = (7, 11)
  for x in xs:
    let next = step pair x
    pair := next
  let (_, result) = pair
  return result
"#,
        &BuildOptions::default(),
        CompilerMode::Session,
    );
    assert_opcode(built.wasm(), 0xfdb5); // i32x4.mul in the paired reduction
    assert_opcode(built.wasm(), 0xfd0d); // i8x16.shuffle in the prefix scan
    let mut guest = instantiate(&built);
    for n in [0u32, 1, 15, 16, 17, 18, 32, 33, 66] {
        let xs: Vec<_> = (0..n).map(|i| i.wrapping_mul(0x9e37_79b9)).collect();
        let dot = xs.windows(2).fold(0u32, |acc, pair| {
            acc.wrapping_add(pair[0].wrapping_mul(pair[1]))
        });
        let mut prefix = 7u32;
        let scan = xs.iter().fold(11u32, |acc, &x| {
            prefix = prefix.wrapping_add(x);
            acc ^ prefix
        });
        check(&mut guest, "zipped", words(xs.iter().copied()), dot);
        check(&mut guest, "scanned", words(xs), scan);
    }
}
