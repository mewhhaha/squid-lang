use super::helpers::*;
use squid_cli::{
    project_client::BuildOptions,
    test_harness::{AbiValue::U32, GuestInstance},
};

fn module(source: &str, simd: bool) -> GuestInstance {
    let (_dir, mut client) = project(BuildOptions::default());
    let built = edit(&mut client, source);
    if simd {
        assert!(
            contains_simd(built.assert_ok().wasm()),
            "expected a v128 instruction"
        );
    }
    guest(&built)
}

fn next_lcg(state: u32) -> u32 {
    state.wrapping_mul(1664525).wrapping_add(1013904223)
}

#[test]
fn tier5a_branchless_merge_overlapping_copy_and_bounds() {
    let mut guest = module(MERGE, false);
    for n in [0, 1, 2, 3, 7, 16, 17, 63, 100] {
        let mut state = 98765;
        let mut expected: Vec<_> = (0..n)
            .map(|_| {
                state = next_lcg(state);
                state
            })
            .collect();
        expected.sort_unstable();
        assert_eq!(
            call(&mut guest, "sort_vec", U32(n)),
            words(expected),
            "sort_vec({n})"
        );
    }
    assert_eq!(call(&mut guest, "aliased_copy_tail", U32(8)), words([1; 8]));
    let params = |dst: u32, src: u32| U32((6 << 24) | (3 << 16) | (dst << 8) | src);
    assert_eq!(
        call(&mut guest, "merge_dst_oob", params(6, 6)),
        words([1, 3, 5, 7, 9, 11])
    );
    trap(guest.call("merge_dst_oob", params(4, 6)));
    trap(guest.call("merge_dst_oob", params(6, 5)));
}

#[test]
fn tier5b_maybe_vec3_simd_preserves_layout_nans_aliases_and_bounds() {
    let mut guest = module(VEC3, true);
    for mode in [0, 1] {
        for steps in [1, 2, 5] {
            let got = unpack_words(call(
                &mut guest,
                "vec3_indirect_step",
                U32((mode << 16) | (steps << 8) | 9),
            ));
            for i in 0..9 {
                let b = i * 4;
                if i % 3 == 1 {
                    assert_eq!(got[b], 0, "slot {i}");
                    continue;
                }
                assert_eq!(got[b], 1, "slot {i}");
                if i == 3 {
                    assert_eq!(got[b + 2], 0x7fc00000, "mode {mode}, steps {steps}");
                } else {
                    let f = (i + 1) as f32;
                    let direction = if mode == 1 { -1. } else { 1. };
                    let mut expected = [f, f * 2., f * 0.25];
                    for _ in 0..steps {
                        for (value, delta) in expected.iter_mut().zip([0.25, 0.5, 0.125]) {
                            *value += direction * delta;
                        }
                    }
                    assert_eq!(got[b + 1..b + 4], expected.map(f32::to_bits));
                }
            }
        }
    }
    trap(guest.call("vec3_indirect_step", U32((2 << 16) | (3 << 8) | 8)));
    assert_eq!(
        call(&mut guest, "vec3_self_alias", U32(4)),
        words([48, 96, 144, 192])
    );
}

#[test]
fn tier5c_matmul_row_and_column_tails_nans_strides_and_bounds() {
    let mut guest = module(MATMUL, true);
    for (rows, inner, cols) in [
        (1, 3, 16),
        (2, 4, 16),
        (3, 5, 19),
        (4, 8, 35),
        (5, 7, 15),
        (16, 16, 32),
    ] {
        let got = call(
            &mut guest,
            "matmul_rect",
            U32(((cols << 16) | (inner << 8) | rows) as u32),
        );
        let mut state = 54321;
        let mut sample = || {
            state = next_lcg(state);
            (state & 63) as f32 * 0.125
        };
        let a: Vec<_> = (0..rows * inner).map(|_| sample()).collect();
        let b: Vec<_> = (0..inner * cols).map(|_| sample()).collect();
        let mut c = vec![0.5_f32; rows * cols];
        for r in 0..rows {
            for k in 0..inner {
                for col in 0..cols {
                    c[r * cols + col] += a[r * inner + k] * b[k * cols + col];
                }
            }
        }
        float_bits(got, &c);
    }
    let nan_words = lane_bits(call(&mut guest, "matmul_nan_2row", U32(19)));
    for row in [0, 1, 2] {
        assert_eq!(nan_words[row * 19 + 5], 0x7fc00000, "row {row} col 5");
        assert_eq!(nan_words[row * 19 + 17], 0x7fc00000, "row {row} col 17");
    }
    let overlap = lane_bits(call(&mut guest, "matmul_overlap_c", U32(16)));
    assert_eq!(
        overlap[..20],
        [2.0_f32; 4]
            .into_iter()
            .chain([4.; 12])
            .chain([2.; 4])
            .map(f32::to_bits)
            .collect::<Vec<_>>()
    );
    trap(guest.call("matmul_oob", U32(16)));
}

