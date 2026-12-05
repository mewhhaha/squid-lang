use squid_cli::test_harness::{AbiValue::Unit, BuildOptions, compile_source};

use super::helpers::{assert_float_array, call, reject, run, words};

#[test]
fn read_only_traits_lift_over_storage_and_refinements() {
    let mut guest = run(r#"
import { Eq } from "std/equality"
import { Hash } from "std/hash"
import { Ord, Ordering } from "std/ord"
import { Format } from "std/text"
import * as text from "std/text"

@[derive(Eq, Hash, Ord)]
type Pair is data = $Pair { a: U32, b: U32 }

func same_generic (x: t) -> (y: t): Bool where { Eq t } => Eq.eq x y

func cmp_u32 (o: Ordering): U32 =>
  if o.is_less then 0 else if o.is_equal then 1 else 2

io run (_: Unit): #[U32] =>
  // 1. Shared *T lifts Eq, Hash, Ord (via Trait.method, generic where, and postfix .method)
  let p1: *Pair = @freeze ($Pair { a: 3, b: 4 })
  let p2: *Pair = @freeze ($Pair { a: 3, b: 4 })
  let p3: *Pair = @freeze ($Pair { a: 3, b: 9 })
  let shared_eq = Eq.eq p1 p2 and not (Eq.eq p1 p3) and p1.eq p2 and same_generic p1 p2
  let shared_hash = Hash.hash p1 == Hash.hash p2
  let shared_ord = cmp_u32 (Ord.cmp p1 p3) == 0 and cmp_u32 (Ord.cmp p1 p2) == 1

  // 2. Fixed-size #[3; U32] and shared *#[U32] lift Eq, Hash, Ord, Format
  let fa: #[3; U32] = #[10, 20, 30]
  let fb: #[3; U32] = #[10, 20, 30]
  let fc: #[3; U32] = #[10, 20, 31]
  let fixed_ok = Eq.eq fa fb and not (Eq.eq fa fc) and Hash.hash fa == Hash.hash fb and
    cmp_u32 (Ord.cmp fa fc) == 0 and text.equal (Format.format fa) "[10, 20, 30]"

  let sa: *#[U32] = @freeze #[7, 8]
  let sb: *#[U32] = @freeze #[7, 8]
  let shared_arr_ok = Eq.eq sa sb and Hash.hash sa == Hash.hash sb and text.equal (Format.format sa) "[7, 8]"

  // 3. Non-empty #[1..; U32] lifts Eq, Hash, Ord, Format
  let ne_ok = case Array.non_empty #[5u32, 6u32] of
    $Just ne1 =>
      case Array.non_empty #[5u32, 6u32] of
        $Just ne2 => Eq.eq ne1 ne2 and Hash.hash ne1 == Hash.hash ne2 and text.equal (Format.format ne1) "[5, 6]"
        $Nothing => false
    $Nothing => false

  // 4. Open-ended integer domain 1.. lifts Eq, Hash, Ord, Format and still widens == against scalars
  let nz1: 1.. = 42
  let nz2: 1.. = 42
  let nz3: 1.. = 99
  let cmp_dom: -1i32..=1i32 = 0i32
  let dom_ok = Eq.eq nz1 nz2 and Hash.hash nz1 == Hash.hash nz2 and cmp_u32 (Ord.cmp nz1 nz3) == 0 and text.equal (Format.format nz1) "42" and cmp_dom == 0i32 and nz1 == 42u32

  // 5. Bounded index 0..<n lifts Eq, Hash, Ord, Format and compares directly with U32
  let idx_ok = do:
    let xs: #[4; U32] = #[1, 2, 3, 4]
    let i1: 0..<4 = 1
    let i2: 0..<4 = 1
    let i3: 0..<4 = 3
    break Eq.eq i1 i2 and Hash.hash i1 == Hash.hash i2 and cmp_u32 (Ord.cmp i1 i3) == 0 and text.equal (Format.format i1) "1" and xs[i1] == 2 and i1 == 1u32

  return #[
    if shared_eq and shared_hash and shared_ord then 1 else 0,
    if fixed_ok then 1 else 0,
    if shared_arr_ok then 1 else 0,
    if ne_ok then 1 else 0,
    if dom_ok then 1 else 0,
    if idx_ok then 1 else 0,
  ]
"#);
    call(&mut guest, "run", Unit, words([1, 1, 1, 1, 1, 1]));
}

#[test]
fn default_and_codec_refuse_unsafe_lifting() {
    for source in [
        r#"import { Default } from "std/default"
io main (): 1.. => return Default.default ()
"#,
        r#"import { Default } from "std/default"
io main (): #[1..; U32] => return Default.default ()
"#,
        r#"import { Codec } from "std/codec"
io main (): U32 =>
  let b: #[U32] = #[]
  let dec: Maybe 1.. = Codec.decode b
  return case dec of
    $Just x => x
    $Nothing => 0
"#,
    ] {
        reject(source, "missing_implementation");
    }
}

