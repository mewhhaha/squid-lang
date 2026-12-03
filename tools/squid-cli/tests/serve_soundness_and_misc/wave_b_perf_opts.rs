use super::helpers::*;
use squid_cli::test_harness::BuildOptions;

#[test]
fn nan_elision_preserves_semantics_and_observable_canonical_bits() {
    let mut guest = wave_guest(
        r####"
io check_nan (z: U32): #[U32] =>
  let a: F32 = U32.to_f32 z
  let b: F32 = a / a
  let c: F32 = b * 2.0 + 1.0
  let eq_self: U32 = if c == c then 1 else 0
  let ne_self: U32 = if c != c then 1 else 0
  let lt_one: U32 = if c < 1.0 then 1 else 0
  let sat: U32 = c.to_i64.to_u32
  let d: F64 = U32.to_f64 z
  let e: F64 = d / d
  let d_eq: U32 = if e == e then 1 else 0
  let d_sat: U32 = e.to_i64.to_u32
  return #[eq_self, ne_self, lt_one, sat, d_eq, d_sat]
"####,
        &Default::default(),
    );
    assert_eq!(
        call(&mut guest, "check_nan", U32(0)),
        array([0, 1, 0, 0, 0, 0])
    );
    assert_eq!(
        call(&mut guest, "check_nan", U32(5)),
        array([1, 0, 0, 3, 1, 1])
    );
    let mut guest = wave_guest(
        r####"
io nan_bits (z: U32): #[U32] =>
  let a: F32 = U32.to_f32 z
  let q32: F32 = (0.0 - a) / a
  let b32: U32 = F32.to_bits q32
  let d: F64 = U32.to_f64 z
  let q64: F64 = (0.0f64 - d) / d
  let b64: U64 = F64.to_bits q64
  return #[b32, (b64 & 0xFFFFFFFFu64).to_u32, (b64 >> 32u64).to_u32]
"####,
        &Default::default(),
    );
    assert_eq!(
        call(&mut guest, "nan_bits", U32(0)),
        array([0x7fc00000, 0, 0x7ff80000])
    );
}

#[test]
fn packed_simd_workers_preserve_transforms_and_bounds_traps() {
    let mut guest = wave_guest(
        r####"
type Xf is data = $Xf { m0: F32, m1: F32, m2: F32, m3: F32, m4: F32, m5: F32, m6: F32, m7: F32, m8: F32, tx: F32, ty: F32, tz: F32 }
type Node is data = $Node { local: Xf, world: Xf, l: U32, r: U32 }

func ident (): Xf => $Xf { m0: 1.0, m1: 0.0, m2: 0.0, m3: 0.0, m4: 1.0, m5: 0.0, m6: 0.0, m7: 0.0, m8: 1.0, tx: 0.0, ty: 0.0, tz: 0.0 }

func compose (p: Xf) -> (l: Xf): Xf => $Xf {
  m0: p.m0 * l.m0 + p.m1 * l.m3 + p.m2 * l.m6,
  m1: p.m0 * l.m1 + p.m1 * l.m4 + p.m2 * l.m7,
  m2: p.m0 * l.m2 + p.m1 * l.m5 + p.m2 * l.m8,
  m3: p.m3 * l.m0 + p.m4 * l.m3 + p.m5 * l.m6,
  m4: p.m3 * l.m1 + p.m4 * l.m4 + p.m5 * l.m7,
  m5: p.m3 * l.m2 + p.m4 * l.m5 + p.m5 * l.m8,
  m6: p.m6 * l.m0 + p.m7 * l.m3 + p.m8 * l.m6,
  m7: p.m6 * l.m1 + p.m7 * l.m4 + p.m8 * l.m7,
  m8: p.m6 * l.m2 + p.m7 * l.m5 + p.m8 * l.m8,
  tx: p.m0 * l.tx + p.m1 * l.ty + p.m2 * l.tz + p.tx,
  ty: p.m3 * l.tx + p.m4 * l.ty + p.m5 * l.tz + p.ty,
  tz: p.m6 * l.tx + p.m7 * l.ty + p.m8 * l.tz + p.tz,
}

func update (pool: own #[Node]) -> (idx: U32) -> (parent: Xf): #[Node] =>
  if idx >= pool.length:
    return @panic "oob"
  let w = compose parent pool[idx].local
  pool[idx].world := w
  let lc = pool[idx].l
  let rc = pool[idx].r
  if lc != 0:
    pool := update self lc w
  if rc != 0:
    pool := update self rc w
  return pool

io run_scene (root: U32): I64 =>
  let id = ident ()
  let a = $Xf { m0: 0.0, m1: -1.0, m2: 0.0, m3: 1.0, m4: 0.0, m5: 0.0, m6: 0.0, m7: 0.0, m8: 1.0, tx: 2.0, ty: 3.0, tz: 4.0 }
  let b = $Xf { m0: 1.0, m1: 0.0, m2: 0.0, m3: 0.0, m4: 1.0, m5: 0.0, m6: 0.0, m7: 0.0, m8: 1.0, tx: 5.0, ty: 7.0, tz: 11.0 }
  let c = $Xf { m0: 1.0, m1: 0.0, m2: 0.0, m3: 0.0, m4: 1.0, m5: 0.0, m6: 0.0, m7: 0.0, m8: 1.0, tx: 13.0, ty: 17.0, tz: 19.0 }
  let pool: #[Node] = #[
    $Node { local: a, world: id, l: 1, r: 2 },
    $Node { local: b, world: id, l: 0, r: 0 },
    $Node { local: c, world: id, l: 0, r: 0 },
  ]
  pool := update self root id
  let sum: I64 = 0i64
  for i in 0 .. pool.length:
    let w = pool[i].world
    sum := self + (w.tx + w.ty + w.tz).to_i64
  return sum
"####,
        &Default::default(),
    );
    assert_eq!(call(&mut guest, "run_scene", U32(0)), AbiValue::I64(51));
    assert_unreachable(&mut guest, "run_scene", U32(9));
}

