use super::helpers::*;
use squid_cli::test_harness::BuildOptions;
use squid_cli::test_harness::std_root;

#[test]
fn boxed_lambda_inlining_and_last_use_fbip_preserve_aliases() {
    let mut guest = wave_guest(
        r####"
type WideState is data = $WideState {
  f0: U32, f1: U32, f2: U32, f3: U32,
  f4: U32, f5: U32, f6: U32, f7: U32,
  f8: U32, f9: U32, f10: U32, f11: U32,
  f12: U32, f13: U32, f14: U32, f15: U32,
  f16: U32, f17: U32,
}

func fold_steps (n: U32) -> (init: WideState) -> (step: WideState -> U32 -> WideState): WideState =>
  let cur = init
  for i in 0 .. n:
    cur := step cur i
  return cur

func mk_state (v: U32): WideState => $WideState {
  f0: v, f1: 1, f2: 2, f3: 3,
  f4: 4, f5: 5, f6: 6, f7: 7,
  f8: 8, f9: 9, f10: 10, f11: 11,
  f12: 12, f13: 13, f14: 14, f15: 15,
  f16: 16, f17: 17,
}

io test_fbip_fold (n: U32): #[U32] =>
  let s0 = mk_state 10
  // Keep s0 aliased to ensure initial block is NOT clobbered.
  let s1 = fold_steps n s0 (func (acc: WideState) -> (i: U32): WideState =>
    let next = acc
    let prev = next.f0
    let k = next.f17
    next.f0 := prev + i + k
    next.f1 := self + 1
    return next)
  // Second chain without aliasing s1 after this point.
  let s2 = s1
  let s3 = fold_steps n s2 (func (acc: WideState) -> (i: U32): WideState =>
    let next = acc
    let prev = next.f2
    next.f2 := prev + i
    return next)
  return #[s0.f0, s1.f0, s1.f1, s2.f2, s3.f2]
"####,
        &Default::default(),
    );
    assert_eq!(
        call(&mut guest, "test_fbip_fold", U32(5000)),
        array([10, 12582510, 5001, 2, 12497502])
    );
    assert!(memory_bytes(&guest) < 2 * 1024 * 1024);
}

#[test]
fn known_closure_specialization_preserves_captures_and_policy_records() {
    let mut guest = wave_guest(
        r####"
type Policy = {
  accept: U32 -> Bool,
  score: U32 -> U32 -> U32,
}

func accept_all (_: U32): Bool => true

func make_accept_all (): U32 -> Bool => accept_all

// Large enough not to inline into callers, exercising named ClosureSpec specialization.
func run_policy (n: U32) -> (pol: Policy) -> (bias: U32): U32 =>
  let acc: U32 = 0
  let kept: U32 = 0
  for i in 0 .. n:
    if pol.accept i:
      kept := self + 1
      let v = pol.score i bias
      acc := self + v
    else:
      acc := self + 1
  if kept > 0:
    return acc + kept
  return acc

func tail_loop (n: U32) -> (acc: U32) -> (f: U32 -> U32): U32 =>
  if n == 0:
    return acc
  return tail_loop (n - 1) (acc + f n) f

io test_specialize (n: U32): #[U32] =>
  let k: U32 = 3
  let p1: Policy = {
    accept: make_accept_all (),
    score: func (x: U32) -> (b: U32): U32 => x * k + b,
  }
  let p2: Policy = {
    accept: func (x: U32): Bool => (x & 1) == 0,
    score: func (x: U32) -> (b: U32): U32 => x + b * 2,
  }
  let r1 = run_policy n p1 5
  let r2 = run_policy n p2 7
  let r3 = tail_loop n 0 (func (x: U32): U32 => x + k)
  return #[r1, r2, r3]
"####,
        &Default::default(),
    );
    assert_eq!(
        call(&mut guest, "test_specialize", U32(100)),
        array([15450, 3250, 5350])
    );
}

