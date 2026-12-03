import * as assert from "node:assert/strict";
import { compileAndRun, compileExpectedFailure } from "./compile_helpers.ts";

const stdRoot = new URL("../../std", import.meta.url).pathname;

Deno.test("read-only traits (Eq, Hash, Ord, Format) lift automatically across *T, #[n; T], #[k..; T], *#[T], 1.., and 0..<n", async () => {
  const source = `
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
  let p1: *Pair = freeze ($Pair { a: 3, b: 4 })
  let p2: *Pair = freeze ($Pair { a: 3, b: 4 })
  let p3: *Pair = freeze ($Pair { a: 3, b: 9 })
  let shared_eq = Eq.eq p1 p2 and not (Eq.eq p1 p3) and p1.eq p2 and same_generic p1 p2
  let shared_hash = Hash.hash p1 == Hash.hash p2
  let shared_ord = cmp_u32 (Ord.cmp p1 p3) == 0 and cmp_u32 (Ord.cmp p1 p2) == 1

  // 2. Fixed-size #[3; U32] and shared *#[U32] lift Eq, Hash, Ord, Format
  let fa: #[3; U32] = #[10, 20, 30]
  let fb: #[3; U32] = #[10, 20, 30]
  let fc: #[3; U32] = #[10, 20, 31]
  let fixed_ok = Eq.eq fa fb and not (Eq.eq fa fc) and Hash.hash fa == Hash.hash fb and
    cmp_u32 (Ord.cmp fa fc) == 0 and text.equal (Format.format fa) "[10, 20, 30]"

  let sa: *#[U32] = freeze #[7, 8]
  let sb: *#[U32] = freeze #[7, 8]
  let shared_arr_ok = Eq.eq sa sb and Hash.hash sa == Hash.hash sb and text.equal (Format.format sa) "[7, 8]"

  // 3. Non-empty #[1..; U32] lifts Eq, Hash, Ord, Format
  let ne_ok = case Array.non_empty #[5u32, 6u32] of
    $Some ne1 =>
      case Array.non_empty #[5u32, 6u32] of
        $Some ne2 => Eq.eq ne1 ne2 and Hash.hash ne1 == Hash.hash ne2 and text.equal (Format.format ne1) "[5, 6]"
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
`;

  await compileAndRun(source, (guest) => {
    assert.deepEqual(Array.from(guest.call("run", null) as Uint32Array), [1, 1, 1, 1, 1, 1]);
  }, { stdRoot });
});

Deno.test("producer/owning traits (Default, Codec) refuse unsafe lifting onto refined or non-empty types", async () => {
  await compileExpectedFailure(
    `import { Default } from "std/default"
io main (): 1.. => return Default.default ()
`,
    "missing_implementation",
    undefined,
    { stdRoot },
  );
  await compileExpectedFailure(
    `import { Default } from "std/default"
io main (): #[1..; U32] => return Default.default ()
`,
    "missing_implementation",
    undefined,
    { stdRoot },
  );
  await compileExpectedFailure(
    `import { Codec } from "std/codec"
io main (): U32 =>
  let b: #[U32] = #[]
  let dec: Maybe 1.. = Codec.decode b
  return case dec of
    $Some x => x
    $Nothing => 0
`,
    "missing_implementation",
    undefined,
    { stdRoot },
  );
});

Deno.test("mixed-operand operators work via right-operand rmul and multi-parameter std/ops traits with named output", async () => {
  const source = `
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
  let shared_m: *Mat2 = freeze m
  let shared_v: *Vec2 = freeze v2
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
`;

  await compileAndRun(source, (guest) => {
    assert.deepEqual(
      Array.from(guest.call("run", null) as Float32Array),
      [8, 8, 12, 3, 9, 7, 9, 4, 6, 7, 7, 9, 7, 10, 20, 1],
    );
  }, { stdRoot });
});

Deno.test("type rendering in diagnostics uses surface syntax (#[T], &[T], 0..<n) and omits empty open effect tails", async () => {
  const compiler = Deno.args[0] ?? new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;
  const parent = new URL("../../build", import.meta.url).pathname;
  await Deno.mkdir(parent, { recursive: true });
  const dir = await Deno.makeTempDir({ dir: parent, prefix: "squid-display-" });
  try {
    const input = `${dir}/program.sq`;
    const output = `${dir}/program.wasm`;
    await Deno.writeTextFile(
      input,
      `func f (xs: #[U32]) -> (v: &[U32]): U32 => xs.length + v.length
io main (): U32 =>
  let bad: U32 = f
  return bad
`,
    );
    const result = await new Deno.Command(compiler, {
      args: ["build", input, output, "--prelude", new URL("../../std/prelude.sq", import.meta.url).pathname],
      stdout: "piped",
      stderr: "piped",
    }).output();
    assert.equal(result.success, false);
    const text = new TextDecoder().decode(result.stdout);
    const diag = text.trim().split("\n").map((line) => JSON.parse(line)).find((r) => r.kind === "diagnostic");
    const rendered = `${diag?.message ?? ""} ${diag?.detail ?? ""}`;
    assert.match(rendered, /#\[U32\]/);
    assert.match(rendered, /&\[U32\]/);
    assert.ok(!rendered.includes("! { | ?"), `Unexpected empty open effect tail in: ${rendered}`);
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
});
