use super::helpers::{as_words, guest, u64_at, words};
use squid_cli::test_harness::AbiValue::{U32, Unit};
#[test]
fn invariant_u64_reciprocals() {
    let source = r###"
func div_rem_loop (vals: #[U64]) -> (d: U64): #[U64] =>
  let out: #[U64] = #[]
  for i in 0 .. vals.length:
    let x = vals[i]
    out := self.push (x / d)
    out := self.push (x % d)
  return out

func div_rem_u32_loop (vals: #[U64]) -> (d32: U32): #[U64] =>
  let d = d32.to_u64
  let out: #[U64] = #[]
  for i in 0 .. vals.length:
    let x = vals[i]
    out := self.push (x / d)
    out := self.push (x % d)
  return out

io run_u64 (args: #[U32]): #[U32] =>
  if args.length < 2:
    return #[]
  let d = args[0].to_u64 | (args[1].to_u64 << 32u64)
  let vals: #[U64] = #[
    0u64,
    1u64,
    2u64,
    3u64,
    0x7fff_ffff_ffff_ffffu64,
    0x8000_0000_0000_0000u64,
    0x8000_0000_0000_0001u64,
    0xffff_ffff_ffff_fffeu64,
    0xffff_ffff_ffff_ffffu64,
    0x1234_5678_9abc_def0u64,
  ]
  let res = div_rem_loop vals d
  let out: #[U32] = #[]
  for i in 0 .. res.length:
    let v = res[i]
    out := self.push v.to_u32
    out := self.push (v >> 32u64).to_u32
  return out

io run_u32 (d32: U32): #[U32] =>
  let vals: #[U64] = #[
    0u64,
    1u64,
    0x7fff_ffff_ffff_ffffu64,
    0x8000_0000_0000_0000u64,
    0xffff_ffff_ffff_ffffu64,
    0xfedc_ba98_7654_3210u64,
  ]
  let res = div_rem_u32_loop vals d32
  let out: #[U32] = #[]
  for i in 0 .. res.length:
    let v = res[i]
    out := self.push v.to_u32
    out := self.push (v >> 32u64).to_u32
  return out
"###;
    let mut guest = guest(source);
    let inputs = [
        0u64,
        1,
        2,
        3,
        0x7fff_ffff_ffff_ffff,
        0x8000_0000_0000_0000,
        0x8000_0000_0000_0001,
        0xffff_ffff_ffff_fffe,
        u64::MAX,
        0x1234_5678_9abc_def0,
    ];
    for d in [
        1u64,
        2,
        3,
        4,
        7,
        10,
        16,
        1000003,
        0x8000_0000,
        0x8000_0001,
        0x7fff_ffff_ffff_ffff,
        0x8000_0000_0000_0000,
        0x8000_0000_0000_0001,
        0xffff_ffff_ffff_fffe,
        u64::MAX,
    ] {
        let got = as_words(
            guest
                .call("run_u64", words([d as u32, (d >> 32) as u32]))
                .unwrap(),
        );
        assert_eq!(got.len(), inputs.len() * 4);
        for (i, x) in inputs.into_iter().enumerate() {
            assert_eq!(u64_at(&got, i * 4), x / d, "{x} / {d}");
            assert_eq!(u64_at(&got, i * 4 + 2), x % d, "{x} % {d}");
        }
    }
    guest.call_expect_trap("run_u64", words([0, 0]));
    let inputs = [
        0u64,
        1,
        0x7fff_ffff_ffff_ffff,
        0x8000_0000_0000_0000,
        u64::MAX,
        0xfedc_ba98_7654_3210,
    ];
    for d in [1, 2, 3, 13, 256, 200016, 0x80000000, u32::MAX] {
        let got = as_words(guest.call("run_u32", U32(d)).unwrap());
        for (i, x) in inputs.into_iter().enumerate() {
            assert_eq!(u64_at(&got, i * 4), x / u64::from(d));
            assert_eq!(u64_at(&got, i * 4 + 2), x % u64::from(d));
        }
    }
    guest.call_expect_trap("run_u32", U32(0));
}

#[test]
fn simd_stencil_windows() {
    let source = r###"
import * as simd from "std/simd"

func stencil_pass (src: #[U8]) -> (dst: own #[U8]) -> (w: U32): #[U8] =>
  let wm1 = w - 1
  for y in 1 .. wm1:
    let row = y * w
    let up = row - w
    let dn = row + w
    let x: U32 = 1
    for ever:
      if x + 17 > w:
        break
      let u0 = simd.load_u8x16 (up + x - 1) src
      let m1 = simd.load_u8x16 (row + x) src
      let d2 = simd.load_u8x16 (dn + x + 1) src
      let s = simd.u8_add (simd.u8_add u0 m1) d2
      dst := simd.store_u8x16 (row + x) s self
      x := self + 16
    for tx in x .. wm1:
      let dst_i = row + tx
      if dst_i >= dst.length:
        return @panic "oob"
      dst[dst_i] := (((src.at (up + tx - 1)).to_u32 + (src.at (row + tx)).to_u32 + (src.at (dn + tx + 1)).to_u32) & 255).to_u8
  return dst

io run_stencil (args: #[U32]): U32 =>
  if args.length < 3:
    return 0
  let w = args[0]
  let src_len = args[1]
  let dst_len = args[2]
  let src = @array.fill src_len 0u8
  if src.length < src_len:
    return 0
  for i in 0 .. src_len:
    src[i] := ((i * 37 + 11) & 63).to_u8
  let dst = @array.fill dst_len 0u8
  let out = stencil_pass src dst w
  let acc: U32 = 0
  for i in 0 .. out.length:
    acc := self * 31 + out[i].to_u32
  return acc
"###;
    let mut guest = guest(source);
    for w in [4usize, 17, 18, 34, 37, 64] {
        let n = w * w;
        let src: Vec<_> = (0..n).map(|i| ((i * 37 + 11) & 63) as u8).collect();
        let mut dst = vec![0; n];
        for y in 1..w - 1 {
            for x in 1..w - 1 {
                let i = y * w + x;
                dst[i] = src[i - w - 1]
                    .wrapping_add(src[i])
                    .wrapping_add(src[i + w + 1]);
            }
        }
        let expected = dst
            .into_iter()
            .fold(0u32, |acc, v| acc.wrapping_mul(31).wrapping_add(v.into()));
        assert_eq!(
            guest
                .call("run_stencil", words([w as u32, n as u32, n as u32]))
                .unwrap(),
            U32(expected),
            "width {w}"
        );
    }
    guest.call_expect_trap("run_stencil", words([34, 34 * 34 - 1, 34 * 34]));
    guest.call_expect_trap("run_stencil", words([34, 34 * 34, 32 * 34 + 32]));
}

#[test]
fn range_copy_and_equality_bound() {
    let source = r###"
io test_copy (args: #[U32]): U32 =>
  if args.length < 3:
    return 0
  let n = args[0]
  let dst_len = args[1]
  let src_len = args[2]
  let src = @array.fill src_len 0
  let dst = @array.fill dst_len 0
  if src.length < src_len:
    return 0
  for i in 0 .. src_len:
    src[i] := i * 17 + 3
  if n > dst.length or n > src.length:
    return @panic "oob"
  for i in 0 .. n:
    dst[i] := src[i]
  // Self-copy must also work identically.
  for i in 0 .. n:
    dst[i] := dst[i]
  let h: U32 = 0
  for i in 0 .. dst.length:
    h := self * 131 + dst[i]
  return h

io test_eq_bound (args: #[U32]): #[U32] =>
  if args.length < 3:
    return #[]
  let n = args[0]
  let r0 = args[1]
  let arr_len = args[2]
  let perm = @array.fill arr_len 0
  let cnt = @array.fill arr_len 2
  if perm.length < arr_len or cnt.length < arr_len:
    return #[]
  for i in 0 .. arr_len:
    perm[i] := i + 10
  let r = r0
  let done = false
  for ever:
    if r == n:
      done := true
      break
    if perm.length == 0 or r >= perm.length or r >= cnt.length:
      return @panic "oob"
    let p0 = perm[0]
    let i: U32 = 0
    for ever:
      if i >= r:
        break
      perm[i] := perm[i + 1]
      i := self + 1
    perm[r] := p0
    cnt[r] := self - 1
    if cnt[r] > 0:
      break
    r := self + 1
  let sum: U32 = if done then 1000 else 0
  if cnt.length < perm.length:
    return #[]
  for i in 0 .. perm.length:
    sum := self + perm[i] * (i + 1) + cnt[i]
  return #[r, sum]
"###;
    let mut guest = guest(source);
    for n in [
        0, 1, 2, 3, 4, 5, 7, 8, 9, 11, 12, 13, 15, 16, 17, 31, 32, 65,
    ] {
        let len = n + 3;
        let expected = (0..len).fold(0u32, |acc, i| {
            acc.wrapping_mul(131)
                .wrapping_add(if i < n { i * 17 + 3 } else { 0 })
        });
        assert_eq!(
            guest.call("test_copy", words([n, len, len])).unwrap(),
            U32(expected),
            "length {n}"
        );
    }
    guest.call_expect_trap("test_copy", words([11, 10, 11]));
    guest.call_expect_trap("test_copy", words([11, 11, 10]));
    let expected_sum = 11 + 2 + 10 * 2 + 1 + 12 * 3 + 2 + 13 * 4 + 2 + 14 * 5 + 2;
    assert_eq!(
        as_words(guest.call("test_eq_bound", words([5, 1, 5])).unwrap()),
        [1, expected_sum]
    );
    guest.call_expect_trap("test_eq_bound", words([6, 4, 4]));
    guest.call_expect_trap("test_eq_bound", words([3, 4, 4]));
}

#[test]
fn sequence_front_and_snapshots() {
    let source = r###"
io test_seq_front (n: U32): #[U32] =>
  let s: ~[U32] = ~[]
  for i in 0 .. n:
    s := self.push_front (i * 3 + 7)
  // Take CoW snapshot before draining!
  let snap = s.copy
  let drain_sum: U32 = 0
  for k in 0 .. n:
    let (s2, v) = s.pop_front
    s := s2
    // Expected LIFO order: (n - 1 - k) * 3 + 7
    let exp = (n - 1 - k) * 3 + 7
    if v != exp:
      return #[999999, k, v, exp]
    drain_sum := self + v
  // Also test pushing onto a non-empty CoW snapshot!
  let snap2 = snap.copy
  for i in 0 .. 300:
    snap2 := self.push_front (100000 + i)
  let orig_first: U32 = if snap.length > 0 then snap[0] else 0
  let orig_last: U32 = do:
    let last = snap.length - 1
    if snap.length > 0 and last < snap.length:
      break snap[last]
    break 0
  return #[s.length, snap.length, snap2.length, orig_first, orig_last, drain_sum]
"###;
    let mut guest = guest(source);
    for n in [0, 1, 7, 255, 256, 257, 512, 1000, 5000] {
        let first = if n > 0 { (n - 1) * 3 + 7 } else { 0 };
        let last = if n > 0 { 7 } else { 0 };
        let sum = (0..n).map(|i| i * 3 + 7).sum();
        assert_eq!(
            as_words(guest.call("test_seq_front", U32(n)).unwrap()),
            [0, n, n + 300, first, last, sum],
            "length {n}"
        );
    }
}

#[test]
fn large_in_place_tail_extension() {
    let source = r###"
func push_worker (dst: own #[U32]) -> (count: U32): #[U32] =>
  for i in 0 .. count:
    dst := self.push (i ^ 0x55aa)
  return dst

io test_large_tail_extend (_: Unit): #[U32] =>
  // Initial 2,097,152 * 4B = 8 MiB block at arena_top -> grows 8 MiB -> 16 MiB in place!
  let a: #[U32] = Array.with_capacity 2097152
  a := push_worker self 2200000
  if a.length < 2200000:
    return #[]
  return #[a.length, a[0], a[2097151], a[2097152], a[2199999]]
"###;
    assert_eq!(
        as_words(guest(source).call("test_large_tail_extend", Unit).unwrap()),
        [
            2200000,
            0x55aa,
            2097151 ^ 0x55aa,
            2097152 ^ 0x55aa,
            2199999 ^ 0x55aa
        ]
    );
}

#[test]
fn specialized_worker_guards() {
    let source = r###"
data WideBox = $WideBox {
  a: U32, b: U32, c: U32, d: U32,
  e: U32, f: U32, g: U32, h: U32,
  i: U32, j: U32, k: U32, l: U32,
  m: U32, n: U32, o: U32, p: U32,
}

func make_wide (x: U32): WideBox =>
  return $WideBox {
    a: x, b: x + 1, c: x + 2, d: x + 3,
    e: x + 4, f: x + 5, g: x + 6, h: x + 7,
    i: x + 8, j: x + 9, k: x + 10, l: x + 11,
    m: x + 12, n: x + 13, o: x + 14, p: x + 15,
  }

// 1. Boxed tuple return (> 16 words) containing an own #[U32] mutated in a loop.
func commit_wide (idx: U32) -> (box: WideBox) -> (xs: own #[U32]): (WideBox, #[U32], Bool) =>
  if idx >= xs.length:
    return (box, xs, false)
  for k in 0 .. xs.length:
    if k == idx:
      xs[k] := xs[k] + 100
  return (make_wide (box.a + 1), xs, true)

// 2. Polymorphic small helper called from a looping helper over #[U32].
func valid_span (n: U32) -> xs => n <= xs.length

func check_spans (xs: #[U32]) -> (n: U32): U32 =>
  let acc: U32 = 0
  for i in 0 .. n:
    if valid_span (i + 1) xs and i < xs.length:
      acc := self + xs[i]
  return acc

// 3. Closure-specialized helper taking a #[U32] and a function argument.
func fold_with (f: U32 -> U32) -> (xs: #[U32]): U32 =>
  let acc: U32 = 0
  for i in 0 .. xs.length:
    acc := self + f xs[i]
  return acc

io test_worker_soundness (idx: U32): #[U32] =>
  let xs: #[U32] = #[10, 20, 30, 40]
  let (wb, xs2, ok) = commit_wide idx (make_wide 5) xs
  let span_sum = check_spans xs2 6
  let folded1 = fold_with (func v => v * 2) xs2
  let folded2 = fold_with (func v => v + 3) xs2
  if xs2.length < 3:
    return #[]
  return #[wb.a, wb.p, xs2[0], xs2[2], if ok then 1 else 0, span_sum, folded1, folded2]
"###;
    let mut guest = guest(source);
    assert_eq!(
        as_words(guest.call("test_worker_soundness", U32(2)).unwrap()),
        [6, 21, 10, 130, 1, 200, 400, 212]
    );
    assert_eq!(
        as_words(guest.call("test_worker_soundness", U32(9)).unwrap()),
        [5, 20, 10, 30, 0, 100, 200, 112]
    );
}

#[test]
fn constant_projection_and_cached_views() {
    let source = r###"
type BigCatalog is data = $BigCatalog {
  a: U32, b: U32, c: U32, d: U32, e: U32, f: U32, g: U32, h: U32,
  i: U32, j: U32, k: U32, l: U32, m: U32, n: U32, o: U32, p: U32,
  q: F32, r: Bool,
}
const catalog = $BigCatalog {
  a: 10, b: 20, c: 30, d: 40, e: 50, f: 60, g: 70, h: 80,
  i: 90, j: 100, k: 110, l: 120, m: 130, n: 140, o: 150, p: 160,
  q: -3.5, r: true,
}
const nested = { inner: catalog, tag: 777 }

// Impure sibling MUST NOT be folded away when projecting another field!
const trapping_record = { ok: 42, boom: (func (x: U32): U32 => @panic "must trap") 0 }

type ViewPair is data = $ViewPair {
  a: &[U32], b: &[U32], c: &[U32], d: &[U32],
}

func read_views (vp: ViewPair) -> (idx: U32): U32 =>
  let s: U32 = vp.a.at idx + vp.b.at idx + vp.a.at (idx + 1) + vp.b.at (idx + 1)
  // Update boxed struct in place (must invalidate CheckedFieldVal cache!)
  vp.a := vp.c
  return s + vp.a.at idx + vp.d.at idx

io test_const_and_views (idx: U32): #[U32] =>
  let c_sum = catalog.a + catalog.p + nested.inner.h + nested.tag + (if catalog.r then 1 else 0) + F32.to_u32 (abs catalog.q * 2.0)
  let x = #[10, 20, 30, 40, 50]
  let y = #[1, 2, 3, 4, 5]
  let z = #[100, 200, 300, 400, 500]
  let w = #[7, 8, 9, 10, 11]
  let vp = $ViewPair { a: &x[1..5], b: &y[0..4], c: &z[1..5], d: &w[0..4] }
  let v_sum = read_views vp idx
  // Exercise batched @storage.push across multiple growth boundaries.
  let out: #[U32] = #[]
  for rep in 0 .. 10:
    out := @storage.push self (rep * 10 + 1)
    out := @storage.push self (rep * 10 + 2)
    out := @storage.push self (rep * 10 + 3)
    out := @storage.push self (rep * 10 + 4)
    out := @storage.push self (rep * 10 + 5)
    out := @storage.push self (rep * 10 + 6)
    out := @storage.push self (rep * 10 + 7)
    out := @storage.push self (rep * 10 + 8)
  if out.length < 80:
    return #[]
  return #[c_sum, v_sum, out.length, out[0], out[15], out[79]]

io test_trapping_sibling (_: Unit): U32 =>
  return trapping_record.ok
"###;
    let mut guest = guest(source);
    assert_eq!(
        as_words(guest.call("test_const_and_views", U32(1)).unwrap()),
        [1035, 383, 80, 1, 18, 98]
    );
    guest.call_expect_trap("test_const_and_views", U32(3));
    guest.call_expect_trap("test_trapping_sibling", Unit);
}