#[test]
fn reverse_and_multi_parameter_operator_dispatch() {
    let mut guest = run(r#"
import { Vec2, Vec3 } from "std/vector"
import { Add, Sub, Mul } from "std/ops"
import { Eq } from "std/equality"

type Mat2 is data = $Mat2 { a: F32, b: F32, c: F32, d: F32 }

type Point2 is data = $Point2 { x: F32, y: F32 }

@[derive(Eq)]
type TagPair is data = $TagPair { id: U32, label: String }

// Simultaneous multi-operand Mul implementations on Mat2 and Vec2
const Mat2.MulVec2: Mul [Mat2, Vec2] { output: Vec2 } = {
  mul: func m -> v => $Vec2 { x: m.a * v.x + m.b * v.y, y: m.c * v.x + m.d * v.y },
}

const Mat2.MulF32: Mul [Mat2, F32] { output: Mat2 } = {
  mul: func m -> s => $Mat2 { a: m.a * s, b: m.b * s, c: m.c * s, d: m.d * s },
}

const F32.MulMat2: Mul [F32, Mat2] { output: Mat2 } = {
  mul: func s -> m => $Mat2 { a: s * m.a, b: s * m.b, c: s * m.c, d: s * m.d },
}

// Affine Point - Point -> Vec2 and Point + Vec2 -> Point
const Point2.SubPoint2: Sub [Point2, Point2] { output: Vec2 } = {
  sub: func p -> q => $Vec2 { x: p.x - q.x, y: p.y - q.y },
}

const Point2.AddVec2: Add [Point2, Vec2] { output: Point2 } = {
  add: func p -> v => $Point2 { x: p.x + v.x, y: p.y + v.y },
}

// Generic mixed-operand function using Mul [a, b] { output: out }
func apply_mul (x: a) -> (y: b): out where { Mul [a, b] { output: out } } => x * y

io run (_: Unit): #[F32] =>
  // 1. Built-in Vec2 / Vec3 both v * s and s * v (without even needing std/ops!)
  let v2 = $Vec2 { x: 2.0, y: 3.0 }
  let v2_r = v2 * 4.0
  let v2_l = 4.0 * v2
  let v3 = $Vec3 { x: 1.0, y: 2.0, z: 3.0 }
  let v3_l = 3.0 * v3

  // 2. Multi-operand traits with associated output: Mat2 * Vec2, Mat2 * F32, F32 * Mat2
  let m = $Mat2 { a: 2.0, b: 1.0, c: 0.0, d: 3.0 }
  let mv = m * v2
  let ms = m * 2.0
  let sm = 2.0 * m
  let gen_mv = apply_mul m v2

  // 3. Combined trait lifting + mixed-operand trait: (*Mat2) * (*Vec2)
  let shared_m: *Mat2 = @freeze m
  let shared_v: *Vec2 = @freeze v2
  let shared_mv = shared_m * shared_v

  // 4. Affine Point2 - Point2 -> Vec2 and Point2 + Vec2 -> Point2
  let p1 = $Point2 { x: 10.0, y: 20.0 }
  let p2 = $Point2 { x: 3.0, y: 5.0 }
  let delta = p1 - p2
  let p3 = p2 + delta

  // 5. Derived Eq enables == operator on user structs
  let t1 = $TagPair { id: 7, label: "ok" }
  let t2 = $TagPair { id: 7, label: "ok" }
  let eq_ok = if t1 == t2 then 1.0 else 0.0

  return #[
    v2_r.x, v2_l.x, v2_l.y,
    v3_l.x, v3_l.z,
    mv.x, mv.y,
    ms.a, sm.d,
    gen_mv.x,
    shared_mv.x, shared_mv.y,
    delta.x, p3.x, p3.y,
    eq_ok,
  ]
"#);
    assert_float_array(
        guest.call("run", Unit).unwrap(),
        &[
            8.0, 8.0, 12.0, 3.0, 9.0, 7.0, 9.0, 4.0, 6.0, 7.0, 7.0, 9.0, 7.0, 10.0, 20.0, 1.0,
        ],
    );
}

#[test]
fn diagnostic_type_rendering_preserves_surface_syntax() {
    let result = compile_source(
        r#"func f (xs: #[U32]) -> (v: &[U32]): U32 => xs.length + v.length
io main (): U32 =>
  let bad: U32 = f
  return bad
"#,
        &BuildOptions::default(),
    )
    .unwrap();
    assert!(!result.ok && result.wasm.is_none());
    let diagnostic = result.diagnostics.first().unwrap();
    let rendered = format!(
        "{} {}",
        diagnostic.message,
        diagnostic
            .raw
            .get("detail")
            .and_then(|v| v.as_str())
            .unwrap_or_default()
    );
    assert!(rendered.contains("#[U32]"), "{rendered}");
    assert!(rendered.contains("&[U32]"), "{rendered}");
    assert!(!rendered.contains("! { | ?"), "{rendered}");
}