#[test]
fn tier5d_masked_and_unmasked_reductions_cover_edges_and_traps() {
    let mut guest = module(REDUCE, true);
    for mode in [0, 1, 2] {
        for (start, end, len) in [
            (0, 0, 0),
            (0, 1, 1),
            (2, 17, 20),
            (2, 18, 20),
            (0, 32, 32),
            (3, 36, 40),
            (5, 3, 20),
            (2, 100, 100),
        ] {
            let got = call(
                &mut guest,
                "masked_reduce",
                U32((mode << 24) | (len << 16) | (end << 8) | start),
            );
            let (count, sum) = (start..end)
                .filter(|i| mode == 1 || mode == 2 && (i % 3 == 0 || i % 5 == 0))
                .fold((0, 0), |(count, sum), i| (count + 1, sum + i));
            assert_eq!(got, words([count, sum]), "{mode},{start},{end},{len}");
        }
    }
    trap(guest.call("masked_reduce", U32((2 << 24) | (20 << 16) | (21 << 8))));
    for (start, end, len) in [(0, 0, 0), (0, 15, 15), (0, 16, 16), (1, 35, 40), (5, 2, 10)] {
        let got = call(
            &mut guest,
            "unmasked_reduce",
            U32((len << 16) | (end << 8) | start),
        );
        let (sum, xor) = (start..end)
            .map(|i| (i * 17 + 3) ^ (i << 5))
            .fold((0_u32, 0), |(sum, xor), v| (sum.wrapping_add(v), xor ^ v));
        assert_eq!(got, words([sum, xor]), "{start},{end},{len}");
    }
    trap(guest.call("unmasked_reduce", U32((16 << 16) | (20 << 8))));
}

#[test]
fn tier5e_escape_time_simd_covers_divergence_tails_and_live_carry() {
    let mut guest = module(ESCAPE, true);
    for (size, limit) in [
        (0, 10),
        (1, 10),
        (3, 10),
        (4, 0),
        (4, 1),
        (4, 2),
        (5, 25),
        (15, 50),
        (16, 100),
        (17, 100),
        (32, 100),
    ] {
        let inv = if size == 0 { 0.0 } else { 1.0 / size as f32 };
        let mut total = 0;
        for py in 0..size {
            let ci = (py as f32 * inv) * 2.4 - 1.2;
            for px in 0..size {
                let cr = (px as f32 * inv) * 3.0 - 2.0;
                let (mut zr, mut zi) = (0.0_f32, 0.0_f32);
                for _ in 0..limit {
                    let (zr2, zi2) = (zr * zr, zi * zi);
                    if zr2 + zi2 > 4.0 {
                        break;
                    }
                    zi = (2.0 * zr) * zi + ci;
                    zr = (zr2 - zi2) + cr;
                    total += 1;
                }
            }
        }
        assert_eq!(
            number(&mut guest, "mandel_small", U32((limit << 8) | size)),
            total,
            "{size},{limit}"
        );
    }
    let (mut total, mut acc) = (0, 0.0_f32);
    for px in 0..9 {
        let cr = px as f32 * 0.1;
        let mut zr = 0.0_f32;
        for _ in 0..10 {
            if zr > 2.0 {
                break;
            }
            zr = (zr + cr) + 0.5;
            total += 1;
        }
        acc += zr;
    }
    assert_eq!(
        number(&mut guest, "non_dead_carry_fallback", U32(9)),
        total + (acc * 10.0) as u32
    );
}