#[test]
fn masked_and_converging_loops_preserve_bounds_behavior() {
    let mut guest = wave_guest(
        r####"
const NONE: U32 = 0xFFFFFFFF
type Slot is data = $Slot { key: U32, val: U32 }

func home (k: U32) -> (mask: U32): U32 =>
  return ((k * 0x9E3779B1) ^ (k >> 16)) & mask

func find_slot (slots: #[Slot]) -> (mask: U32) -> (key: U32): U32 =>
  let i = home key mask
  for ever:
    if i >= slots.length:
      return @panic "oob"
    let $Slot { key: sk, val: sv } = slots[i]
    if sv == NONE or sk == key:
      break
    i := (self + 1) & mask
  return i

func map_remove (slots: own #[Slot]) -> (mask: U32) -> (at: U32): #[Slot] =>
  let i = at
  let j = i
  for ever:
    j := (self + 1) & mask
    if j >= slots.length:
      return @panic "oob"
    let s = slots[j]
    if s.val == NONE:
      break
    let h = home s.key mask
    if (i < j and (h <= i or h > j)) or (i > j and h <= i and h > j):
      if i >= slots.length:
        return @panic "oob"
      slots[i] := s
      i := j
  if i >= slots.length:
    return @panic "oob"
  slots[i] := $Slot { key: 0, val: NONE }
  return slots

io hash_test (nslots: U32): U32 =>
  let mask = nslots - 1
  let slots = @array.fill nslots ($Slot { key: 0, val: NONE })
  for k in 1 .. 10:
    let at = find_slot slots mask k
    if at >= slots.length:
      return @panic "oob"
    slots[at] := $Slot { key: k, val: k * 10 }
  for k in 1 .. 5:
    let at = find_slot slots mask k
    slots := map_remove self mask at
  let sum: U32 = 0
  for k in 1 .. 10:
    let at = find_slot slots mask k
    if at >= slots.length:
      return @panic "oob"
    if slots[at].val != NONE:
      sum := self + slots[at].val
  return sum

io rev_prefix (k: U32): #[U32] =>
  let a = @array.fill 6 0
  for i in 0 .. 6:
    a[i] := i + 1
  let lo: U32 = 0
  let hi = k
  for ever:
    if lo >= hi:
      break
    if hi >= a.length:
      return @panic "oob"
    let tmp = a[lo]
    a[lo] := a[hi]
    a[hi] := tmp
    lo := self + 1
    hi := self - 1
  return a

io rev_empty_high (lo_init: U32): U32 =>
  let a = @array.fill 4 0
  let lo = lo_init
  let hi: U32 = 10
  for ever:
    if lo >= hi:
      break
    if hi >= a.length:
      return @panic "oob"
    a[lo] := a[hi]
    lo := self + 1
    hi := self - 1
  return a[0]
"####,
        &Default::default(),
    );
    assert_eq!(word(&mut guest, "hash_test", 16), 350);
    assert_unreachable(&mut guest, "hash_test", U32(0));
    assert_eq!(
        call(&mut guest, "rev_prefix", U32(4)),
        array([5, 4, 3, 2, 1, 6])
    );
    assert_eq!(
        call(&mut guest, "rev_prefix", U32(0)),
        array([1, 2, 3, 4, 5, 6])
    );
    assert_unreachable(&mut guest, "rev_prefix", U32(6));
    assert_eq!(word(&mut guest, "rev_empty_high", 10), 0);
    assert_unreachable(&mut guest, "rev_empty_high", U32(0));
}

#[test]
fn small_fill_and_recursive_worker_inlining_preserves_values_and_ownership() {
    let mut guest = wave_guest(
        r####"
type Expr is data = $Num { v: U32 } | $Add { l: U32, r: U32 } | $Mul { l: U32, r: U32 }

func emit_uint (buf: own #[U8]) -> (v: U32): #[U8] =>
  if v == 0:
    return buf.push '0'
  let digits = @array.fill 10 0u8
  let n: U32 = 0
  let x = v
  for ever:
    if x == 0 or n >= digits.length:
      break
    digits[n] := (48 + (x % 10)).to_u8
    n := self + 1
    x := self / 10
  for ever:
    if n == 0:
      break
    n := self - 1
    if n < digits.length:
      buf := self.push digits[n]
  return buf

func gen_list (buf: own #[U8]) -> (d: U32) -> (seed: U32): #[U8] =>
  if d == 0:
    buf := emit_uint self seed
    return buf.push ' '
  buf := self.push '('
  buf := gen_list self (d - 1) (seed * 3 + 1)
  buf := gen_list self (d - 1) (seed * 3 + 2)
  buf := self.push ')'
  return buf

func build_ast (pool: own #[Expr]) -> (d: U32) -> (seed: U32): (#[Expr], U32) =>
  if d == 0:
    let idx = pool.length
    pool := self.push ($Num { v: seed })
    return (pool, idx)
  let (p1, l) = build_ast pool (d - 1) (seed + 1)
  let (p2, r) = build_ast p1 (d - 1) (seed + 2)
  let idx = p2.length
  let p3 = if (seed & 1) == 0 then p2.push ($Add { l, r }) else p2.push ($Mul { l, r })
  return (p3, idx)

func eval_ast (pool: #[Expr]) -> (idx: U32): U32 =>
  if idx >= pool.length:
    return 0
  return case pool[idx] of
    $Num { v } => v
    $Add { l, r } => eval_ast pool l + eval_ast pool r
    $Mul { l, r } => eval_ast pool l * eval_ast pool r

io test_gen (d: U32): #[U8] =>
  let buf: #[U8] = Array.with_capacity 32
  for i in 0 .. 2:
    buf := gen_list self d (i + 1)
  return buf

io test_ast (d: U32): U32 =>
  let pool: #[Expr] = Array.with_capacity 16
  let (p, root) = build_ast pool d 2
  return eval_ast p root
"####,
        &Default::default(),
    );
    assert_eq!(
        guest.call_string("test_gen", U32(1)).unwrap(),
        "(4 5 )(7 8 )"
    );
    assert_eq!(word(&mut guest, "test_ast", 2), 31);
    let rejected = project_build(
        [(
            "main.sq",
            r####"
const FROZEN: #[U8] = b"x"
func gen_list (buf: own #[U8]) -> (d: U32): #[U8] =>
  if d == 0:
    return buf.push '!'
  buf := gen_list self (d - 1)
  return buf
io test_frozen (d: U32): #[U8] =>
  return gen_list FROZEN d
"####,
        )],
        &BuildOptions::default(),
    );
    assert!(
        !rejected.ok,
        "passing a static array to an own worker parameter must fail"
    );
}
