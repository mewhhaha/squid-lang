use squid_cli::test_harness::{
    AbiValue::{U32, Unit},
    BuildOptions, BuildResult, compile_project,
};

use super::helpers::{call, instantiate, reject, run};

fn strict_build(source: &str) -> BuildResult {
    let options = BuildOptions {
        require_index_proofs: true,
        emit_test_metadata: true,
        ..BuildOptions::default()
    };
    let built = compile_project([("program.sq", source)], "program.sq", &options).unwrap();
    built.assert_ok().assert_no_memory_leak();
    built
}

fn assert_no_division_traps(
    source: &str,
    guest: &squid_cli::test_harness::GuestInstance,
    expressions: &[&str],
) {
    for site in guest.trap_sites() {
        // The metadata also includes sites from dependency units.
        let Some(span) = source.get(site.start as usize..site.end as usize) else {
            continue;
        };
        assert!(
            expressions.iter().all(|expr| !span.contains(expr)),
            "{site:?}: {span:?}"
        );
    }
}

#[test]
fn path_narrowing_proves_domains_nonzero_and_nonempty_arrays() {
    let source = r#"
type Method = "GET" | "POST" | "PUT" | "DELETE"
type Config is data = $Config { count: U32 }
type Request is data = $Request { method: Method, cfg: Config, items: #[U32] }

func only_post (m: "POST"): U32 => 100
func div_by_nz (n: U32) -> (d: 1..): U32 => n / d
func ends_sum (xs: #[1..; U32]): U32 => xs.first + xs.last

func handle_req (req: Request): U32 =>
  let score = 0
  if req.method == "POST":
    score := self + only_post req.method
  else:
    score := self + case req.method of
      "GET" => 10
      "PUT" => 20
      "DELETE" => 30
  if req.cfg.count > 0:
    score := self + div_by_nz 120 req.cfg.count + (240 / req.cfg.count)
  if req.items.length > 0:
    score := self + req.items.first + req.items.last
  if not req.items.is_empty:
    score := self + ends_sum req.items
  return score

func early_return_path (cfg: Config): U32 =>
  if cfg.count == 0:
    return 0
  return div_by_nz 60 cfg.count + (120 / cfg.count)

io run_paths (_: Unit): U32 =>
  let r1 = $Request { method: "POST", cfg: $Config { count: 4 }, items: #[3, 5, 9] }
  let r2 = $Request { method: "PUT", cfg: $Config { count: 0 }, items: #[] }
  let r3 = $Request { method: "DELETE", cfg: $Config { count: 6 }, items: #[7] }
  // r1: 100 + (30 + 60) + (3 + 9) + (3 + 9) = 214
  // r2: 20 + 0 + 0 + 0 = 20
  // r3: 30 + (20 + 40) + (7 + 7) + (7 + 7) = 118
  // early_return_path 3 = 20 + 40 = 60, early_return_path 0 = 0
  return handle_req r1 + handle_req r2 + handle_req r3 + early_return_path ($Config { count: 3 }) + early_return_path ($Config { count: 0 })
"#;
    let mut guest = instantiate(&strict_build(source));
    assert_no_division_traps(source, &guest, &["240 / req.cfg.count", "120 / cfg.count"]);
    call(&mut guest, "run_paths", Unit, U32(214 + 20 + 118 + 60));
    reject(
        r#"
type Method = "GET" | "POST"
type Req is data = $Req { method: Method }
func only_post (m: "POST"): U32 => 1
io main (_: Unit): U32 => only_post ($Req { method: "GET" }).method
"#,
        "type_mismatch",
    );
}

#[test]
fn sum_narrowing_eliminates_redundant_arms_and_else_guards() {
    let mut guest = run(r#"
type State is data = $Idle | $Running { tick: U32 } | $Failed U32
type Envelope is data = $Envelope { payload: Maybe #[U32], state: State }

func maybe_sum (opt: Maybe #[U32]): U32 =>
  if opt != $Nothing:
    let $Just xs = opt
    return xs.length
  return 0

func swapped_check (opt: Maybe U32): U32 =>
  if $Nothing == opt:
    return 0
  return case opt of
    $Just v => v * 2

func is_some_and_is_none (opt: Maybe U32): U32 =>
  let total = 0
  if opt.is_some:
    let $Just v = opt
    total := self + v
  if not opt.is_none:
    total := self + case opt of
      $Just v => v + 1
  return total

func result_preds (res: Result [U32, U32]): U32 =>
  if res.is_ok:
    let $Ok v = res
    return v + 100
  let $Err e = res
  return e

func state_after_idle (s: State): U32 =>
  if s == $Idle:
    return 0
  return case s of
    $Running { tick } => tick
    $Failed code => code + 1000

func envelope_narrow (env: Envelope): U32 =>
  let out = 0
  if env.payload != $Nothing:
    let $Just xs = env.payload
    out := self + xs.length
  if env.state != $Idle:
    out := self + case env.state of
      $Running { tick } => tick
      $Failed code => code
  return out

io run_sum_narrow (_: Unit): U32 =>
  let a = maybe_sum ($Just #[1, 2, 3]) + maybe_sum $Nothing
  let b = swapped_check ($Just 7) + swapped_check $Nothing
  let c = is_some_and_is_none ($Just 10) + is_some_and_is_none $Nothing
  let d = result_preds ($Ok 5) + result_preds ($Err 9)
  let e = state_after_idle $Idle + state_after_idle ($Running { tick: 42 }) + state_after_idle ($Failed 3)
  let f = envelope_narrow ($Envelope { payload: $Just #[8, 9], state: $Running { tick: 11 } })
  // a=3, b=14, c=21, d=105+9=114, e=42+1003=1045, f=2+11=13 -> total = 1210
  return a + b + c + d + e + f
"#);
    call(&mut guest, "run_sum_narrow", Unit, U32(1210));
    for source in [
        r#"
func bad (opt: Maybe U32): U32 =>
  case opt of
    $Just v => v
io main (_: Unit): U32 => bad ($Just 1)
"#,
        r#"
func bad (opt: Maybe U32): U32 =>
  let $Just v = opt
  return v
io main (_: Unit): U32 => bad ($Just 1)
"#,
    ] {
        reject(source, "non_exhaustive_match");
    }
}

#[test]
fn cross_function_guards_propagate_composed_narrowing() {
    let source = r#"
type Method = "GET" | "POST" | "PUT" | "DELETE"
type Request is data = $Request { method: Method, retries: U32, items: #[U32], body: Maybe U32 }

func is_positive (n: U32): Bool => n > 0
func is_write_method (m: Method): Bool => m == "POST" or m == "PUT"
func is_non_empty (xs: #[a]): Bool => xs.length > 0
func is_present (x: Maybe a): Bool => x != $Nothing
func is_valid_write (r: Request): Bool =>
  return is_write_method r.method and is_positive r.retries and is_non_empty r.items and is_present r.body

func div_nz (n: U32) -> (d: 1..): U32 => n / d

func process (req: Request): U32 =>
  if is_valid_write req:
    let method_code = case req.method of
      "POST" => 100
      "PUT" => 200
    let per_try = div_nz 60 req.retries + (120 / req.retries)
    let ends = req.items.first + req.items.last
    let $Just b = req.body
    return method_code + per_try + ends + b
  if not is_present req.body:
    return 1
  let $Just b = req.body
  return b + 10

io run_guards (_: Unit): U32 =>
  let r1 = $Request { method: "POST", retries: 3, items: #[4, 8], body: $Just 7 }
  let r2 = $Request { method: "PUT", retries: 6, items: #[5], body: $Just 2 }
  let r3 = $Request { method: "GET", retries: 0, items: #[], body: $Just 9 }
  let r4 = $Request { method: "DELETE", retries: 0, items: #[], body: $Nothing }
  // r1: 100 + (20 + 40) + (4 + 8) + 7 = 179
  // r2: 200 + (10 + 20) + (5 + 5) + 2 = 242
  // r3: 9 + 10 = 19
  // r4: 1
  return process r1 + process r2 + process r3 + process r4
"#;
    let mut guest = instantiate(&strict_build(source));
    assert_no_division_traps(source, &guest, &["120 / req.retries"]);
    call(&mut guest, "run_guards", Unit, U32(179 + 242 + 19 + 1));
}

#[test]
fn derive_eq_hash_ord_codec_across_type_forms() {
    let mut guest = instantiate(&strict_build(
        r#"
import { Eq, eq } from "std/equality"
import { Hash, hash } from "std/hash"
import { Ord, cmp, min, max } from "std/ord"
import { Codec, encode, decode } from "std/codec"

@[derive(Eq, Hash, Ord, Codec)]
type Color is data = $Red | $Green | $Blue

@[derive(Eq, Hash, Ord, Codec)]
type Point is data = $Point { x: F32, y: F32 }

@[derive(Eq, Hash, Ord, Codec)]
type Shape is data = $Empty | $Circle F32 | $Pair (U16, I8) | $Rect { w: U32, h: U32 }

@[derive(Eq, Hash, Ord, Codec)]
type Box a is data = $Box { item: a, tag: U8 }

@[derive(Eq, Hash, Ord, Codec)]
type UserId is opaque = U64

func make_uid (n: U64): UserId => $UserId n

@[packed]
@[derive(Eq, Hash, Ord)]
type Flags is data = $Flags { active: Bool, mode: 0..=7, priority: 0..=15 }

io run_derives (_: Unit): U32 =>
  let ok = 0
  // Enum Eq/Hash/Ord/Codec
  if eq $Red $Red and not (eq $Red $Blue):
    ok := self + 1
  if hash $Green == hash $Green and hash $Red != hash $Blue:
    ok := self + 1
  if (cmp $Red $Green).is_less and (cmp $Blue $Green).is_greater and (cmp $Green $Green).is_equal:
    ok := self + 1
  let c_dec: Maybe Color = decode (encode $Blue)
  if c_dec.is_some:
    let $Just c = c_dec
    if eq c $Blue:
      ok := self + 1

  // Record with floats (-0.0 == +0.0 consistency across Eq/Hash/Ord)
  let p1 = $Point { x: 0.0, y: 2.5 }
  let p2 = $Point { x: -0.0, y: 2.5 }
  let p3 = $Point { x: 1.0, y: -3.0 }
  if eq p1 p2 and hash p1 == hash p2 and (cmp p1 p2).is_equal and (cmp p1 p3).is_less:
    ok := self + 1
  let p_dec: Maybe Point = decode (encode p3)
  if p_dec.is_some:
    let $Just pv = p_dec
    if eq pv p3:
      ok := self + 1

  // Multi-variant mixed sum (nullary, single, tuple with U16/I8, record)
  let s0 = $Empty
  let s1 = $Circle 3.5
  let s2 = $Pair (500u16, -12i8)
  let s3 = $Rect { w: 10, h: 20 }
  let s4 = $Rect { w: 10, h: 25 }
  if eq s2 ($Pair (500u16, -12i8)) and not (eq s2 s3) and (cmp s0 s1).is_less and (cmp s1 s2).is_less and (cmp s3 s4).is_less:
    ok := self + 1
  let s2_dec: Maybe Shape = decode (encode s2)
  let s3_dec: Maybe Shape = decode (encode s3)
  if s2_dec.is_some and s3_dec.is_some:
    let $Just d2 = s2_dec
    let $Just d3 = s3_dec
    if eq d2 s2 and eq d3 s3:
      ok := self + 1

  // Generic data type Box a
  let b1: Box Shape = $Box { item: s2, tag: 7u8 }
  let b2: Box Shape = $Box { item: s3, tag: 7u8 }
  if eq b1 ($Box { item: $Pair (500u16, -12i8), tag: 7u8 }) and (cmp b1 b2).is_less:
    ok := self + 1
  let b_dec: Maybe (Box Shape) = decode (encode b1)
  if b_dec.is_some:
    let $Just bv = b_dec
    if eq bv b1 and hash bv == hash b1:
      ok := self + 1

  // Opaque newtype UserId
  let u1 = make_uid 42u64
  let u2 = make_uid 99u64
  if eq u1 (make_uid 42u64) and not (eq u1 u2) and hash u1 == hash 42u64 and eq (min u1 u2) u1 and eq (max u1 u2) u2:
    ok := self + 1
  let u_dec: Maybe UserId = decode (encode u2)
  if u_dec.is_some:
    let $Just uv = u_dec
    if eq uv u2:
      ok := self + 1

  // Packed bitfield with derived Eq, Hash, Ord
  let f1 = $Flags { active: true, mode: 3, priority: 10 }
  let f2 = $Flags { active: true, mode: 3, priority: 12 }
  if eq f1 ($Flags { active: true, mode: 3, priority: 10 }) and not (eq f1 f2) and (cmp f1 f2).is_less and hash f1 == hash ($Flags { active: true, mode: 3, priority: 10 }):
    ok := self + 1

  return ok
"#,
    ));
    call(&mut guest, "run_derives", Unit, U32(13));
}

#[test]
fn derives_resolve_qualified_imports() {
    let mut guest = instantiate(&strict_build(
        r#"
import * as eqm from "std/equality"
import * as hashm from "std/hash"
import * as ordm from "std/ord"
import * as codecm from "std/codec"

@[derive(eqm.Eq, hashm.Hash, ordm.Ord, codecm.Codec)]
type Pair is data = $Pair { a: U32, b: I16 }

io run_qualified (_: Unit): U32 =>
  let x = $Pair { a: 10, b: -5i16 }
  let y = $Pair { a: 10, b: 3i16 }
  let dec: Maybe Pair = codecm.decode (codecm.encode x)
  if dec.is_some:
    let $Just v = dec
    if eqm.eq v x and hashm.hash v == hashm.hash x and (ordm.cmp x y).is_less:
      return 1
  return 0
"#,
    ));
    call(&mut guest, "run_qualified", Unit, U32(1));
}