#[test]
fn tier5f_simd_lcg_and_scalar_affine_unroll_cover_remainders() {
    let mut guest = module(LCG, true);
    for n in [0, 1, 2, 7, 8, 9, 15, 16, 17, 31, 32, 33, 100, 1007] {
        let (mut state, mut acc) = (43, 0);
        let (mut scalar, mut folded) = (1337, 0_u32);
        for _ in 0..n {
            state = next_lcg(state);
            acc ^= state >> 16;
            scalar = next_lcg(scalar);
            folded = folded.wrapping_mul(31) ^ (scalar >> 16);
        }
        assert_eq!(
            number(&mut guest, "lcg_xor", U32((n << 16) | 42)),
            acc ^ state,
            "{n}"
        );
        assert_eq!(
            number(&mut guest, "lcg_scalar8", U32(n)),
            folded ^ scalar,
            "{n}"
        );
    }
    for (start, end) in [(0, 0), (5, 3), (3, 20), (1, 33), (7, 55)] {
        let (mut state, mut acc) = (77, 5_u32);
        for _ in start..end {
            state = next_lcg(state);
            acc = acc.wrapping_add(state & 65535);
        }
        assert_eq!(
            number(&mut guest, "lcg_add_range", U32((end << 8) | start)),
            acc ^ state,
            "{start}..{end}"
        );
    }
}

const MERGE: &str = r###"func merge_range (src: #[U32]) -> (dst: own #[U32]) -> (lo: U32) -> (mid: U32) -> (hi: U32): #[U32] =>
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

