import { strict as assert } from "node:assert";
import { compileAndRun, compileExpectedFailure } from "./compile_helpers.ts";

const compiler = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;
const stdRoot = new URL("../../std", import.meta.url).pathname;

async function buildWasm(source: string): Promise<Uint8Array<ArrayBuffer>> {
  const dir = await Deno.makeTempDir({ prefix: "squid-literal-domains-" });
  const entry = `${dir}/dom.sq`;
  const wasm = `${dir}/dom.wasm`;
  try {
    await Deno.writeTextFile(entry, source);
    const result = await new Deno.Command(compiler, {
      args: [
        "build-project",
        entry,
        wasm,
        "--std-root",
        stdRoot,
        "--prelude",
        `${stdRoot}/prelude.sq`,
      ],
      stdout: "piped",
      stderr: "piped",
    }).output();
    const stderr = new TextDecoder().decode(result.stderr);
    const stdout = new TextDecoder().decode(result.stdout);
    assert.equal(stderr, "", `unexpected stderr: ${stderr}`);
    assert.equal(result.success, true, `expected build success, got: ${stdout}`);
    return await Deno.readFile(wasm);
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

Deno.test("integer literal unions, ranges, auto-refinement, and widening", async () => {
  const source = `
type Bit = 0 | 1
type Dir = 0 | 1 | 2 | 3
type Sign = -1 | 0 | 1
type Byte = 0..=255
type IdentChar = 'a'..='z' | '0'..='9' | '_'

// Unannotated functions automatically refine to literal unions!
func bit ok => if ok then 1 else 0
func sign (x: I32) => if x < 0 then -1 else if x > 0 then 1 else 0
func dir_of (flag: Bool) => if flag then 2 else 0

func expect_bit (b: 0 | 1): U32 => b
func expect_u8 (x: U8): U8 => x
func expect_u32 (x: U32): U32 => x
func expect_i32 (x: I32): I32 => x
func expect_u64 (x: U64): U64 => x
func expect_i64 (x: I64): I64 => x
func expect_range (x: 0..10): U32 => x
func expect_sign (s: Sign): I32 => s

// Exhaustive matching on integer unions and ranges without wildcard
func dir_name (d: Dir): U32 =>
  case d of
    0 => 10
    1 => 20
    2 => 30
    3 => 40

func byte_bucket (b: Byte): U32 =>
  case b of
    0..128 => 1
    128..=255 => 2

func classify_ident (c: IdentChar): U32 =>
  case c of
    'a'..='z' => 1
    '0'..='9' => 2
    '_' => 3

func sign_score (s: Sign): I32 =>
  case s of
    -1 => -10
    0 => 0
    1 => 10

io run_checks (): #[U32] =>
  let b0 = bit false
  let b1 = bit true
  // Widen 0 | 1 to U8, U32, I32, U64, I64, 0..10, and match exhaustively
  let w_u8 = expect_u8 b1
  let w_u32 = expect_u32 b1
  let w_i32 = expect_i32 b1
  let w_u64 = expect_u64 b1
  let w_i64 = expect_i64 b1
  let w_rng = expect_range b1
  let w_bit = expect_bit b1

  let s_neg = sign (-5)
  let s_zero = sign 0
  let s_pos = sign 9
  let s_sum = sign_score s_neg + sign_score s_zero + sign_score s_pos
  let s_i64: I64 = s_neg

  let d: Dir = dir_of true
  let dn = dir_name d

  let lo_b: Byte = 42
  let hi_b: Byte = 200
  let bb = byte_bucket lo_b * 10 + byte_bucket hi_b

  let ic1: IdentChar = 'm'
  let ic2: IdentChar = '7'
  let ic3: IdentChar = '_'
  let ic_code = classify_ident ic1 * 100 + classify_ident ic2 * 10 + classify_ident ic3

  // Operators on domain values unwrap to carrier seamlessly
  let arith = b1 + 41
  let other: 1 | 2 = 2
  let joined = if true then b0 else other
  let joined_u32: U32 = joined

  return #[
    if b0 == 0 and b1 == 1 then 1 else 0,
    if w_u8 == 1 and w_u32 == 1 and w_i32 == 1 and w_u64 == 1 and w_i64 == 1 and w_rng == 1 and w_bit == 1 then 1 else 0,
    if expect_sign s_neg == -1 and expect_sign s_pos == 1 and s_sum == 0 and s_i64 == -1 then 1 else 0,
    if dn == 30 then 1 else 0,
    if bb == 12 then 1 else 0,
    if ic_code == 123 then 1 else 0,
    if arith == 42 and joined_u32 == 0 then 1 else 0,
  ]
`;

  await compileAndRun(source, (guest) => {
    const res = guest.call("run_checks", null) as Uint32Array;
    assert.deepEqual(Array.from(res), [1, 1, 1, 1, 1, 1, 1]);
  });
});

Deno.test("string literal unions, exhaustive matching, auto-refinement, equality, and Text widening", async () => {
  const source = `
type ReadWrite = "GET" | "POST"
type Method = "GET" | "POST" | "DELETE"

// Unannotated function automatically refines to "GET" | "POST"
func pick_method (write: Bool) =>
  if write then "POST" else "GET"

// Exhaustive match without wildcard (compiles to br_table on compact tag!)
func status_code (m: Method): U32 =>
  case m of
    "GET" => 200
    "POST" => 201
    "DELETE" => 204

func accept_method (m: Method): U32 => status_code m

func text_len (t: Text): U32 => t.length

func match_text (t: Text): U32 =>
  case t of
    "alpha" => 1
    "beta" => 2
    _ => 9

io run_string_checks (): #[U32] =>
  let m1 = pick_method false
  let m2 = pick_method true
  let m3: Method = "DELETE"

  // Subset widening: "GET" | "POST" -> "GET" | "POST" | "DELETE"
  let c1 = accept_method m1
  let c2 = accept_method m2
  let c3 = accept_method m3

  // Equality (both sides)
  let eq1 = m1 == "GET"
  let eq2 = "POST" == m2
  let ne1 = m1 != m2
  let cross_eq = m2 == m3

  // Widening to Text and .to_text
  let t1: Text = m1
  let t2 = m2.to_text
  let t3 = m3.to_text
  let len_ok = text_len m1 == 3 and t1.length == 3 and t2.length == 4 and t3.length == 6

  // String pattern matching on plain Text
  let pt1 = match_text "alpha"
  let pt2 = match_text "beta"
  let pt3 = match_text "gamma"

  return #[
    if c1 == 200 and c2 == 201 and c3 == 204 then 1 else 0,
    if eq1 and eq2 and ne1 and not cross_eq then 1 else 0,
    if len_ok then 1 else 0,
    if pt1 == 1 and pt2 == 2 and pt3 == 9 then 1 else 0,
  ]
`;

  await compileAndRun(source, (guest) => {
    const res = guest.call("run_string_checks", null) as Uint32Array;
    assert.deepEqual(Array.from(res), [1, 1, 1, 1]);
  });
});

Deno.test("literal domains and ranges prove array bounds with zero Wasm traps", async () => {
  const source = `
func bit (ok: Bool) => if ok then 1 else 0

func quadrant (q: 0..4) -> (t: #[4; F32]): F32 => t[q]

func shifted (q: 0..4) -> (t: #[5; U32]): U32 => t[q + 1]

io test_bounds (ok: Bool): U32 =>
  let pair: #[2; U32] = #[11, 29]
  let a = pair[bit ok]
  let quads: #[4; F32] = #[1.0, 2.0, 3.0, 4.0]
  let q: 0..4 = if ok then 3 else 0
  let f = quadrant q quads
  let five: #[5; U32] = #[10, 20, 30, 40, 50]
  let s = shifted q five
  return a + f.to_u32 + s
`;

  // 1. Verify runtime correctness
  await compileAndRun(source, (guest) => {
    // ok=false: pair[0]=11, quads[0]=1, five[1]=20 => 32
    assert.equal(guest.call("test_bounds", false), 32);
    // ok=true: pair[1]=29, quads[3]=4, five[4]=50 => 83
    assert.equal(guest.call("test_bounds", true), 83);
  });

  // 2. Verify zero bounds-check traps (`i32.ge_u; if unreachable`) in generated Wasm
  const wasm = await buildWasm(source);
  const watProc = await new Deno.Command("wasm2wat", {
    args: ["-"],
    stdin: "piped",
    stdout: "piped",
    stderr: "piped",
  }).spawn();
  const writer = watProc.stdin.getWriter();
  await writer.write(wasm);
  await writer.close();
  const watOut = await watProc.output();
  if (watOut.success) {
    const wat = new TextDecoder().decode(watOut.stdout);
    const fnBodies = wat.split("(func ");
    for (const body of fnBodies) {
      if (body.includes("test_bounds") || body.includes("quadrant") || body.includes("shifted")) {
        assert.equal(
          body.includes("i32.ge_u\n          if"),
          false,
          `expected zero index bounds checks in proven domain-indexed function:\n${body}`,
        );
      }
    }
  }
});

Deno.test("literal domain diagnostics reject invalid members, narrowing, empty ranges, mixed unions, and non-exhaustive matches", async () => {
  // Out-of-domain integer literal
  await compileExpectedFailure(
    `io bad (): U32 =>
  let x: 0 | 1 = 2
  return x`,
    "type_mismatch",
  );

  // Narrowing general U32 into 0 | 1
  await compileExpectedFailure(
    `io bad (x: U32): U32 =>
  let b: 0 | 1 = x
  return b`,
    "type_mismatch",
  );

  // Wrong subset 1 | 2 into 0 | 1
  await compileExpectedFailure(
    `func f (x: 1 | 2): 0 | 1 => x
io main (): U32 => return f 1`,
    "type_mismatch",
  );

  // Negative domain into unsigned scalar U8
  await compileExpectedFailure(
    `func f (x: -1 | 0): U8 => x
io main (): U8 => return f 0`,
    "type_mismatch",
  );

  // Invalid string member in string union
  await compileExpectedFailure(
    `io bad (): U32 =>
  let m: "GET" | "POST" = "PUT"
  return 0`,
    "type_mismatch",
  );

  // Typo in equality against string union
  await compileExpectedFailure(
    `func f (m: "GET" | "POST"): Bool => m == "GOT"
io main (): Bool => return f "GET"`,
    "type_mismatch",
  );

  // Empty exclusive range 5..5
  await compileExpectedFailure(
    `func f (x: 5..5): U32 => x
io main (): U32 => return 0`,
    "integer_range",
  );

  // Empty inclusive range 5..=3
  await compileExpectedFailure(
    `func f (x: 5..=3): U32 => x
io main (): U32 => return 0`,
    "integer_range",
  );

  // Mixed integer + string union
  await compileExpectedFailure(
    `func f (x: 1 | "a"): U32 => 0
io main (): U32 => return 0`,
    "unsupported_type",
  );

  // Non-exhaustive match on integer literal union
  await compileExpectedFailure(
    `func f (x: 0 | 1 | 2): U32 =>
  case x of
    0 => 1
    1 => 2
io main (): U32 => return f 0`,
    "non_exhaustive_match",
  );

  // Non-exhaustive match on range (gap at 128)
  await compileExpectedFailure(
    `func f (x: 0..=255): U32 =>
  case x of
    0..128 => 1
    129..=255 => 2
io main (): U32 => return f 0`,
    "non_exhaustive_match",
  );

  // Non-exhaustive match on string literal union
  await compileExpectedFailure(
    `func f (m: "GET" | "POST" | "DELETE"): U32 =>
  case m of
    "GET" => 1
    "POST" => 2
io main (): U32 => return f "GET"`,
    "non_exhaustive_match",
  );
});