#[test]
fn packed_fields_in_arrays_boxes_copies_and_persistent_state() {
    let mut guest = wave_guest(
        r####"
type Kind is data = $A | $B | $C | $D
type PackedRec = { flag1: Bool, id: U32, kind: Kind, flag2: Bool, byte: U8, score: F32 }
type SmallSum is data = $Empty | $Pair (U8, Bool) | $Triple (Kind, Bool, U8)
type MixedSum is data = $Zero | $Small (Bool, U8) | $Wide { x: U32, active: Bool, y: U32 }
type BoxedPacked = {
  flag1: Bool,
  a0: U32, a1: U32, a2: U32, a3: U32,
  kind: Kind,
  a4: U32, a5: U32, a6: U32, a7: U32,
  byte: U8,
  a8: U32, a9: U32, a10: U32, a11: U32,
  small: SmallSum,
  a12: U32, a13: U32, a14: U32, a15: U32,
  flag2: Bool,
  mixed: MixedSum,
}
type ProcRec = { flag1: Bool, id: U32, kind: Kind, flag2: Bool, score: F32 }
type ProcSum is data = $PEmpty | $PPair (Kind, Bool) | $PTriple (Kind, Bool, Kind)
type ProcState is data = $ProcState {
  flag: Bool,
  kind: Kind,
  recs: #[ProcRec],
  sums: #[ProcSum],
}

func kind_val (k: Kind): U32 =>
  case k of
    $A => 1
    $B => 2
    $C => 3
    $D => 4

func mk_kind (i: U32): Kind =>
  case i & 3 of
    0 => $A
    1 => $B
    2 => $C
    _ => $D

func p_init (seed: U32): ProcState =>
  let recs: #[ProcRec] = #[]
  let sums: #[ProcSum] = #[]
  recs := @storage.push self { flag1: true, id: seed, kind: $B, flag2: false, score: 1.5 }
  sums := @storage.push self ($PPair ($C, true))
  return $ProcState { flag: true, kind: $C, recs, sums }

func p_step (st: own ProcState) -> (cmd: U32): (ProcState, #[U32]) =>
  let spec = fork st:
    st.recs := @storage.push self { flag1: false, id: 999, kind: $D, flag2: true, score: 0.0 }
    return st.recs.length
  st.recs := @storage.push self { flag1: (cmd & 1) == 0, id: cmd, kind: mk_kind cmd, flag2: true, score: U32.to_f32 cmd }
  st.sums := @storage.push self ($PTriple (mk_kind cmd, (cmd & 1) == 0, $B))
  let acc: U32 = 0
  for r in st.recs:
    acc := self + r.id + kind_val r.kind + (if r.flag1 then 10 else 0) + (if r.flag2 then 20 else 0)
  for s in st.sums:
    acc := self + (case s of
      $PEmpty => 1
      $PPair (k, fl) => kind_val k + (if fl then 3 else 0)
      $PTriple (k1, fl, k2) => kind_val k1 + kind_val k2 + (if fl then 5 else 0))
  let rlen = st.recs.length
  return (st, #[spec, rlen, acc])

#process const pack_proc: Process [U32, U32, #[U32]] = { init: p_init, step: p_step }

io test_packing (n: U32): #[U32] =>
  let kinds: #[Kind] = @array.fill n $B
  if kinds.length < n:
    return #[]
  for i in 0 .. n:
    kinds[i] := mk_kind i
  let mbools: #[Maybe Bool] = #[]
  let recs: #[PackedRec] = #[]
  let ssums: #[SmallSum] = #[]
  let msums: #[MixedSum] = #[]
  for i in 0 .. n:
    mbools := @storage.push self (case @u32.rem i 3 of
      0 => $Nothing
      1 => $Some false
      _ => $Some true)
    recs := @storage.push self { flag1: (i & 1) == 0, id: i * 3, kind: kinds[i], flag2: @u32.rem i 3 == 0, byte: U32.to_u8 (i & 255), score: U32.to_f32 i * 0.5 }
    ssums := @storage.push self (case @u32.rem i 3 of
      0 => $Empty
      1 => $Pair (U32.to_u8 (i & 255), (i & 1) == 0)
      _ => $Triple (kinds[i], @u32.rem i 5 == 0, U32.to_u8 ((i * 7) & 255)))
    msums := @storage.push self (case @u32.rem i 3 of
      0 => $Zero
      1 => $Small ((i & 1) == 0, U32.to_u8 (i & 255))
      _ => $Wide { x: i, active: (i & 3) == 0, y: i + 10 })

  let ksum: U32 = 0
  for k in kinds:
    ksum := self + kind_val k
  let mbsum: U32 = 0
  for mb in mbools:
    mbsum := self + (case mb of
      $Nothing => 1
      $Some false => 2
      $Some true => 5)
  let rsum: U32 = 0
  for r in recs:
    rsum := self + r.id + kind_val r.kind + U8.to_u32 r.byte + (if r.flag1 then 7 else 0) + (if r.flag2 then 11 else 0) + F32.to_u32 (r.score * 2.0)
  let ssum: U32 = 0
  for s in ssums:
    ssum := self + (case s of
      $Empty => 1
      $Pair (b, fl) => U8.to_u32 b + (if fl then 3 else 0)
      $Triple (k, fl, b) => U8.to_u32 b + (if fl then 13 else 0) + kind_val k)
  let msum: U32 = 0
  for m in msums:
    msum := self + (case m of
      $Zero => 1
      $Small (fl, b) => U8.to_u32 b + (if fl then 5 else 0)
      $Wide { x, active, y } => x + y + (if active then 17 else 0))

  if ssums.length < 3 or msums.length < 3:
    return #[]
  let bp: BoxedPacked = {
    flag1: true, a0: 1, a1: 2, a2: 3, a3: 4, kind: $C,
    a4: 5, a5: 6, a6: 7, a7: 8, byte: U32.to_u8 42,
    a8: 9, a9: 10, a10: 11, a11: 12, small: ssums[2],
    a12: 13, a13: 14, a14: 15, a15: 16, flag2: false,
    mixed: msums[2],
  }
  let bp2 = bp
  bp2.flag1 := false
  bp2.kind := $D
  bp2.byte := U32.to_u8 99
  bp2.flag2 := true
  let recs_cp = @storage.copy recs
  if recs_cp.length < 6 or recs.length < 6:
    return #[]
  let check_bp: U32 = if not bp2.flag1 and bp2.flag2 and kind_val bp2.kind == 4 and U8.to_u32 bp2.byte == 99 and bp.flag1 and kind_val bp.kind == 3 and recs_cp[5].id == recs[5].id then 1 else 0
  return #[ksum, mbsum, rsum, ssum, msum, check_bp]
"####,
        &Default::default(),
    );
    assert_eq!(
        call(&mut guest, "test_packing", U32(10000)),
        array([25000, 26665, 201349754, 874291, 33813510, 1])
    );
    assert_eq!(call(&mut guest, "squid:proc_init:pack_proc", U32(5)), Unit);
    for (command, expected) in [(4, [2, 2, 66]), (3, [3, 3, 99])] {
        assert_eq!(
            call(&mut guest, "squid:proc_step:pack_proc", U32(command)),
            array(expected)
        );
    }
}

#[test]
fn outlined_variants_nullable_niches_and_process_persistence() {
    let mut guest = wave_guest(
        r####"
type TerrainLike is data = $TerrainLike {
  cols: U32,
  rows: U32,
  cell: F32,
  ox: F32, oy: F32, oz: F32,
  min_h: F32, max_h: F32,
  heights: #[F32],
}
type MeshLike is data = $MeshLike {
  ox: F32, oy: F32, oz: F32,
  sx: F32, sy: F32, sz: F32,
  verts: #[F32],
  tris: #[U32],
}
type ShapeKind is data =
  | $Box
  | $Sphere
  | $Capsule
  | $Brush
  | $Heightfield TerrainLike
  | $Mesh MeshLike

type Collider is data = $Collider {
  shape: ShapeKind,
  sx: F32, sy: F32, sz: F32,
  radius: F32,
  height: F32,
  ox: F32, oy: F32, oz: F32,
  friction: F32,
  restitution: F32,
  layer: U32,
  mask: U32,
  trigger: Bool,
}

type BigBoxed is data = $BigBoxed {
  a0: U32, a1: U32, a2: U32, a3: U32,
  a4: U32, a5: U32, a6: U32, a7: U32,
  a8: U32, a9: U32, a10: U32, a11: U32,
  a12: U32, a13: U32, a14: U32, a15: U32,
  a16: U32,
  items: #[U32],
}

type MixedProc is data =
  | $PSmall U32
  | $PPacked (Bool, Bool)
  | $PBig BigBoxed
  | $PMed TerrainLike

type MixedWide is data =
  | $TagSmall U64
  | $TagPacked (Bool, U8)
  | $TagBig BigBoxed
  | $TagMed TerrainLike

type Source is data = $Source {
  id: U32,
  px: F32, py: F32, pz: F32,
  collider: Maybe Collider,
}

type OutlineProcState is data = $OutlineProcState {
  active: Maybe Collider,
  kinds: #[ShapeKind],
  mixed: #[MixedProc],
}

const STATIC_SHAPE: ShapeKind = $Heightfield ($TerrainLike {
  cols: 3, rows: 2, cell: 1.0,
  ox: 0.0, oy: 0.0, oz: 0.0,
  min_h: 0.0, max_h: 4.0,
  heights: #[7.0, 9.0],
})

const STATIC_MAYBE: Maybe Collider = $Some ($Collider {
  shape: STATIC_SHAPE,
  sx: 2.0, sy: 2.0, sz: 2.0,
  radius: 1.0, height: 1.0,
  ox: 0.0, oy: 0.0, oz: 0.0,
  friction: 0.5, restitution: 0.0,
  layer: 4, mask: 255,
  trigger: true,
})

func mk_box_col (i: U32): Collider =>
  $Collider {
    shape: $Box,
    sx: U32.to_f32 i, sy: 2.0, sz: 3.0,
    radius: 0.5, height: 1.0,
    ox: 0.0, oy: 0.0, oz: 0.0,
    friction: 0.5, restitution: 0.1,
    layer: 1, mask: 255,
    trigger: (i & 1) == 0,
  }

func mk_terrain_col (i: U32): Collider =>
  let h: #[F32] = #[U32.to_f32 i, U32.to_f32 (i + 1)]
  return $Collider {
    shape: $Heightfield ($TerrainLike {
      cols: 2, rows: 1, cell: 1.0,
      ox: 0.0, oy: 0.0, oz: 0.0,
      min_h: 0.0, max_h: 10.0,
      heights: h,
    }),
    sx: 1.0, sy: 1.0, sz: 1.0,
    radius: 0.0, height: 0.0,
    ox: 0.0, oy: 0.0, oz: 0.0,
    friction: 0.8, restitution: 0.0,
    layer: 2, mask: 255,
    trigger: false,
  }

func mk_big (v: U32): BigBoxed =>
  $BigBoxed {
    a0: v, a1: v + 1, a2: v + 2, a3: v + 3,
    a4: v + 4, a5: v + 5, a6: v + 6, a7: v + 7,
    a8: v + 8, a9: v + 9, a10: v + 10, a11: v + 11,
    a12: v + 12, a13: v + 13, a14: v + 14, a15: v + 15,
    a16: v + 16,
    items: #[v, v * 2],
  }

func mk_static_like (): ShapeKind =>
  $Heightfield ($TerrainLike {
    cols: 3, rows: 2, cell: 1.0,
    ox: 0.0, oy: 0.0, oz: 0.0,
    min_h: 0.0, max_h: 4.0,
    heights: #[7.0, 9.0],
  })

func op_init (seed: U32): OutlineProcState =>
  let kinds: #[ShapeKind] = #[$Box, mk_static_like ()]
  let mixed: #[MixedProc] = #[$PSmall seed, $PBig (mk_big seed)]
  let active: Maybe Collider = if seed == 0 then $Nothing else $Some (mk_terrain_col seed)
  return $OutlineProcState { active, kinds, mixed }

func col_score (mc: Maybe Collider): U32 =>
  case mc of
    $Nothing => 1
    $Some c =>
      c.layer + (if c.trigger then 10 else 0) + F32.to_u32 c.sx + (case c.shape of
        $Box => 2
        $Heightfield t => t.cols + F32.to_u32 (t.heights.at 1)
        _ => 0)

func op_step (st: own OutlineProcState) -> (cmd: U32): (OutlineProcState, #[U32]) =>
  let spec = fork st:
    st.kinds := @storage.push self $Sphere
    return st.kinds.length
  let next_active: Maybe Collider = if cmd == 0 then $Nothing else $Some (mk_terrain_col cmd)
  st.active := next_active
  st.kinds := @storage.push self (if (cmd & 1) == 0 then $Box else mk_static_like ())
  st.mixed := @storage.push self ($PPacked ((cmd & 1) == 0, cmd > 2))
  let ksum: U32 = 0
  for k in st.kinds:
    ksum := self + (case k of
      $Box => 1
      $Sphere => 2
      $Heightfield t => t.cols + F32.to_u32 (t.heights.at 0)
      _ => 0)
  let msum: U32 = 0
  for m in st.mixed:
    msum := self + (case m of
      $PSmall u => u
      $PPacked (f1, f2) => (if f1 then 7 else 0) + (if f2 then 3 else 0)
      $PBig bb => bb.a0 + bb.a16 + bb.items.at 1
      $PMed t => t.cols)
  let cur_score = col_score st.active
  return (st, #[spec, cur_score, ksum, msum])

#process const outline_proc: Process [U32, U32, #[U32]] = { init: op_init, step: op_step }

io test_static_and_outline (n: U32): #[U32] =>
  let kinds: #[ShapeKind] = #[]
  let sources: #[Source] = #[]
  for i in 0 .. n:
    let k: ShapeKind = case @u32.rem i 5 of
      0 => $Box
      1 => $Sphere
      2 => $Capsule
      3 => $Brush
      _ => mk_static_like ()
    kinds := @storage.push self k
    let mc: Maybe Collider = if @u32.rem i 4 == 0 then $Nothing else $Some (mk_box_col i)
    sources := @storage.push self ($Source { id: i, px: U32.to_f32 i, py: 0.0, pz: 0.0, collider: mc })
  let ksum: U32 = 0
  for i in 0 .. kinds.length:
    ksum := self + (case kinds[i] of
      $Box => 1
      $Sphere => 2
      $Capsule => 3
      $Brush => 4
      $Heightfield t => t.cols + F32.to_u32 (t.heights.at 0)
      $Mesh m => m.tris.at 0)
  let ssum: U32 = 0
  for i in 0 .. sources.length:
    ssum := self + col_score sources[i].collider
  let static_score = col_score STATIC_MAYBE
  return #[ksum, ssum, static_score]
"####,
        &Default::default(),
    );
    let AbiValue::Array(values) = call(&mut guest, "test_static_and_outline", U32(2000)) else {
        panic!("expected array");
    };
    assert_eq!(values[0], U32(8000));
    assert_eq!(values[2], U32(28));
    assert!(memory_bytes(&guest) < 1024 * 1024);

    assert_eq!(
        call(&mut guest, "squid:proc_init:outline_proc", U32(5)),
        Unit
    );
    for (command, expected) in [
        (3, [3, 9, 21, 44]),
        (0, [4, 1, 22, 51]),
        (6, [5, 12, 23, 61]),
    ] {
        assert_eq!(
            call(&mut guest, "squid:proc_step:outline_proc", U32(command)),
            array(expected)
        );
    }
}

#[test]
fn ranges_preserve_ordered_matches_short_circuit_reads_and_nonzero_starts() {
    let mut guest = wave_guest(
        r####"
type Node is data = $Leaf U32 | $Pair { left: U32, right: U32 }

func walk (nodes: #[Node]) -> (idx: U32): U32 =>
  if idx >= nodes.length:
    return 0
  return case nodes[idx] of
    $Leaf n if n == 7 => 100
    $Leaf n => n
    $Pair { left, right } => walk nodes left + walk nodes right

io walk_tree (): U32 =>
  let nodes: #[Node] = #[$Leaf 7, $Leaf 2, $Pair { left: 0, right: 1 }]
  return walk nodes 2

func equal_span (bytes: #[U8]) -> (a: U32) -> (b: U32) -> (n: U32): Bool =>
  if a <= bytes.length and n <= bytes.length - a and b <= bytes.length and n <= bytes.length - b:
    for i in 0 .. n:
      if bytes[a + i] != bytes[b + i]:
        return false
    return true
  for i in 0 .. n:
    if bytes.at (a + i) != bytes.at (b + i):
      return false
  return true

io compare (args: #[U32]): U32 =>
  if args.length < 3:
    return 0
  let a = args[0]
  let b = args[1]
  let n = args[2]
  let bytes: #[U8] = #[1u8,2u8,1u8,2u8,1u8,2u8,1u8,2u8,1u8,2u8,1u8,2u8]
  return if equal_span bytes a b n then 1 else 0

io append_until (args: #[U32]): #[U32] =>
  if args.length < 3:
    return #[]
  let rows: #[U32] = Array.with_capacity args[0]
  rows := self.push 123
  for i in 0 .. args[1]:
    rows := self.push (i + 9)
    if i == args[2]:
      break
  return rows

io switch_owner (n: U32): #[U32] =>
  let rows: #[U32] = Array.with_capacity n
  for i in 0 .. n:
    if i == 3:
      rows := #[88]
    rows := self.push i
  return rows

io residues (args: #[U32]): U32 =>
  if args.length < 2:
    return 0
  let start = args[0]
  let end = args[1]
  let acc: U32 = 0
  for i in start .. end:
    acc := self * 3 + i % 7
  return acc
"####,
        &Default::default(),
    );
    assert_eq!(call(&mut guest, "walk_tree", Unit), U32(102));
    for n in 1..=10 {
        assert_eq!(call(&mut guest, "compare", array([0, 2, n])), U32(1));
        assert_eq!(call(&mut guest, "compare", array([0, 1, n])), U32(0));
    }
    assert_eq!(call(&mut guest, "compare", array([99, 100, 0])), U32(1));
    assert_eq!(call(&mut guest, "compare", array([0, 11, 4])), U32(0));
    guest.call_expect_trap("compare", array([0, 10, 4]));
    for capacity in [0, 2, 16] {
        for (n, stop) in [(0_u32, 3), (8, 2), (8, 30)] {
            let expected = array(std::iter::once(123).chain(9..9 + n.min(stop + 1)));
            assert_eq!(
                call(&mut guest, "append_until", array([capacity, n, stop])),
                expected
            );
        }
    }
    assert_eq!(
        call(&mut guest, "switch_owner", U32(7)),
        array([88, 3, 4, 5, 6])
    );
    for (start, end) in [(0, 0), (8, 29), (100, 50), (4294967280, u32::MAX)] {
        let expected = (start..end).fold(0_u32, |acc, i| acc.wrapping_mul(3).wrapping_add(i % 7));
        assert_eq!(
            call(&mut guest, "residues", array([start, end])),
            U32(expected)
        );
    }
}

#[test]
fn wide_spans_use_the_prelude_byte_comparison() {
    let prelude = std_root().join("prelude.sq");
    let ordinary = std::fs::read_to_string(&prelude).unwrap();
    let changed = ordinary.replace("const U8.ne = @u8.ne", "const U8.ne = @u8.eq");
    assert_ne!(ordinary, changed);
    let source = r####"
func compare (buf: #[U8]) -> (a: U32) -> (b: U32) -> (n: U32): U32 =>
  if a > buf.length or n > buf.length - a or b > buf.length or n > buf.length - b:
    return 0
  for i in 0 .. n:
    if @type.call "ne" buf[a + i] buf[b + i]:
      return 0
  return 1

io same (buf: #[U8]): U32 => return compare buf 0 0 buf.length
"####;
    let (_project, mut retained) = new_session(source, BuildOptions::default());
    retained.update(prelude, changed);
    let built = update(&mut retained, source);
    let mut guest = validated_guest(&built);
    assert_eq!(
        call(&mut guest, "same", AbiValue::Bytes(vec![0; 16])),
        U32(0)
    );
    assert_eq!(call(&mut guest, "same", AbiValue::Bytes(vec![])), U32(1));
}

#[test]
fn recursive_record_leaf_returns_preserve_child_arguments_and_traps() {
    let mut guest = wave_guest(
        r####"
type Row is data = $Row { value: U32, left: U32, right: U32 }
const LEAF: U32 = 0xffffffff
func total (rows: #[Row]) -> (index: U32) -> (weight: U32): U32 =>
  if index >= rows.length:
    return @panic "oob"
  let row = rows[index]
  let score = row.value * weight
  if row.left == LEAF:
    return score
  return score + total rows row.left (weight + 1) + total rows row.right (weight + 2)

io visit (input: U32): U32 =>
  let root = input >> 8
  let left = input & 255
  let rows = #[$Row {value: 3, left: LEAF, right: LEAF}, $Row {value: 5, left: LEAF, right: LEAF}, $Row {value: 7, left: 0, right: 1}, $Row {value: 11, left, right: 0}]
  return total rows root 1
"####,
        &Default::default(),
    );
    for (root, left, expected) in [(0, 99, 3), (3, 1, 30), (3, 2, 63)] {
        assert_eq!(word(&mut guest, "visit", (root << 8) | left), expected);
    }
    guest.call_expect_trap("visit", U32((3 << 8) | 99));
}
