use super::helpers::{lanes, memory_bytes, reject, run};

#[test]
fn packed_syntax_and_operations() {
    let mut guest = run(r###"
func (%%) (a: U32) -> (b: U32): U32 => a * 10 + b

func sum_packed (xs: %[U32]): U32 =>
  let acc: U32 = 0
  for x in xs:
    acc := self + x
  return acc

func push_and_sum (xs: own %[U32]) -> (extra: U32): U32 =>
  let out = xs.push extra
  return sum_packed out

io test_syntax_and_ops (): #[U32] =>
  let empty: %[U32] = %[]
  let tight=%[1,2,3]
  let bytes: %[U8] = %[10, 20, 30]
  let bsum: U32 = 0
  for b in bytes:
    bsum := self + b.to_u32
  let arr = #[2, 4, 6, 8]
  let comp1 = %[y | x <- arr, x > 2, let y = x * 3]
  let comp2 = %[x + 1 | x <- tight]
  let comp3 = %[i * i | i <- #[0, 1, 2, 3, 4]]
  let sp1 = %[100, ...tight, 200]
  let sp2 = %[5, ...arr, 6]
  let rem1 = 17 % 5
  let rem2 = (%) 17 5
  let custom = 4 %% 2
  let app1 = sum_packed %[10, 20, 30]
  let app2 = push_and_sum %[1, 2] 9
  let empty_flag = if empty.is_empty then 1 else 0
  let tight_flag = if tight.is_empty then 1 else 0
  return #[
    empty.length,
    empty_flag,
    tight_flag,
    bsum,
    sum_packed comp1,
    sum_packed comp2,
    sum_packed comp3,
    sum_packed sp1,
    sum_packed sp2,
    rem1,
    rem2,
    custom,
    app1,
    app2,
  ]
"###);
    assert_eq!(
        lanes(&mut guest, "test_syntax_and_ops", ()),
        [0, 1, 0, 60, 54, 9, 30, 306, 31, 2, 2, 42, 60, 12]
    );
}

#[test]
fn flat_scalars_enums_and_nominals() {
    let mut guest = run(r###"
type Color is data = $Red | $Green | $Blue
type Chain is data = $End | $Link { v: U32, next: Chain }

func chain_sum (c: Chain): U32 =>
  let cur = c
  let acc: U32 = 0
  for ever:
    case cur of
      $End =>
        break
      $Link { v, next } =>
        acc := self + v
        cur := next
  return acc

io test_flat_ops (): #[U32] =>
  let u: %[U32] = Packed.with_capacity 4
  u := self.push 10
  u := self.push 20
  u := self.reserve 16
  let extra_p = %[30, 40]
  u := self.extend extra_p
  let arr = #[50, 60, 70]
  u := self.extend_array arr
  u := self.extend_view (&arr[1..3])
  // u = [10, 20, 30, 40, 50, 60, 70, 60, 70] -> sum = 410, len = 9
  let snap = u.copy
  let (u2, pval) = u.pop
  u := u2
  // snap still has 9 items; u has 8 items
  let joined = Packed.concat snap %[1, 2]
  let as_arr = joined.to_array
  let round = as_arr.to_packed
  let back = Array.from_packed round
  let dst_arr: #[U32] = #[9]
  dst_arr := self.extend_packed %[8, 7]

  // Packed Bool & U64 & F64 & Color & recursive Chain
  let flags: %[Bool] = %[true, false, true, true]
  let tcount: U32 = 0
  for f in flags:
    if f:
      tcount := self + 1
  let wide: %[U64] = %[100u64, 200u64, 300u64]
  let wsum: U64 = 0u64
  for w in wide:
    wsum := self + w
  let cols: %[Color] = %[$Red, $Green, $Blue, $Green]
  let cscore: U32 = 0
  for col in cols:
    case col of
      $Red =>
        cscore := self + 1
      $Green =>
        cscore := self + 10
      $Blue =>
        cscore := self + 100
  let c1 = $Link { v: 3, next: $Link { v: 4, next: $End } }
  let c2 = $Link { v: 10, next: $End }
  let chains: %[Chain] = %[c1, $End, c2]
  let chsum: U32 = 0
  for ch in chains:
    chsum := self + chain_sum ch

  let sum_back: U32 = 0
  for x in back:
    sum_back := self + x
  if dst_arr.length < 3:
    return #[]
  return #[
    u.length,
    snap.length,
    pval,
    joined.length,
    back.length,
    sum_back,
    dst_arr[0] + dst_arr[1] + dst_arr[2],
    tcount,
    wsum.to_u32,
    cscore,
    chsum,
  ]
"###);
    assert_eq!(
        lanes(&mut guest, "test_flat_ops", ()),
        [8, 9, 70, 11, 11, 413, 24, 3, 600, 121, 17]
    );
}

#[test]
fn split_stream_sums_and_selective_cases() {
    let mut guest = run(r###"
type Event is data =
  | $Tick
  | $Delta I32
  | $Spawn { id: U32, x: F32, y: F32, vx: F32, vy: F32, hp: U32, kind: U8 }
  | $Tag U8
  | $Reset

type BigBox is data = $BigBox { a: U32, b: U32, c: U32, d: U32, e: U32, f: U32 }

type Skewed is data =
  | $Small U32
  | $Huge { a: U32, b: U32, c: U32, d: U32, e: U32, f: U32, g: U32, h: U32, i: U32, j: U32 }

func score_event (ev: Event): U32 => case ev of
  $Tick => 1
  $Delta d => if d < 0i32 then 0 else d.to_u32
  $Spawn { id, hp, kind } => id + hp + kind.to_u32
  $Tag b => b.to_u32
  $Reset => 1000

func make_events (): %[Event] =>
  let evs: %[Event] = Packed.with_capacity 4
  evs := self.push $Tick
  evs := self.push ($Delta 15i32)
  evs := self.push ($Spawn { id: 7, x: 1.0, y: 2.0, vx: 3.0, vy: 4.0, hp: 50, kind: 3u8 })
  evs := self.push ($Tag 9u8)
  evs := self.push $Tick
  evs := self.push $Reset
  evs := self.push ($Delta (-5i32))
  return evs

io test_split_sum (): #[U32] =>
  let evs = make_events ()
  // 1. Fused tag-only scan (zero payload loads!)
  let ticks: U32 = 0
  let resets: U32 = 0
  for ev in evs:
    case ev of
      $Tick =>
        ticks := self + 1
      $Reset =>
        resets := self + 1
      _ =>
        ()

  // 2. Fused selective-variant scan (loads only $Delta and $Tag, skips $Spawn!)
  let delta_sum: I32 = 0i32
  let tag_sum: U32 = 0
  for ev in evs:
    case ev of
      $Delta d =>
        delta_sum := self + d
      $Tag b =>
        tag_sum := self + b.to_u32
      _ =>
        ()

  // 3. Fused full 5-variant case (tests caseLevel binary chain & rebinds)
  let full_score: U32 = 0
  let spawn_hp: U32 = 0
  for ev in evs:
    case ev of
      $Tick =>
        full_score := self + 1
      $Delta d =>
        if d > 0i32:
          full_score := self + d.to_u32
      $Spawn { id, hp, kind } =>
        full_score := self + id + hp + kind.to_u32
        spawn_hp := self + hp
      $Tag b =>
        full_score := self + b.to_u32
      $Reset =>
        full_score := self + 1000

  // 4. General materialization path (passes ev whole to helper)
  let general_score: U32 = 0
  for ev in evs:
    general_score := self + score_event ev

  // 5. Fused loop with continue & break (stops at $Reset)
  let before_reset: U32 = 0
  for ev in evs:
    case ev of
      $Reset =>
        break
      $Tick =>
        before_reset := self + 1
        continue
      $Delta d =>
        if d > 0i32:
          before_reset := self + d.to_u32
      _ =>
        ()

  // 6. Copy isolation, extend (packed-to-packed bulk copy), pop in lockstep, to_array/from_array
  let copy1 = evs.copy
  let extended = evs.extend copy1
  let (after_pop1, p1) = extended.pop
  let (after_pop2, p2) = after_pop1.pop
  let pop1_score = score_event p1
  let pop2_score = score_event p2

  let arr = copy1.to_array
  let rebuilt = Packed.from_array arr
  let rebuilt_score: U32 = 0
  for ev in rebuilt:
    rebuilt_score := self + score_event ev

  // 7. Wave C 2-variant nullable-pointer niche: %[Maybe BigBox]
  let boxes: %[Maybe BigBox] = %[
    $Nothing,
    $Just ($BigBox { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6 }),
    $Nothing,
    $Just ($BigBox { a: 10, b: 20, c: 30, d: 40, e: 50, f: 60 }),
  ]
  let box_sum: U32 = 0
  let nothing_count: U32 = 0
  for mb in boxes:
    case mb of
      $Nothing =>
        nothing_count := self + 1
      $Just ($BigBox { a, f }) =>
        box_sum := self + a + f

  // 8. Wave C skewed cold-outlined sum: %[Skewed]
  let skew: %[Skewed] = %[
    $Small 5,
    $Huge { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8, i: 9, j: 10 },
    $Small 7,
  ]
  let skew_sum: U32 = 0
  for sk in skew:
    case sk of
      $Small v =>
        skew_sum := self + v
      $Huge { a, j } =>
        skew_sum := self + a + j
  // Also materialize Skewed whole via pop!
  let (_, last_sk) = skew.pop
  let last_sk_val = case last_sk of
    $Small v => v
    _ => 0

  return #[
    ticks,
    resets,
    delta_sum.to_u32,
    tag_sum,
    full_score,
    spawn_hp,
    general_score,
    before_reset,
    after_pop2.length,
    pop1_score,
    pop2_score,
    rebuilt_score,
    box_sum,
    nothing_count,
    skew_sum,
    last_sk_val,
  ]
"###);
    assert_eq!(
        lanes(&mut guest, "test_split_sum", ()),
        [
            2, 1, 10, 9, 1086, 50, 1086, 17, 12, 0, 1000, 1086, 77, 2, 23, 7
        ]
    );
}

#[test]
fn soa_records_and_tuples() {
    let mut guest = run(r###"
type Particle is data = $Particle {
  x: F32,
  y: F32,
  vx: F32,
  vy: F32,
  hp: U32,
  alive: Bool,
  pad: Unit,
}

func particle_score (p: Particle): U32 =>
  if p.alive then p.hp + p.x.to_u32 + p.y.to_u32 else 0

func build_particles (): %[Particle] =>
  let ps: %[Particle] = Packed.with_capacity 4
  ps := self.push ($Particle { x: 10.0, y: 20.0, vx: 1.0, vy: 2.0, hp: 100, alive: true, pad: () })
  ps := self.push ($Particle { x: 30.0, y: 40.0, vx: 3.0, vy: 4.0, hp: 200, alive: false, pad: () })
  ps := self.push ($Particle { x: 50.0, y: 60.0, vx: 5.0, vy: 6.0, hp: 300, alive: true, pad: () })
  return ps

io test_soa (): #[U32] =>
  let ps = build_particles ()
  // 1. Touched-column virtual projection: reads ONLY hp and alive (never loads x, y, vx, vy!)
  let alive_hp: U32 = 0
  for p in ps:
    if p.alive:
      alive_hp := self + p.hp

  // 2. Destructuring pattern on nominal SoA record (reads only x and hp)
  let x_hp_sum: U32 = 0
  for $Particle { x, hp } in ps:
    x_hp_sum := self + x.to_u32 + hp

  // 3. Whole materialization (passes p to helper)
  let whole_sum: U32 = 0
  for p in ps:
    whole_sum := self + particle_score p

  // 4. Structural record SoA (mixed widths: U32, U8, F64, Bool)
  let recs: %[{ a: U32, b: U8, c: F64, d: Bool }] = %[
    { a: 10, b: 1u8, c: 2.0f64, d: true },
    { a: 20, b: 2u8, c: 3.0f64, d: false },
    { a: 30, b: 4u8, c: 5.0f64, d: true },
  ]
  let rec_partial: U32 = 0
  for r in recs:
    if r.d:
      rec_partial := self + r.a + r.b.to_u32
  let rec_destr: U32 = 0
  for { a, c } in recs:
    rec_destr := self + a + c.to_u32

  // 5. Tuple SoA
  let tups: %[(U32, F32, Bool)] = %[
    (11, 2.0, true),
    (22, 3.0, false),
    (33, 4.0, true),
  ]
  let tup_sum: U32 = 0
  for (n, _, ok) in tups:
    if ok:
      tup_sum := self + n

  // 6. Copy, extend, pop, to_array/from_array on SoA
  let ps2 = ps.copy
  let ps_ext = ps.extend ps2
  let (ps_popped, last_p) = ps_ext.pop
  let $Particle { hp: last_hp } = last_p
  let as_arr = ps2.to_array
  let rebuilt = as_arr.to_packed
  let reb_sum: U32 = 0
  for p in rebuilt:
    reb_sum := self + p.hp

  return #[
    alive_hp,
    x_hp_sum,
    whole_sum,
    rec_partial,
    rec_destr,
    tup_sum,
    ps_popped.length,
    last_hp,
    reb_sum,
  ]
"###);
    assert_eq!(
        lanes(&mut guest, "test_soa", ()),
        [400, 690, 540, 45, 70, 44, 5, 300, 600]
    );
}

#[test]
fn split_stream_density() {
    let mut guest = run(r###"
type BigEvent is data =
  | $Tick
  | $Big { a: U64, b: U64, c: U64, d: U64, e: U64, f: U64, g: U64, h: U64 }

io test_density (n: U32): #[U32] =>
  let evs: %[BigEvent] = Packed.with_capacity 64
  for i in 0..n:
    if i % 100 == 0:
      let v = i.to_u64
      evs := self.push ($Big { a: v, b: v + 1u64, c: 0u64, d: 0u64, e: 0u64, f: 0u64, g: 0u64, h: 1u64 })
    else:
      evs := self.push $Tick
  let ticks: U32 = 0
  let bigs: U32 = 0
  let sum_h: U32 = 0
  for ev in evs:
    case ev of
      $Tick =>
        ticks := self + 1
      $Big { h } =>
        bigs := self + 1
        sum_h := self + h.to_u32
  return #[evs.length, ticks, bigs, sum_h]
"###);
    assert_eq!(
        lanes(&mut guest, "test_density", 50000),
        [50000, 49500, 500, 500]
    );
    let bytes = memory_bytes(&guest);
    assert!(bytes < 1024 * 1024, "packed events occupied {bytes} bytes");
}

#[test]
fn freeze_fork_consts_and_nested_containers() {
    let mut guest = run(r###"
type Event is data = $Tick | $Val U32 | $Pair { a: U32, b: U32 }
type Vec2 is data = $Vec2 { x: U32, y: U32 }

const CONST_FLAT: %[U32] = %[3, 6, 9]
const CONST_EVENTS: %[Event] = %[$Tick, $Val 10, $Pair { a: 4, b: 5 }]
const CONST_SOA: %[Vec2] = %[$Vec2 { x: 1, y: 2 }, $Vec2 { x: 3, y: 4 }]
const CONST_NESTED: %[#[U32]] = %[#[1, 2], #[3, 4, 5]]

func sum_frozen_events (f: *%[Event]): U32 =>
  let total: U32 = 0
  for ev in f:
    case ev of
      $Tick =>
        total := self + 1
      $Val v =>
        total := self + v
      $Pair { a, b } =>
        total := self + a + b
  return total + f.length

func sum_frozen_soa (f: *%[Vec2]): U32 =>
  let total: U32 = 0
  for v in f:
    total := self + v.x + v.y
  return total

io test_freeze_fork_const_nested (): #[U32] =>
  // 1. Freeze split-stream & SoA & flat
  let fe: *%[Event] = @freeze (%[$Tick, $Val 20, $Pair { a: 2, b: 3 }])
  let fs: *%[Vec2] = @freeze (%[$Vec2 { x: 7, y: 8 }, $Vec2 { x: 9, y: 10 }])
  let f_ev_sum = sum_frozen_events fe
  let f_ev_copy = fe.copy
  let f_ev_copy_grown = f_ev_copy.push ($Val 100)
  let f_soa_sum = sum_frozen_soa fs

  // 2. Fork rollback across growth on split-stream, SoA, and flat
  let evs: %[Event] = %[$Tick, $Val 5]
  let spec_ev_len = fork evs:
    for i in 0..20:
      evs := self.push ($Pair { a: i, b: i + 1 })
    return evs.length
  let evs_after_fork: U32 = 0
  for ev in evs:
    case ev of
      $Tick =>
        evs_after_fork := self + 1
      $Val v =>
        evs_after_fork := self + v
      $Pair { a, b } =>
        evs_after_fork := self + a + b

  let pts: %[Vec2] = %[$Vec2 { x: 2, y: 3 }]
  let spec_pt_len = fork pts:
    for i in 0..16:
      pts := self.push ($Vec2 { x: i, y: i })
    return pts.length
  let pts_after_fork: U32 = 0
  for p in pts:
    pts_after_fork := self + p.x + p.y

  // 3. Module const reads & copy isolation
  let cf_sum: U32 = 0
  for x in CONST_FLAT:
    cf_sum := self + x
  let cf_mut = CONST_FLAT.copy
  cf_mut := self.push 100
  let ce_sum: U32 = 0
  for ev in CONST_EVENTS:
    case ev of
      $Tick =>
        ce_sum := self + 1
      $Val v =>
        ce_sum := self + v
      $Pair { a, b } =>
        ce_sum := self + a + b
  let cs_sum: U32 = 0
  for v in CONST_SOA:
    cs_sum := self + v.x + v.y
  let cn_sum: U32 = 0
  for row in CONST_NESTED:
    for x in row:
      cn_sum := self + x

  // 4. Nested %[#[U32]] and %[%[U32]] with copy isolation
  let inner_a: #[U32] = #[10, 20]
  let inner_b: #[U32] = #[30]
  let nest1: %[#[U32]] = %[inner_a, inner_b]
  let nest1_copy = nest1.copy
  let nest1_sum: U32 = 0
  for row in nest1_copy:
    for x in row:
      nest1_sum := self + x
  let nest2: %[%[U32]] = %[%[1, 2], %[3, 4, 5]]
  let nest2_sum: U32 = 0
  for sub in nest2:
    for x in sub:
      nest2_sum := self + x

  return #[
    f_ev_sum,
    fe.length,
    f_ev_copy_grown.length,
    f_soa_sum,
    spec_ev_len,
    evs.length,
    evs_after_fork,
    spec_pt_len,
    pts.length,
    pts_after_fork,
    cf_sum,
    CONST_FLAT.length,
    cf_mut.length,
    ce_sum,
    cs_sum,
    cn_sum,
    nest1_sum,
    nest2_sum,
  ]
"###);
    for _ in 0..2 {
        assert_eq!(
            lanes(&mut guest, "test_freeze_fork_const_nested", ()),
            [
                29, 3, 4, 34, 22, 2, 6, 17, 1, 5, 18, 3, 4, 20, 10, 15, 60, 15
            ]
        );
    }
}

#[test]
fn packed_static_rejections() {
    for (source, label) in [
        (
            "io main (): U32 =>\n  let p = %[1, 2, 3]\n  return p[0]\n",
            "index read",
        ),
        (
            r###"io main (): U32 =>
  let p = %[1, 2, 3]
  p[0] := 9
  return p.length
"###,
            "index write",
        ),
        (
            r###"io main (): U32 =>
  let p = %[1, 2, 3]
  let v = &p[0..2]
  return v.length
"###,
            "slice view",
        ),
        (
            r###"io main (): U32 =>
  let p = %[1, 2, 3]
  let r = &p[0]
  return @storage.read p 0
"###,
            "element ref",
        ),
        (
            r###"io main (): U32 =>
  let p = %[1, 2, 3]
  let l = ^p[0]
  return p.length
"###,
            "element link",
        ),
        (
            r###"io main (): U32 =>
  let p = %[1, 2, 3]
  p := @storage.truncate self 1
  return p.length
"###,
            "truncate",
        ),
        (
            "io main (): U32 =>\n  let p = %[1, 2, 3]\n  return @storage.read p 0\n",
            "storage read",
        ),
        (
            r###"func need_arr (xs: #[U32]): U32 => xs.length
io main (): U32 =>
  let p = %[1, 2, 3]
  return need_arr p
"###,
            "packed to array",
        ),
        (
            r###"func need_packed (xs: %[U32]): U32 => xs.length
io main (): U32 =>
  let a = #[1, 2, 3]
  return need_packed a
"###,
            "array to packed",
        ),
        (
            r###"func bad_borrow (xs: %[U32]): %[U32] => xs.push 1
io main (): U32 =>
  let p = %[1, 2]
  return (bad_borrow p).length
"###,
            "mutating borrowed packed",
        ),
        (
            r###"io main (): U32 =>
  let p = %[1, 2]
  let alias = p
  p := self.push 3
  return alias.length + p.length
"###,
            "mutating aliased packed",
        ),
        (
            r###"io main (): U32 =>
  let f: *%[U32] = @freeze %[1, 2]
  let g = f.push 3
  return g.length
"###,
            "mutating frozen packed",
        ),
        (
            r###"const P: %[U32] = %[1, 2]
io main (): U32 =>
  let q = P.push 3
  return q.length
"###,
            "mutating module constant packed",
        ),
    ] {
        reject(source, label, &[]);
    }
}

#[test]
fn soa_cached_lifecycle() {
    let mut guest = run(r###"
type WideRec = {
  id: U32,
  hp: U32,
  x: F64,
  y: F64,
  z: F64,
  flags: U32,
}

type BagRec = {
  id: U32,
  items: #[U32],
}

const CONST_WIDE: %[WideRec] = %[
  { id: 1, hp: 10, x: 1.0f64, y: 2.0f64, z: 3.0f64, flags: 7 },
  { id: 2, hp: 20, x: 4.0f64, y: 5.0f64, z: 6.0f64, flags: 9 },
]

io test_soa_cached_lifecycle (): #[U32] =>
  // Start completely empty (%[]), grow across multiple doublings (0 -> 4 -> 8 -> ... -> 512)
  let xs: %[WideRec] = %[]
  for i in 0..300:
    xs := xs.push { id: i, hp: i * 3 + 1, x: i.to_f64, y: 2.0f64, z: 3.0f64, flags: i % 5 }

  // Pop 50 elements, push 20 back, reserve +200, push 30 more (total = 300)
  let pop_sum: U32 = 0
  for _ in 0..50:
    let (next_xs, v) = xs.pop
    xs := next_xs
    pop_sum := self + v.id
  for i in 0..20:
    xs := xs.push { id: 1000 + i, hp: 5, x: 0.0f64, y: 0.0f64, z: 0.0f64, flags: 1 }
  xs := xs.reserve 200
  for i in 0..30:
    xs := xs.push { id: 2000 + i, hp: 7, x: 0.0f64, y: 0.0f64, z: 0.0f64, flags: 2 }

  // Copy isolation + extend + pop on copy must not disturb original
  let cp = xs.copy
  cp := cp.extend CONST_WIDE
  let (cp2, last_v) = cp.pop
  let xs_sum: U32 = 0
  for { id, hp, flags } in xs:
    xs_sum := self + id + hp + flags
  let cp2_sum: U32 = 0
  for { id, hp } in cp2:
    cp2_sum := self + id + hp

  // Fork rollback across BOTH growth and pop on SoA
  let pre_len = xs.length
  let fork_len = fork xs:
    for i in 0..400:
      xs := xs.push { id: 9000 + i, hp: 1, x: 0.0f64, y: 0.0f64, z: 0.0f64, flags: 0 }
    let (xs_p, _) = xs.pop
    xs := xs_p
    return xs.length
  let post_sum: U32 = 0
  for { id, hp, flags } in xs:
    post_sum := self + id + hp + flags

  // Nested container field inside SoA record (tests holdsContainer noteStore + deep copy!)
  let bags: %[BagRec] = %[]
  for i in 0..40:
    bags := bags.push { id: i, items: #[i, i + 1] }
  let bags_cp = bags.copy
  let bags_sum: U32 = 0
  for b in bags_cp:
    let sub: U32 = 0
    for v in b.items:
      sub := self + v
    bags_sum := self + b.id + sub

  return #[
    pre_len,
    fork_len,
    xs.length,
    pop_sum,
    last_v.id,
    last_v.hp,
    xs_sum,
    post_sum,
    cp2.length,
    cp2_sum,
    bags_sum,
  ]
"###);
    let rows = (0..250)
        .map(|i| (i, i * 3 + 1, i % 5))
        .chain((1000..1020).map(|i| (i, 5, 1)))
        .chain((2000..2030).map(|i| (i, 7, 2)));
    let xs_sum: u32 = rows.clone().map(|(id, hp, flags)| id + hp + flags).sum();
    let xs_id_hp: u32 = rows.map(|(id, hp, _)| id + hp).sum();
    let expected = [
        300,
        699,
        300,
        (250..300).sum(),
        2,
        20,
        xs_sum,
        xs_sum,
        301,
        xs_id_hp + 11,
        (0..40).map(|i| 3 * i + 1).sum(),
    ];
    for _ in 0..2 {
        assert_eq!(lanes(&mut guest, "test_soa_cached_lifecycle", ()), expected);
    }
}

#[test]
fn simd_reductions_range_push_and_hot_tag_skip() {
    let mut guest = run(r###"
type WideRec = {
  id: U32,
  hp: U32,
  x: F64,
  y: F64,
  z: F64,
  flags: U32,
}

type QuadEv is data =
  | $Ping
  | $Val U32
  | $Pair { a: U32, b: U32 }
  | $Huge { a: U64, b: U64, c: U64, d: U64, e: U64, f: U64, g: U64, h: U64 }

io test_packed_simd_and_fast_push (n: U32): #[U32] =>
  // 1. Fast range-push on Flat %[U32] (both auto-grow from %[] and pre-reserved + non-empty start)
  let p_aff: %[U32] = %[]
  for i in 0..n:
    p_aff := self.push (i * 3 + 7)
  let p_const: %[U32] = Packed.with_capacity n
  for i in 0..n:
    p_const := self.push 11
  let p_nonempty: %[U32] = %[100, 200]
  for i in 0..n:
    p_nonempty := self.push (i + 1)

  // Flat SIMD + and ^ reductions (U32 & U64)
  let sum_aff: U32 = 0
  for x in p_aff:
    sum_aff := self + x
  let xor_aff: U32 = 0
  for x in p_aff:
    xor_aff := self ^ x
  let sum_const: U32 = 0
  for x in p_const:
    sum_const := self + x
  let sum_ne: U32 = 0
  for x in p_nonempty:
    sum_ne := self + x

  let p64: %[U64] = %[]
  for i in 0..n:
    p64 := self.push (i.to_u64 * 5u64 + 1u64)
  let sum_u64: U64 = 0u64
  for x in p64:
    sum_u64 := self + x
  let xor_u64: U64 = 0u64
  for x in p64:
    xor_u64 := self ^ x

  // 2. Fast range-push on SoA %[WideRec] (auto-grow + non-empty start + affine/const/non-affine cols)
  let soa: %[WideRec] = %[{ id: 50, hp: 70, x: 0.0f64, y: 0.0f64, z: 0.0f64, flags: 3 }]
  for i in 0..n:
    soa := self.push { id: i * 2 + 1, hp: 5, x: 1.0f64, y: 2.0f64, z: 3.0f64, flags: i % 7 }
  // SoA SIMD reductions: single col, two cols, destructured
  let soa_id_sum: U32 = 0
  for r in soa:
    soa_id_sum := self + r.id
  let soa_hp_xor: U32 = 0
  for { hp } in soa:
    soa_hp_xor := self ^ hp
  let soa_multi: U32 = 0
  for { id, hp, flags } in soa:
    soa_multi := self + id + hp + flags

  return #[
    p_aff.length,
    sum_aff,
    xor_aff,
    sum_const,
    sum_ne,
    sum_u64.to_u32,
    xor_u64.to_u32,
    soa.length,
    soa_id_sum,
    soa_hp_xor,
    soa_multi,
  ]

io test_split_sum_br_table_and_hot_skip (n: U32): #[U32] =>
  // Dense 4-variant split-stream with mostly $Ping (hot tag 0) and periodic cold variants
  let evs: %[QuadEv] = %[]
  for i in 0..n:
    if i % 37 == 0 and i > 0:
      evs := self.push ($Huge { a: i.to_u64, b: 1u64, c: 2u64, d: 3u64, e: 4u64, f: 5u64, g: 6u64, h: 7u64 })
    else:
      if i % 23 == 0 and i > 0:
        evs := self.push ($Pair { a: i, b: i + 1 })
      else:
        if i % 19 == 0 and i > 0:
          evs := self.push ($Val i)
        else:
          evs := self.push $Ping

  // 16-byte uniform-tag skip + flattened 4-arm br_table (all-hot when n <= 19, mixed when n > 19)
  let ticks: U32 = 0
  let total: U32 = 0
  for ev in evs:
    case ev of
      $Ping =>
        ticks := self + 1
      $Val v =>
        total := self + v
      $Pair { a, b } =>
        total := self + a + b
      $Huge { a, h } =>
        total := self + a.to_u32 + h.to_u32

  // Diverging break/continue inside 4-variant match (guards branchMerge flattening soundness)
  let partial: U32 = 0
  let seen_ping: U32 = 0
  for ev in evs:
    case ev of
      $Ping =>
        seen_ping := self + 1
        if seen_ping == 17:
          continue
        partial := self + 1
      $Val v =>
        partial := self + v
      $Pair { a, b } =>
        partial := self + a + b
      $Huge _ =>
        break

  // Header-cached growth + pop + reserve + extend + copy + fork rollback on 4-variant split-sum
  let evs_len = evs.length
  let snap = evs.copy
  let evs_ext = evs.extend snap
  let (evs_pop, _) = if evs_ext.length > 0 then evs_ext.pop else (evs_ext, $Ping)
  let evs_res = evs_pop.reserve 64
  let fork_len = fork evs_res:
    for j in 0..40:
      evs_res := self.push ($Val j)
    return evs_res.length

  return #[
    evs_len,
    ticks,
    total,
    partial,
    snap.length,
    evs_res.length,
    fork_len,
  ]
"###);
    for n in [0, 1, 7, 15, 16, 17, 31, 32, 33, 65] {
        let aff = (0..n).map(|i| i * 3 + 7);
        let wide = (0..u64::from(n)).map(|i| i * 5 + 1);
        let sum_ne = 300 + (1..=n).sum::<u32>();
        let soa_id = 50 + (0..n).map(|i| i * 2 + 1).sum::<u32>();
        let soa_hash = (0..n).fold(70, |xor, _| xor ^ 5);
        let soa_multi = 123 + (0..n).map(|i| i * 2 + 1 + 5 + i % 7).sum::<u32>();
        assert_eq!(
            lanes(&mut guest, "test_packed_simd_and_fast_push", n),
            [
                n,
                aff.clone().sum(),
                aff.fold(0, |a, b| a ^ b),
                n * 11,
                sum_ne,
                wide.clone().sum::<u64>() as u32,
                wide.fold(0, |a, b| a ^ b) as u32,
                n + 1,
                soa_id,
                soa_hash,
                soa_multi
            ],
            "n={n}"
        );
    }
    for n in [0u32, 1, 15, 16, 17, 31, 32, 33, 64, 100] {
        let (mut ticks, mut total, mut partial, mut seen_ping, mut broke) = (0, 0, 0, 0, false);
        for i in 0..n {
            if i > 0 && i % 37 == 0 {
                total += i + 7;
                broke = true;
            } else if i > 0 && i % 23 == 0 {
                total += 2 * i + 1;
                if !broke {
                    partial += 2 * i + 1;
                }
            } else if i > 0 && i % 19 == 0 {
                total += i;
                if !broke {
                    partial += i;
                }
            } else {
                ticks += 1;
                if !broke {
                    seen_ping += 1;
                    if seen_ping != 17 {
                        partial += 1;
                    }
                }
            }
        }
        let pop_len = (2 * n).saturating_sub(1);
        assert_eq!(
            lanes(&mut guest, "test_split_sum_br_table_and_hot_skip", n),
            [n, ticks, total, partial, n, pop_len, pop_len + 40],
            "n={n}"
        );
    }
}