func merge_pass (src: #[U32]) -> (dst: own #[U32]) -> (width: U32) -> (n: U32): #[U32] =>
  let lo: U32 = 0
  let step = width << 1
  for ever:
    if lo >= n:
      break
    let mid = lo + width
    if mid > n:
      mid := n
    let hi = lo + step
    if hi > n:
      hi := n
    dst := merge_range src self lo mid hi
    lo := self + step
  return dst

io sort_vec (n: U32): #[U32] =>
  let a = @array.fill n 0
  let b = @array.fill n 0
  if a.length < n:
    return a
  let s: U32 = 98765
  for i in 0 .. n:
    s := self * 1664525 + 1013904223
    a[i] := s
  let width: U32 = 1
  let in_b = false
  for ever:
    if width >= n:
      break
    b := merge_pass a self width n
    width := self << 1
    if width >= n:
      in_b := true
      break
    a := merge_pass b self width n
    width := self << 1
  return if in_b then b else a

// Self-overlapping copy-tail (dst == src, k = i + 1) must fall back from memory.copy!
io aliased_copy_tail (n: U32): #[U32] =>
  let a = @array.fill n 0
  if a.length < n:
    return a
  for idx in 0 .. n:
    a[idx] := idx + 1
  let i: U32 = 0
  let k: U32 = 1
  let lim = if n > 0 then n - 1 else 0
  if lim > a.length:
    return a
  for ever:
    if i >= lim or k >= a.length:
      break
    a[k] := a[i]
    i := self + 1
    k := self + 1
  return a

// OOB dst in 2-way merge loop or copy-tail must trap!
io merge_dst_oob (packed: U32): #[U32] =>
  let n_src = packed & 255
  let n_dst = (packed >> 8) & 255
  let mid = (packed >> 16) & 255
  let hi = (packed >> 24) & 255
  let src = @array.fill n_src 0
  if src.length < n_src:
    return src
  for idx in 0 .. n_src:
    src[idx] := idx * 2 + 1
  let dst = @array.fill n_dst 0
  return merge_range src dst 0 mid hi
"###;

const VEC3: &str = r###"import * as simd from "std/simd"

func f32_bits (x: F32): U32 =>
  let (b, _, _, _) = simd.f32_bits (x, 0.0, 0.0, 0.0)
  return b

type Pos is data = $Pos { x: F32, y: F32, z: F32 }
type Vel is data = $Vel { vx: F32, vy: F32, vz: F32 }

// 5B-1 + 5B-2: scrambled field construction, sub, $Nothing preservation, NaN canonicalization, indirect dense_ids!
io vec3_indirect_step (packed: U32): #[U32] =>
  let n = packed & 255
  let steps = (packed >> 8) & 255
  let mode = (packed >> 16) & 255
  let pos: #[Maybe Pos] = @array.fill n $Nothing
  let vel: #[Maybe Vel] = @array.fill n $Nothing
  if pos.length < n or vel.length < n:
    return #[]
  let zero = U32.to_f32 (packed & 0)
  let inf = 1.0 / zero
  for i in 0 .. n:
    let f = U32.to_f32 (i + 1)
    if (i % 3) != 1:
      let y0 = if i == 3 then inf else f * 2.0
      let vy0 = if i == 3 then (if mode == 1 then inf else 0.0 - inf) else 0.5
      pos[i] := $Just ($Pos { x: f, y: y0, z: f * 0.25 })
      vel[i] := $Just ($Vel { vx: 0.25, vy: vy0, vz: 0.125 })
  let ids = @array.fill n 0
  if ids.length < n:
    return #[]
  for i in 0 .. n:
    ids[i] := if mode == 2 and i == (n - 1) then n else (n - 1 - i)
  if mode == 1:
    // Subtract with scrambled field ordering in record literal
    for _ in 0 .. steps:
      for k in 0 .. n:
        let id = ids[k]
        if id >= pos.length or id >= vel.length:
          return @panic "oob"
        if let $Just ($Pos { z, x, y }) = pos[id]:
          if let $Just ($Vel { vz, vx, vy }) = vel[id]:
            pos[id] := $Just ($Pos { z: z - vz, y: y - vy, x: x - vx })
  else:
    // Add via indirect index scan (mode=0 valid, mode=2 traps on ids[n-1] == n)
    for _ in 0 .. steps:
      for k in 0 .. n:
        let id = ids[k]
        if id >= pos.length or id >= vel.length:
          return @panic "oob"
        if let $Just ($Pos { x, y, z }) = pos[id]:
          if let $Just ($Vel { vx, vy, vz }) = vel[id]:
            pos[id] := $Just ($Pos { x: x + vx, y: y + vy, z: z + vz })
  let out = @array.fill (n * 4) 0
  if pos.length < n:
    return out
  for i in 0 .. n:
    let base = i * 4
    if base < out.length and 4 <= out.length - base:
      case pos[i] of
        $Just ($Pos { x, y, z }) =>
          out[base] := 1
          out[base + 1] := f32_bits x
          out[base + 2] := f32_bits y
          out[base + 3] := f32_bits z
        $Nothing =>
          out[base] := 0
  return out

// Self-aliased pos == vel (doubling every lane)
io vec3_self_alias (n: U32): #[U32] =>
  let pos: #[Maybe Pos] = @array.fill n $Nothing
  if pos.length < n:
    return #[]
  for i in 0 .. n:
    let f = U32.to_f32 (i + 1)
    pos[i] := $Just ($Pos { x: f, y: f * 2.0, z: f * 3.0 })
  for _ in 0 .. 3:
    for i in 0 .. n:
      if let $Just ($Pos { x, y, z }) = pos[i]:
        if let $Just ($Pos { x: vx, y: vy, z: vz }) = pos[i]:
          pos[i] := $Just ($Pos { x: x + vx, y: y + vy, z: z + vz })
  let out = @array.fill n 0
  if out.length < n:
    return out
  for i in 0 .. n:
    case pos[i] of
      $Just ($Pos { x, y, z }) =>
        out[i] := F32.to_u32 (x + y + z)
      $Nothing =>
        out[i] := 0
  return out
"###;

const MATMUL: &str = r###"io matmul_rect (packed: U32): #[F32] =>
  let rows = packed & 255
  let inner = (packed >> 8) & 255
  let cols = (packed >> 16) & 255
  if rows > 64 or inner > 64 or cols > 64:
    return #[]
  let a = @array.fill 4096 0.0
  let b = @array.fill 4096 0.0
  let c = @array.fill 4096 0.5
  let s: U32 = 54321
  for i in 0 .. (rows * inner):
    s := self * 1664525 + 1013904223
    a[i] := U32.to_f32 (s & 63) * 0.125
  for i in 0 .. (inner * cols):
    s := self * 1664525 + 1013904223
    b[i] := U32.to_f32 (s & 63) * 0.125
  for row in 0 .. rows:
    let row_off_a = row * inner
    let row_off_c = row * cols
    for k in 0 .. inner:
      let aik = a[row_off_a + k]
      let k_off = k * cols
      for col in 0 .. cols:
        let dst = row_off_c + col
        c[dst] := c[dst] + aik * b[k_off + col]
  let out = @array.fill (rows * cols) 0.0
  for i in 0 .. out.length:
    if i < c.length:
      out[i] := c[i]
  return out

// NaN canonicalization in BOTH row 0 and row 1 (SIMD tile col=5 AND scalar tail col=17)
io matmul_nan_2row (m: U32): #[F32] =>
  if m > 32:
    return #[]
  let a = @array.fill 6 1.0
  let b = @array.fill 64 1.0
  let c = @array.fill 96 0.0
  let zero = U32.to_f32 (m & 0)
  let inf = 1.0 / zero
  a[0] := inf
  a[2] := 0.0 - inf
  a[4] := inf
  if m > 5:
    b[5] := 0.0
  if m > 17:
    b[17] := 0.0
  for row in 0 .. 3:
    let row_off_a = row * 2
    let row_off_c = row * m
    for k in 0 .. 2:
      let aik = a[row_off_a + k]
      let k_off = k * m
      for col in 0 .. m:
        let dst = row_off_c + col
        c[dst] := c[dst] + aik * b[k_off + col]
  let out = @array.fill (3 * m) 0.0
  for i in 0 .. out.length:
    if i < c.length:
      out[i] := c[i]
  return out

// Overlapping c_stride < cols MUST fall back to sequential row order!
io matmul_overlap_c (m: U32): #[F32] =>
  if m > 32:
    return #[]
  let a = @array.fill 4 1.0
  let b = @array.fill 64 1.0
  let c = @array.fill 40 0.0
  let c_stride: U32 = 4
  for row in 0 .. 2:
    let row_off_a = row * 2
    let row_off_c = row * c_stride
    for k in 0 .. 2:
      let aik = a[row_off_a + k]
      let k_off = k * m
      for col in 0 .. m:
        let dst = row_off_c + col
        c[dst] := c[dst] + aik * b[k_off + col]
  let out = @array.fill (m + 8) 0.0
  for i in 0 .. out.length:
    if i < c.length:
      out[i] := c[i]
  return out

// OOB row access must fall back and trap!
io matmul_oob (m: U32): F32 =>
  let a = @array.fill 4 1.0
  let b = @array.fill (2 * m) 1.0
  let c = @array.fill (m + 4) 0.0
  for row in 0 .. 2:
    let row_off_a = row * 2
    let row_off_c = row * m
    if row_off_a > a.length or 2 > a.length - row_off_a or row_off_c > c.length or m > c.length - row_off_c:
      return @panic "oob"
    for k in 0 .. 2:
      let aik = a[row_off_a + k]
      let k_off = k * m
      if k_off > b.length or m > b.length - k_off:
        return @panic "oob"
      for col in 0 .. m:
        let dst = row_off_c + col
        c[dst] := c[dst] + aik * b[k_off + col]
  return c.at 0
"###;

const REDUCE: &str = r###"io masked_reduce (packed: U32): #[U32] =>
  let start = packed & 255
  let end = (packed >> 8) & 255
  let len = (packed >> 16) & 255
  let mode = (packed >> 24) & 255
  let flags = @array.fill len false
  if flags.length < len:
    return #[]
  for i in 0 .. len:
    flags[i] := if mode == 0 then false
      else if mode == 1 then true
      else ((i % 3) == 0 or (i % 5) == 0)
  let count: U32 = 0
  let sum: U32 = 0
  if start < end:
    if end > flags.length:
      return @panic "oob"
    for i in start .. end:
      if flags[i]:
        count := self + 1
        sum := self + i
  return #[count, sum]

io unmasked_reduce (packed: U32): #[U32] =>
  let start = packed & 255
  let end = (packed >> 8) & 255
  let len = (packed >> 16) & 255
  let arr = @array.fill len 0
  if arr.length < len:
    return #[]
  for i in 0 .. len:
    arr[i] := (i * 17 + 3) ^ (i << 5)
  let sum: U32 = 0
  let xr: U32 = 0
  if start < end:
    if end > arr.length:
      return @panic "oob"
    for i in start .. end:
      sum := self + arr[i]
    for i in start .. end:
      xr := self ^ arr[i]
  return #[sum, xr]
"###;

const ESCAPE: &str = r###"io mandel_small (packed: U32): U32 =>
  let size = packed & 255
  let limit = (packed >> 8) & 255
  let inv = if size > 0 then 1.0 / U32.to_f32 size else 0.0
  let total: U32 = 0
  for py in 0 .. size:
    let ci = U32.to_f32 py * inv * 2.4 - 1.2
    for px in 0 .. size:
      let cr = U32.to_f32 px * inv * 3.0 - 2.0
      let zr = 0.0
      let zi = 0.0
      let it: U32 = 0
      for ever:
        if it >= limit:
          break
        let zr2 = zr * zr
        let zi2 = zi * zi
        if zr2 + zi2 > 4.0:
          break
        let next_zi = 2.0 * zr * zi + ci
        zr := zr2 - zi2 + cr
        zi := next_zi
        it := self + 1
      total := self + it
  return total

// When a non-it carry (zr) is ALSO used after the inner loop, 5E MUST fall back to scalar!
io non_dead_carry_fallback (n: U32): U32 =>
  let total: U32 = 0
  let acc = 0.0
  for px in 0 .. n:
    let cr = U32.to_f32 px * 0.1
    let zr = 0.0
    let it: U32 = 0
    for ever:
      if it >= 10:
        break
      if zr > 2.0:
        break
      zr := zr + cr + 0.5
      it := self + 1
    total := self + it
    acc := self + zr
  return total + F32.to_u32 (acc * 10.0)
"###;

const LCG: &str = r###"io lcg_xor (packed: U32): U32 =>
  let seed = packed & 65535
  let n = packed >> 16
  let state = seed | 1
  let acc: U32 = 0
  for _ in 0 .. n:
    state := self * 1664525 + 1013904223
    acc := self ^ (state >> 16)
  return acc ^ state

io lcg_add_range (packed: U32): U32 =>
  let start = packed & 255
  let end = (packed >> 8) & 255
  let state: U32 = 77
  let acc: U32 = 5
  for _ in start .. end:
    state := self * 1664525 + 1013904223
    acc := self + (state & 65535)
  return acc ^ state

// Non-associative 2-op carry exercises the 8x scalar unroll fallback!
io lcg_scalar8 (n: U32): U32 =>
  let state: U32 = 1337
  let acc: U32 = 0
  for _ in 0 .. n:
    state := self * 1664525 + 1013904223
    acc := (self * 31) ^ (state >> 16)
  return acc ^ state
"###;

#[test]
fn affine_keys_preserve_repeated_writes_and_final_state() {
    let mut guest = module(
        r#"
io bins (n: U32): #[U32] =>
  let counts = @array.fill 4 0u32
  if counts.length < 4:
    return @panic "bins"
  let state = 17u32
  for _ in 3..n:
    state := self * 1664525 + 1013904200 + 23
    let k = (state >> 16) & 3
    counts[k] := counts[k] * 31 + state
  return counts.push state
"#,
        true,
    );
    for n in [0, 3, 4, 18, 19, 20, 35, 40, 1007] {
        let mut state = 17;
        let mut bins = [0_u32; 4];
        for _ in 3..n {
            state = next_lcg(state);
            let bin = &mut bins[((state >> 16) & 3) as usize];
            *bin = bin.wrapping_mul(31).wrapping_add(state);
        }
        let expected = words(bins.into_iter().chain([state]));
        assert_eq!(call(&mut guest, "bins", U32(n)), expected, "n={n}");
    }
}
