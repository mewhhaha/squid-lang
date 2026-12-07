use super::helpers::*;
use squid_cli::test_harness::BuildOptions;

#[test]
fn associated_outputs_are_enforced_at_concrete_calls() {
    reject_cli(
        r####"
type Mul left { right, out } is trait = { mul: left -> right -> out }
const U32.Mul: Mul U32 { right: U32, out: U32 } = { mul: U32.mul }
func bad (x: a): F32 where { Mul a { right: a, out: F32 } } => x * x
io main (): F32 => bad 5
"####,
        "type_mismatch",
    );
    reject_cli(
        r####"
type Conv a { out } is trait = { conv: a -> out }
const Array.Conv: Conv #[F32] { out: #[F32] } = { conv: func xs => xs.copy }
func transmute (x: a): b where { Conv a { out: b } } => Conv.conv x
io main (): U32 =>
  let arr: #[U32] = transmute #[1.0, 2.0, -0.0]
  return arr[0]
"####,
        "type_mismatch",
    );
}

#[test]
fn trait_lifting_checks_ownership_of_non_first_parameter() {
    reject_cli(
        r####"
type Mut2 a is trait = { set0: U32 -> own a -> a }
func arr_set0 (v: U32) -> (xs: own #[U32]): #[U32] =>
  xs[0] := v
  return xs
const Array.Mut2: Mut2 #[U32] = { set0: arr_set0 }
io main (): U32 =>
  let xs: #[U32] = #[10, 20]
  let f: *#[U32] = @freeze xs
  let alias: *#[U32] = f
  let updated = Mut2.set0 99 (own f)
  return alias[0] * 100 + updated[0]
"####,
        "missing_implementation",
    );
}

#[test]
fn comptime_reflection_and_builders_respect_opaque_types() {
    let sec = r####"
func secret_seed (): U32 => return 777
type Secret is opaque = { key: U32 = secret_seed () }
func make (): Secret => $Secret { key: 123 }
"####;
    for main in [
        r####"import * as sec from "./sec"
io main (): U32 =>
  let s = sec.make ()
  let acc: U32 = 0
  #for f in #fields sec.Secret:
    acc := acc + s.(f)
  return acc
"####,
        r####"import * as sec from "./sec"
func dump (v: t): U32 =>
  let acc: U32 = 0
  #for f in #fields t:
    acc := acc + v.(f)
  return acc
io main (): U32 => dump (sec.make ())
"####,
        r####"import * as sec from "./sec"
io main (): U32 =>
  let vlen: U32 = 0
  #for v in #variants sec.Secret:
    vlen := vlen + v.name.length
  return vlen
"####,
        r####"import * as sec from "./sec"
io main (): U32 =>
  let _forged: sec.Secret = #for f in #fields sec.Secret:
    break f.default
  return 0
"####,
    ] {
        let result = project_build([("sec.sq", sec), ("main.sq", main)], &Default::default());
        assert!(!result.ok, "{main}");
    }
}

#[test]
fn fork_rejects_indirect_foreign_effect() {
    reject_cli(
        r####"
type Boom is effect = { fire: U32 -> U32 }
io main (cb: U32 -> U32 ! {Foreign}): U32 =>
  let xs = #[1, 2]
  handler h_boom: Boom =>
    fire x => return use cb x
  use v <- (func () =>
    use r <- fork xs:
      xs[0] := 99
      use res <- Boom.fire 42
      return res + xs[0]
    return r
  ).handle h_boom
    .run ()
  return v * 100 + xs[0]
"####,
        "sealed_effect",
    );
}

#[test]
fn early_return_preserves_live_borrows_on_other_paths() {
    reject_cli(
        r####"
io main (cond: Bool): U32 =>
  let xs = #[10, 20]
  let alias = xs
  if cond:
    let v = alias[0]
    return v
  xs[0] := 999
  return alias[0]
"####,
        "aliased_update",
    );
}

#[test]
fn generic_builders_and_updates_preserve_ownership() {
    reject_cli(
        r####"
const POOL: #[U32] = #[10, 20, 30, 40]
type Box1 = { a: #[U32] }
func launder (x: a): t =>
  return #for f in #fields t:
    break x
io main (): U32 =>
  let b: Box1 = launder POOL
  b.a[0] := 99
  return POOL[0]
"####,
        "result_not_owned",
    );
    reject_cli(
        r####"
type Pair = { left: #[U32], right: #[U32] }
func set_all (val: own t) -> (x: a): t =>
  #for f in #fields t:
    val.(f) := x
  return val
io main (): U32 =>
  let xs = #[10, 20]
  let p: Pair = set_all (own { left: #[0], right: #[0] }) xs
  p.left[0] := 77
  return xs[0]
"####,
        "aliased_update",
    );
}

#[test]
fn frozen_pools_cannot_be_mutated() {
    reject_cli(
        r####"
const frozen_pool: *#[U32] = @freeze #[10, 20, 30, 40]
func bump_frozen (s: own *#[U32]): U32 =>
  let v = s[0]
  let _ = @simd.store s 0 (v + 1, 20, 30, 40)
  return v
io main (): U32 => bump_frozen (own frozen_pool)
"####,
        "type_mismatch",
    );
}

#[test]
fn generic_freeze_rejects_linear_array_captures() {
    reject_cli(
        r####"
func generic_freeze (x: a): *a =>
  return @freeze x
io main (): U32 =>
  let xs = #[10, 20, 30]
  let f: *(U32 -> U32) = generic_freeze (func i => xs[i])
  let v1 = f 0
  xs[0] := 999
  return v1 + f 0
"####,
        "own_argument",
    );
}

#[test]
fn deep_copy_isolates_nested_arrays_and_recursive_adts() {
    let mut guest = cli_guest(
        r####"
type ArrList is data =
  | $Nil
  | $Cons { head: #[U32], tail: ArrList }

func build (n: U32): ArrList =>
  let cur: ArrList = $Nil
  for i in 0..n:
    cur := $Cons { head: #[i + 1], tail: cur }
  return cur

func last_val (xs: ArrList): U32 =>
  case xs of
    $Nil => 0
    $Cons { head, tail } =>
      case tail of
        $Nil => head.at 0
        $Cons _ => last_val tail

func set_last (xs: own ArrList) -> (v: U32): ArrList =>
  let $Cons { head, tail } = xs else:
    return $Nil
  let $Cons { head: h2, tail: t2 } = tail else:
    if 0 < head.length:
      head[0] := v
    return $Cons { head, tail: $Nil }
  let rest = $Cons { head: h2, tail: t2 }
  let next = set_last (own rest) v
  return $Cons { head, tail: next }

io run (n: U32): U32 =>
  let orig = build n
  let cloned = @copy orig
  let cloned2 = set_last (own cloned) 999
  return last_val orig * 1000 + last_val cloned2
"####,
    );
    assert_eq!(call(&mut guest, "run", U32(10)), U32(1999));
    assert_eq!(call(&mut guest, "run", U32(17)), U32(1999));
    assert_eq!(call(&mut guest, "run", U32(25)), U32(1999));
}

#[test]
fn handler_shadowing_returned_cells_and_fork_ownership() {
    reject_cli(
        r####"
type Ping is effect = { ping: Unit -> *#[U32] }
io main (): U32 =>
  let r = { a: #[10, 20], b: #[30, 40] }
  handler h_ping: Ping =>
    ping () =>
      let f = @freeze r.a
      r.b[0] := 31
      return f
  let leaked = (func () => return use Ping.ping ()).handle h_ping
    .run ()
  r.a[0] := 999
  return leaked[0] * 1000 + r.a[0]
"####,
        "spent_value",
    );
    reject_cli(
        r####"
type Store is effect = { get: Unit -> #[U32] }
io main (): U32 =>
  let arr = #[10, 20]
  handler h_store: Store =>
    get () =>
      arr[1] := 21
      return arr
  let alias = (func () => return use Store.get ()).handle h_store
    .run ()
  arr[0] := 999
  return alias[0] * 1000 + arr[0]
"####,
        "result_not_owned",
    );
    reject_cli(
        r####"
type Store is effect = { get: Unit -> { x: #[U32] } }
io main (): U32 =>
  let arr = #[10, 20]
  handler h_store: Store =>
    get () =>
      arr[1] := 21
      return { x: arr }
  let r = (func () => return use Store.get ()).handle h_store
    .run ()
  let alias = r.x
  arr[0] := 999
  return alias[0] * 1000 + arr[0]
"####,
        "result_not_owned",
    );
    reject_cli(
        r####"
type FreezeEff is effect = { go: Unit -> Unit }
io main (): U32 =>
  let arr = #[10, 20]
  handler h_freeze: FreezeEff =>
    go () =>
      arr[1] := 21
      let _ = @freeze arr
      return ()
  (func () => use FreezeEff.go ()).handle h_freeze
    .run ()
  arr[0] := 99
  return arr[0]
"####,
        "spent_value",
    );
    let mut guest = cli_guest(
        r####"
type Bump is effect = { step: Unit -> Unit }
io main (): U32 =>
  let arr = #[10, 20]
  handler h_bump: Bump =>
    step () =>
      if 1 < arr.length:
        arr[0] := 11
        arr[1] := 22
      return ()
  (func () => use Bump.step ()).handle h_bump
    .run ()
  return arr.at 0 * 100 + arr.at 1
"####,
    );
    assert_eq!(call(&mut guest, "main", Unit), U32(1122));
    reject_cli(
        r####"
type Mod is effect = { touch: Unit -> Unit }
io main (): U32 =>
  let x = #[1, 2]
  let y = #[10, 20]
  let z: #[U32] = fork x:
    handler h_mod: Mod =>
      touch () => y := y
    (func () => use Mod.touch ()).handle h_mod
      .run ()
    return y
  z[0] := 777
  return y[0] * 1000 + z[0]
"####,
        "aliased_update",
    );
}

#[test]
fn fbip_and_linear_append_preserve_immutable_snapshots() {
    let mut guest = cli_guest(
        r####"
type Big is data = $Big {
  a: U32, b: U32, c: U32, d: U32, e: U32, f: U32, g: U32, h: U32,
  i: U32, j: U32, k: U32, l: U32, m: U32, n: U32, o: U32, p: U32, q: U32, r: U32
}
type Outer is data = | $Wrap Big | $None
type Tree is data = | $Leaf U32 | $Node { left: Tree, value: U32, right: Tree }

func big (a: U32) -> (b: U32): Big =>
  $Big { a, b, c: 0, d: 0, e: 0, f: 0, g: 0, h: 0, i: 0, j: 0, k: 0, l: 0, m: 0, n: 0, o: 0, p: 0, q: 0, r: 0 }

func tree_val (t: Tree): U32 =>
  case t of
    $Leaf n => n
    $Node { left, value, right } => value

func mutate_copy (orig: Big): U32 =>
  let c = orig
  c.a := self
  c.b := 999
  return c.b

io test_c10a (): U32 =>
  let base = big 10 0
  let sum = 0
  for idx in 0..3:
    let next = base
    next.a := self + 100
    sum := sum + next.a
  return sum

io test_c10b (flag: Bool): U32 =>
  let x = big 10 0
  let k = 0
  if flag:
    let x2 = x
    x2.a := 999
    k := x2.a
  else:
    x := big 20 0
  return x.a * 1000 + k

io test_c10c (flag: Bool): U32 =>
  let a = #[10, 20]
  let b: #[U32] = #[]
  if flag:
    b := @array.append a 99
  else:
    a := #[1, 2]
  if 0 < b.length:
    b[0] := 777
  return a.length * 1000 + a.at 0

io test_c11 (): U32 =>
  let orig = big 1 2
  let res = mutate_copy orig
  return orig.b * 1000 + res

io test_c12 (): U32 =>
  let x: Outer = $Wrap (big 11 2)
  let saved = big 0 0
  let out: Outer = $None
  case x of
    $Wrap inner =>
      saved := inner
      out := $Wrap (big 99 99)
    $None =>
      out := $None
  return saved.a

io test_c13 (): U32 =>
  let shared = $Node { left: $Leaf 1, value: 42, right: $Leaf 2 }
  let cur = $Node { left: $Leaf 1, value: 10, right: $Leaf 2 }
  for i in 0..2:
    cur := case cur of
      $Node { left, value, right } => if i == 0 then shared else $Node { left, value: 999, right }
      $Leaf n => $Leaf n
  return tree_val shared * 1000 + tree_val cur
"####,
    );
    assert_eq!(call(&mut guest, "test_c10a", Unit), U32(330));
    assert_eq!(call(&mut guest, "test_c10b", Bool(true)), U32(10999));
    assert_eq!(call(&mut guest, "test_c10c", Bool(true)), U32(2010));
    assert_eq!(call(&mut guest, "test_c11", Unit), U32(2999));
    assert_eq!(call(&mut guest, "test_c12", Unit), U32(11));
    assert_eq!(call(&mut guest, "test_c13", Unit), U32(42999));
}

#[test]
fn simd_store_invalidates_element_cache_and_nans_are_canonical() {
    let mut guest = session_guest(
        r####"
import * as simd from "std/simd"

func bits (x: F32): U32 =>
  let (b, _, _, _) = simd.f32_bits (x, 0.0, 0.0, 0.0)
  return b

io test_simd_store (idx: U32): U32 =>
  let a = #[10, 20, 30, 40]
  if idx < a.length:
    let before = a[idx]
    let _ = @simd.store a idx (99, 88, 77, 66)
    let after = a[idx]
    return before * 100 + after
  return 0

io test_defer_nan (zero: F32): #[U32] =>
  let a: #[F32] = #[zero, zero, zero]
  let out: #[F32] = #[0.0, 0.0, 0.0]
  let ctr: #[U32] = #[0]
  for 0..3:
    let k = ctr[0]
    if k < out.length and k < a.length:
      out[k] := a[k] / a[k]
    ctr[0] := k + 1
  return #[bits out[0], bits out[1], bits out[2]]
"####,
        &Default::default(),
    );
    assert_eq!(call(&mut guest, "test_simd_store", U32(0)), U32(1099));
    assert_eq!(
        call(&mut guest, "test_defer_nan", F32(0.0)),
        array([0x7fc00000; 3])
    );
}

#[test]
fn staging_associated_ops_carries_defaults_and_spark() {
    let mut guest = cli_guest(
        r####"
type Mod10 is data = $Mod10 { v: U32 }
func Mod10.eq (a: Mod10) -> (b: Mod10): Bool => (a.v % 10) == (b.v % 10)
func same a -> b => a == b

type Pair = { a: U32, b: U32 }
type Wrap a is data = $Wrap { items: #[a] = #[], count: U32 = 9 }
type HasArr is data = $HasArr { xs: #[U32] = #[1, 2, 3], n: U32 = 9 }
type Holder = { a: #[U32], b: #[U32] }

func maybe_even (x: U32): Maybe U32 => if (x & 1) == 0 then $Just x else $Nothing
func maybe_at (at: U32): Maybe U32 => if at == 1 then $Just 10 else $Nothing

func make_has_arr (): HasArr =>
  return #for f in #fields HasArr:
    break f.default

io test_staging_eq (): U32 =>
  let c_negz = if #run (eq 0.0 (-0.0)) then 1 else 0
  let c_nan  = if #run (eq (0.0 / 0.0) (0.0 / 0.0)) then 10 else 0
  let c_mod  = if #run (eq ($Mod10 { v: 12 }) ($Mod10 { v: 22 })) then 100 else 0
  let c_gen  = if #run (same ($Mod10 { v: 12 }) ($Mod10 { v: 22 })) then 1000 else 0
  let if_negz: U32 = 0
  #if eq 0.0 (-0.0):
    if_negz := 10000
  let if_nan: U32 = 0
  #if eq (0.0 / 0.0) (0.0 / 0.0):
    if_nan := 100000
  return c_negz + c_nan + c_mod + c_gen + if_negz + if_nan

io test_carries (): U32 =>
  let misses: U32 = 0
  for i in 0..5:
    let $Just _ = maybe_even i else:
      misses := misses + 1
      continue
  let at1: U32 = 0
  let p1: Pair = #for f in #fields Pair:
    let $Just v = maybe_at at1 else:
      at1 := at1 + 1
      break 7
    break v
  let at2: U32 = 0
  let p2: Pair = { a: 0, b: 0 }
  p2 := #for f in #fields Pair:
    at2 := at2 + 1
    break at2
  let at3: U32 = 0
  let arr: #[Pair] = #[{ a: 0, b: 0 }]
  arr[0] := #for f in #fields Pair:
    at3 := at3 + 1
    break at3
  let at4: U32 = 0
  let p4: Pair = case true of
    true => #for f in #fields Pair:
      at4 := at4 + 1
      break at4
    false => { a: 0, b: 0 }
  return misses * 1000000 + (p1.a * 1000 + p1.b * 10 + at1) + (p2.a * 100 + p2.b * 10 + at2) * 1 + (arr[0].a * 100 + arr[0].b * 10 + at3) * 1 + (p4.a * 100 + p4.b * 10 + at4) * 1

io test_comptime_misc (): U32 =>
  let w: Wrap U32 = #for f in #fields (Wrap U32):
    break f.default
  let ha = make_has_arr ()
  let h: Holder = { a: #[10], b: #[20] }
  #for f in #fields Holder:
    h.(f) := self
  let p: Pair = { a: 3, b: 7 }
  let total: U32 = 0
  #for f in #fields Pair:
    let xs = @spark #[p.(f) + i | i <- 0..4]
    total := total + xs.at 3
  return (w.items.length + w.count) * 10000 + (ha.xs.length + ha.n) * 1000 + (h.a.at 0 + h.b.at 0) * 100 + total
"####,
    );
    assert_eq!(call(&mut guest, "test_staging_eq", Unit), U32(11101));
    assert_eq!(call(&mut guest, "test_carries", Unit), U32(2007467));
    assert_eq!(call(&mut guest, "test_comptime_misc", Unit), U32(105016));
}

#[test]
fn retained_simd_literal_edits_match_cold_oracle() {
    let cases = [
        (
            "affine_init",
            r####"io run (n: U32): U32 =>
  let arr = @array.fill n 0
  let s: U32 = 1
  for i in 0..arr.length:
    s := s * 1664525 + 1013904223
    arr[i] := s
  return arr.at 0 ^ arr.at (n - 1)
"####,
            r####"io run (n: U32): U32 =>
  let arr = @array.fill n 0
  let s: U32 = 1
  for i in 0..arr.length:
    s := s * 1664527 + 1013904223
    arr[i] := s
  return arr.at 0 ^ arr.at (n - 1)
"####,
            17,
        ),
        (
            "affine_unroll",
            r####"io run (n: U32): U32 =>
  let s: U32 = 1
  let acc: U32 = 0
  for _ in 0..n:
    s := s * 1664525 + 1013904223
    acc := acc ^ (s & 255)
  return acc
"####,
            r####"io run (n: U32): U32 =>
  let s: U32 = 1
  let acc: U32 = 0
  for _ in 0..n:
    s := s * 1664527 + 1013904223
    acc := acc ^ (s & 255)
  return acc
"####,
            35,
        ),
        (
            "aos_f32_record",
            r####"type Vec2 = { x: F32, y: F32 }
io run (n: U32): U32 =>
  let p = @array.fill n { x: 4.0, y: 8.0 }
  for i in 0..p.length:
    let q = p[i]
    p[i] := { x: q.x * 0.25, y: q.y * 0.25 }
  return @f32.to_u32 ((p.at 0).x + (p.at (n - 1)).x)
"####,
            r####"type Vec2 = { x: F32, y: F32 }
io run (n: U32): U32 =>
  let p = @array.fill n { x: 4.0, y: 8.0 }
  for i in 0..p.length:
    let q = p[i]
    p[i] := { x: q.x * 0.50, y: q.y * 0.25 }
  return @f32.to_u32 ((p.at 0).x + (p.at (n - 1)).x)
"####,
            17,
        ),
        (
            "vector_reduction",
            r####"io run (n: U32): U32 =>
  let flags = @array.fill n true
  let acc: U32 = 0
  for i in 0..flags.length:
    if flags[i]:
      acc := @type.call "add" acc 1
  return acc
"####,
            r####"io run (n: U32): U32 =>
  let flags = @array.fill n true
  let acc: U32 = 0
  for i in 0..flags.length:
    if flags[i]:
      acc := @type.call "add" acc 5
  return acc
"####,
            17,
        ),
    ];
    for (name, first, edited, arg) in cases {
        let (project, mut retained) = new_session(first, BuildOptions::default());
        update(&mut retained, first).assert_ok();
        let second = update(&mut retained, edited);
        let mut cold = session(&project.path().join("main.sq"), BuildOptions::default(), 30);
        let expected = update(&mut cold, edited);
        assert_eq!(
            call(&mut guest(&second), "run", U32(arg)),
            call(&mut guest(&expected), "run", U32(arg)),
            "{name}"
        );
    }
}

#[test]
fn frontend_rejects_invalid_tests_entries_handlers_and_comptime_capture() {
    let options = BuildOptions {
        emit_test_metadata: true,
        ..Default::default()
    };
    assert!(!project_build([("main.sq", "test \"returns u32\" => 42\n")], &options).ok);
    reject_cli(
        r####"io main (xs: #[3; U32]): U32 => xs[0]
"####,
        "entry_type",
    );
    reject_cli(
        r####"
type Ask is effect = { get: Unit -> U32 }
io main (): U32 =>
  let n = 1
  handler h: Ask =>
    get () =>
      n := n + 1
      return n
  let a = (func () => return use Ask.get ()).handle h
    .run ()
  let b = (func () => return use Ask.get ()).handle h
    .run ()
  return a + b
"####,
        "borrow_conflict",
    );
    reject_cli(
        r####"
type Pair = { a: U32, b: U32 }
io main (): U32 =>
  #for f in #fields Pair:
    let _g = func () => f.index
  return 0
"####,
        "unsupported",
    );
}

#[test]
fn multiple_nominal_type_parameters_preserve_ownership() {
    let mut guest = cli_guest(
        r####"
type Entry [k, v] is data = $Entry { key: k, val: v }
type Map [k, v] is data = $Map { rows: #[Entry [k, v]], count: #[U32] }
type Set k = Map [k, Unit]

func push_key (key: k) -> (table: own Set k): Set k =>
  table.rows := @storage.push self ($Entry { key, val: () })
  table.count := self.replace 0 table.rows.length
  return table

func build_set (values: #[k]) -> (table: own Set k): Set k =>
  if values.length == 0:
    return table
  table := push_key values[0] table
  for i in 1..values.length:
    table := push_key values[i] table
  return table

io main (): U32 =>
  let init: Set U32 = $Map { rows: #[], count: #[0] }
  let out = build_set #[10, 20, 30] init
  out.count := do:
    let counts = self
    if 0 < counts.length:
      counts[0] := counts[0] + 100
    break counts
  return out.count.at 0 * 10 + out.rows.length
"####,
    );
    assert_eq!(call(&mut guest, "main", Unit), U32(1033));
    reject_cli(
        r####"
func leak (candidate: Result [U32, #[U32]]): Result [U32, #[U32]] =>
  return Result.map (func value => return value + 1) candidate
io main (x: U32): U32 =>
  let child = #[x, x + 1]
  let mapped = leak ($Err child)
  return case mapped of
    $Ok v => v
    $Err a => a[0]
"####,
        "result_not_owned",
    );
}

#[test]
fn nullable_niche_const_and_unrolled_array_use_null_pointer() {
    let mut guest = cli_guest(
        r####"
type BigEpoch is data = $BigEpoch {
  a: U32, b: U32, c: U32, d: U32, e: U32, f: U32,
  tiles: #[U32],
}
const no_epoch: Maybe BigEpoch = $Nothing
const empty_epochs: #[Maybe BigEpoch] = #[$Nothing, $Nothing]

func inspect_epoch (opt: Maybe BigEpoch): U32 =>
  return case opt of
    $Nothing => 17
    $Just ep => ep.a + ep.f + ep.tiles.length

io main (k: U32): U32 =>
  let sum = inspect_epoch no_epoch
  for item in empty_epochs:
    sum := self + inspect_epoch item
  let live = $Just ($BigEpoch { a: k, b: 1, c: 2, d: 3, e: 4, f: 5, tiles: #[9, 10, 11] })
  sum := self + inspect_epoch live
  return sum
"####,
    );
    assert_eq!(
        call(&mut guest, "main", U32(100)),
        U32(17 * 3 + 100 + 5 + 3)
    );
}

#[test]
fn boxed_reuse_bounds_stack_and_preserves_aliases() {
    let mut guest = cli_guest(
        r####"
type BigAccess is data = $BigAccess {
  entities: #[U32],
  a: #[U32], b: #[U32], c: #[U32], d: #[U32],
  e: #[U32], f: #[U32], g: #[U32], h: #[U32],
  m0: U32, m1: U32, m2: U32, m3: U32,
  m4: U32, m5: U32, m6: U32, m7: U32,
}

func push_with (entities: #[U32]) -> (xs: own #[U32]) -> (v: U32): #[U32] =>
  xs := @storage.push self (v + entities.length)
  return xs

func fill_loop (access: own BigAccess) -> (n: U32): BigAccess =>
  for i in 0 .. n:
    let id = access.entities.length
    access.entities := @storage.push self id
    access.m0 := self + 1
    access.a := push_with access.entities self i
    access.m1 := self + 1
    access.b := push_with access.entities self (i + 1)
    access.m2 := self + 1
    access.c := push_with access.entities self (i + 2)
    access.m3 := self + 1
    if access.a.length > 0:
      access.a := self.replace 0 i
    access.m4 := self + 1
  return access

io main (n: U32): U32 =>
  let acc = $BigAccess {
    entities: #[], a: #[], b: #[], c: #[], d: #[],
    e: #[], f: #[], g: #[], h: #[],
    m0: 0, m1: 0, m2: 0, m3: 0, m4: 0, m5: 0, m6: 0, m7: 0,
  }
  acc := fill_loop self n
  return acc.entities.length + acc.a.at 0 + acc.m4
"####,
    );
    assert_eq!(
        call(&mut guest, "main", U32(25000)),
        U32(25000 + 24999 + 25000)
    );
    let mut guest = cli_guest(
        r####"
type PureBig is data = $PureBig {
  f0: U32, f1: U32, f2: U32, f3: U32, f4: U32, f5: U32, f6: U32, f7: U32,
  f8: U32, f9: U32, f10: U32, f11: U32, f12: U32, f13: U32, f14: U32, f15: U32,
  f16: U32, f17: U32,
}

func mutate_pure (p: own PureBig): PureBig =>
  p.f0 := 999
  p.f17 := 888
  return p

io main (): U32 =>
  let orig = $PureBig {
    f0: 1, f1: 2, f2: 3, f3: 4, f4: 5, f5: 6, f6: 7, f7: 8,
    f8: 9, f9: 10, f10: 11, f11: 12, f12: 13, f13: 14, f14: 15, f15: 16,
    f16: 17, f17: 18,
  }
  let changed = mutate_pure orig
  return orig.f0 * 10000 + orig.f17 * 100 + changed.f0
"####,
    );
    assert_eq!(call(&mut guest, "main", Unit), U32(10000 + 1800 + 999));
    let mut guest = cli_guest(
        r####"
type PureSub is data = $PureSub {
  s0: U32, s1: U32, s2: U32, s3: U32, s4: U32, s5: U32, s6: U32, s7: U32,
  s8: U32, s9: U32, s10: U32, s11: U32, s12: U32, s13: U32, s14: U32, s15: U32,
  s16: U32, s17: U32,
}
type MixedOwner is data = $MixedOwner {
  xs: #[U32],
  sub: PureSub,
}

func overwrite_sub (m: own MixedOwner): MixedOwner =>
  m.sub.s0 := 777
  m.sub.s17 := 666
  return m

io main (): U32 =>
  let rec = $MixedOwner {
    xs: #[1, 2, 3],
    sub: $PureSub {
      s0: 11, s1: 0, s2: 0, s3: 0, s4: 0, s5: 0, s6: 0, s7: 0,
      s8: 0, s9: 0, s10: 0, s11: 0, s12: 0, s13: 0, s14: 0, s15: 0,
      s16: 0, s17: 22,
    },
  }
  let saved_sub = rec.sub
  let updated = overwrite_sub rec
  return saved_sub.s0 * 10000 + saved_sub.s17 * 100 + updated.sub.s0
"####,
    );
    assert_eq!(call(&mut guest, "main", Unit), U32(110000 + 2200 + 777));
    let mut guest = cli_guest(
        r####"
type BoxedCarry = {
  rows: #[U32],
  a: #[U32], b: #[U32], c: #[U32], d: #[U32],
  e: #[U32], f: #[U32], g: #[U32], h: #[U32],
}

func replace_rows (w: own BoxedCarry) -> (k: U32): BoxedCarry =>
  let scratch = @array.fill 64 k
  w.rows := #[k, scratch[0] + 1, scratch[63] + 2]
  return w

io direct_loop (n: U32): U32 =>
  let w: BoxedCarry = {
    rows: #[0, 0, 0],
    a: #[1], b: #[2], c: #[3], d: #[4],
    e: #[5], f: #[6], g: #[7], h: #[8],
  }
  for i in 0 .. n:
    let scratch = @array.fill 64 i
    w.rows := #[i, scratch[0] + 1, scratch[63] + 2]
  return w.rows.at 0 + w.rows.at 1 + w.rows.at 2 + w.h.at 0

io callee_loop (n: U32): U32 =>
  let w: BoxedCarry = {
    rows: #[0, 0, 0],
    a: #[1], b: #[2], c: #[3], d: #[4],
    e: #[5], f: #[6], g: #[7], h: #[8],
  }
  for i in 0 .. n:
    w := replace_rows w i
  return w.rows.at 0 + w.rows.at 1 + w.rows.at 2 + w.h.at 0
"####,
    );
    assert_eq!(
        call(&mut guest, "direct_loop", U32(120)),
        U32(119 + 120 + 121 + 8)
    );
    assert_eq!(
        call(&mut guest, "callee_loop", U32(120)),
        U32(119 + 120 + 121 + 8)
    );
    // Each loop needs to release 64 KiB of scratch per iteration to stay below the stack budget.
    let mut guest = cli_guest(
        r####"
const static_extra: #[U32] = #[10, 20, 30]
type DrawRow = { tag: U32, extra: &[U32] }
type SubFrame is data = $SubFrame {
  draws: #[DrawRow],
  a: #[U32], b: #[U32], c: #[U32], d: #[U32],
  e: #[U32], f: #[U32], g: #[U32], h: #[U32],
  count: U32,
}
type OuterWorld is data = $OuterWorld {
  frame: SubFrame,
  x: #[U32], y: #[U32],
}

func reset_frame (fr: own SubFrame) -> (k: U32): SubFrame =>
  fr.draws := @storage.truncate self 0
  fr.draws := @storage.push self { tag: k, extra: &static_extra[0..2] }
  fr.count := k
  return fr

func step_world (w: own OuterWorld) -> (k: U32): OuterWorld =>
  w.frame := reset_frame self k
  return w

io main (n: U32): U32 =>
  let w = $OuterWorld {
    frame: $SubFrame {
      draws: #[],
      a: #[1], b: #[2], c: #[3], d: #[4],
      e: #[5], f: #[6], g: #[7], h: #[8],
      count: 0,
    },
    x: #[9], y: #[10],
  }
  let acc: U32 = 0
  for i in 0 .. n:
    let scratch = @array.fill 16384 i
    w := step_world w i
    acc := acc + (scratch[0] ^ scratch[16383])
  return w.frame.count + (w.frame.draws.at 0).tag + (w.frame.draws.at 0).extra.at 1 + acc
"####,
    );
    assert_eq!(call(&mut guest, "main", U32(4000)), U32(3999 + 3999 + 20));
    let mut guest = cli_guest(
        r####"
const empty_u32: #[U32] = #[]
type TempNode is data = $TempNode {
  id: U32,
  name: &[U32],
  desc: &[U32],
  value_text: &[U32],
  a: U32, b: U32, c: U32, d: U32,
  e: U32, f: U32, g: U32, h: U32,
}

func make_node (id: U32) -> (name: &[U32]): TempNode =>
  $TempNode {
    id, name,
    desc: &empty_u32[0..0],
    value_text: &empty_u32[0..0],
    a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8,
  }

func with_value (text: &[U32]) -> (node: TempNode): TempNode =>
  node.value_text := text
  return node

io main (n: U32): U32 =>
  let total: U32 = 0
  for i in 0 .. n:
    let scratch = @array.fill 16384 i
    let label = #[i, i + 1, i + 2]
    let item = make_node i (&label[0..3])
    item.a := i + 10
    let built = with_value (&scratch[0..4]) item
    total := total + (built.value_text.at 0) + (built.name.at 1) + built.a
  return total
"####,
    );
    assert_eq!(
        call(&mut guest, "main", U32(4000)),
        U32((0..4000).map(|i| i + (i + 1) + (i + 10)).sum())
    );
}

#[test]
fn zip_requires_a_nonempty_tuple_of_readable_containers() {
    for operand in ["()", "(1u32, 2u32)"] {
        let source = format!(
            "io main (): U32 =>\n  let _ = zip {operand}\n  return 0u32\n"
        );
        reject_cli(&source, "type_mismatch");
    }
}

#[test]
fn tuple_operations_enforce_field_shapes() {
    for expression in [
        "unzip #[1u32, 2u32]",
        "map_tuple (identity,) (1u32, true)",
        "folds ((0u32, identity, identity),) #[true]",
        "sequence ($Just 1u32, $Ok true)",
    ] {
        let source = format!(
            "io main (): U32 =>\n  let _ = {expression}\n  return 0u32\n"
        );
        reject_cli(&source, "type_mismatch");
    }
}

#[test]
fn deferred_literal_regeneration_isolates_sibling_callers() {
    let options = BuildOptions {
        runtime_index_checks: true,
        ..BuildOptions::default()
    };
    let built = project_build(
        [
            (
                "imp.sq",
                r####"
type State is data = $State { n: U32 }
type Imp is data = $Imp { state: #[State] }

func make_puff access -> (phase_offset: U32): U32 =>
  return (access.clock[0].tick + phase_offset) % 37

func record_hit (owners: own Imp) -> (delta: U32): Imp =>
  owners.state[0].n := self + delta
  return owners

func hit_element (own access) -> (k: U32) =>
  let p = make_puff access k
  access.impact := record_hit self p
  return access

func update (own access) -> (k: U32) =>
  let st = access.impact.state[0]
  access.impact := record_hit self k
  let p = make_puff access st.n
  access.impact := record_hit self p
  return access
"####,
            ),
            (
                "main.sq",
                r####"
import * as imp from "./imp"

type Clk is data = $Clk { tick: U32 }
type World is data = $World { impact: imp.Imp, clock: #[Clk] }

io main (): U32 =>
  let w = $World {
    impact: $imp.Imp { state: #[$imp.State { n: 1 }] },
    clock: #[$Clk { tick: 5 }],
  }
  w := imp.hit_element w 2
  w := imp.update w 3
  return w.impact.state[0].n
"####,
            ),
        ],
        &options,
    );
    built.assert_ok();
    let mut g = guest(&built);
    // Initial n=1; hit_element adds (5+2)%37=7 -> n=8;
    // update reads st.n=8, adds 3 -> n=11, then adds (5+8)%37=13 -> n=24.
    assert_eq!(call(&mut g, "main", Unit), U32(24));
}

#[test]
fn inlined_callee_returning_boxed_tuple_with_owned_array_param() {
    let mut g = cli_guest(
        r####"
type R is data = $R { a: U32, b: U32, c: U32, d: U32, e: U32, f: U32, g: U32, h: U32 }

@[inline]
func wrap_boxed (xs: own #[U32]) -> (r: R): (R, R, R, R, R, #[U32]) =>
  return (r, r, r, r, r, xs)

io main (): U32 =>
  let xs: #[U32] = #[10, 20, 30]
  let r = $R { a: 7, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8 }
  let (r1, _, _, _, _, ys) = wrap_boxed xs r
  ys := @storage.push self 40
  return ys.length * 100 + ys.at 3 + r1.a
"####,
    );
    assert_eq!(call(&mut g, "main", Unit), U32(447));
}

#[test]
fn staged_run_memoizes_global_constants_across_loop_reads() {
    let mut g = cli_guest(
        r####"
const base: #[U32] = #run (do:
  let arr: #[U32] = @array.fill 256 0u32
  for i in 0 .. 256u32:
    if i < arr.length:
      arr[i] := i * 3u32 + 1u32
  break arr)

const table: #[U32] = #run (do:
  let out: #[U32] = @array.fill 256 0u32
  for i in 0 .. base.length:
    let v = base[i]
    let j = base.length - 1u32 - i
    if i < out.length and j < base.length:
      out[i] := v + base[j]
  break out)

io main (): U32 =>
  return table.length * 1000 + table.at 0 + table.at 127
"####,
    );
    // base[i] + base[255-i] = (3*i + 1) + (3*(255-i) + 1) = 767 for every i.
    assert_eq!(call(&mut g, "main", Unit), U32(256 * 1000 + 767 + 767));
}
