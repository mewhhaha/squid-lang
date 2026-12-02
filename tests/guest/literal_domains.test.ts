import { strict as assert } from "node:assert";
import { createProjectCompiler } from "../../host/project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";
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

Deno.test("fixed-length Array.create and independent _ partial type wildcards", async () => {
  const source = `
func size () => 16

func take_fixed (xs: #[4; Text]): U32 => xs.length

io main (): U32 =>
  let a: #[16; _] = Array.create 16 10
  let b: #[16; U8] = Array.create 16 10
  let c: #[_; U32] = Array.create 16 10
  let d: #[_; _] = Array.create 16 10
  let n: 16 = 16
  let e: #[16; _] = Array.create n 10
  let f: #[_; _] = Array.create n 10
  let g: #[_; U32] = Array.create (size ()) 10
  let p: (_, _) = (1, "hi")
  let (p0, _) = p
  let r: Result [_, Text] = $Ok 42
  let from_fn = take_fixed (Array.create 4 "ok")
  let ok_val = case r of
    $Ok v => v
    $Err _ => 0
  return a[15] + b[15].to_u32 + c[15] + d[15] + e[15] + f[15] + g[15] + p0 + ok_val + from_fn
`;
  await compileAndRun(source, (guest) => {
    assert.equal(guest.call("main", null), 117);
  });

  // Also verify `--require-index-proofs` proves every `[15]` access on the fixed-length arrays
  const dir = await Deno.makeTempDir({ prefix: "squid-fixed-create-" });
  const entry = `${dir}/fixed.sq`;
  try {
    await Deno.writeTextFile(entry, source);
    const chk = await new Deno.Command(compiler, {
      args: [
        "check-project",
        entry,
        "--std-root",
        stdRoot,
        "--prelude",
        `${stdRoot}/prelude.sq`,
        "--require-index-proofs",
      ],
      stdout: "piped",
      stderr: "piped",
    }).output();
    assert.equal(
      chk.success,
      true,
      `expected --require-index-proofs success, got: ${new TextDecoder().decode(chk.stdout)}`,
    );
  } finally {
    await Deno.remove(dir, { recursive: true });
  }

  // Length mismatch in Array.create -> #[10; _]
  await compileExpectedFailure(
    `io bad (): U32 =>
  let xs: #[10; _] = Array.create 1000 10
  return xs[0]`,
    "type_mismatch",
  );

  // Runtime U32 count cannot produce fixed-length #[1000; _]
  await compileExpectedFailure(
    `io bad (n: U32): U32 =>
  let xs: #[1000; _] = Array.create n 10
  return xs[0]`,
    "type_mismatch",
  );

  // Wildcard `_` is rejected in nominal type declarations
  await compileExpectedFailure(
    `type Bad = _
io main (): U32 => 0`,
    "unsupported_type",
  );
});

Deno.test("automatic range propagation (%, &, for-range, const N + #[N; T], trailing_zeros) and stdlib domains", async () => {
  const source = `
import * as sort from "std/sort"
import * as bytes from "std/bytes"
import * as bigint from "std/bigint"

const N = 8
type Row = #[N; U32]

io main (x: U32): U32 =>
  let lut: #[16; U32] = Array.create 16 1
  let hex_digit = lut[x & 15]

  let ring: #[6; U32] = #[10, 20, 30, 40, 50, 60]
  let rem_val = ring[x % 6]

  let mod3 = case x % 3 of
    0 => 1
    1 => 2
    2 => 3

  let row: Row = Array.create N 5
  let row_sum = 0
  for i in 0..N:
    row_sum := self + row[i]

  let rec: { row: #[4; Text] } = { row: Array.create 4 "hi" }

  let tz_lut: #[33; U32] = Array.create 33 2
  let tz_val = tz_lut[bytes.first_mask_bit x]

  let ord_score = case sort.compare x 10 of
    -1 => 100
    0 => 200
    1 => 300

  let bi_score = case bigint.cmp (bigint.from_u64 1) (bigint.from_u64 2) of
    -1 => 7
    0 => 8
    1 => 9

  return hex_digit + rem_val + mod3 + row_sum + rec.row.length + tz_val + ord_score + bi_score
`;
  await compileAndRun(
    source,
    (guest) => {
      // x = 10: hex_digit=1, ring[10%6=4]=50, mod3(10%3=1)=2, row_sum=8*5=40, rec.row.length=4, tz_val=2, ord_score(10==10)=200, bi_score(1<2)=7
      assert.equal(guest.call("main", 10), 1 + 50 + 2 + 40 + 4 + 2 + 200 + 7);
    },
    { stdRoot },
  );

  // Verify --require-index-proofs proves every single array index (`& 15`, `% 6`, `0..N`, `first_mask_bit`)!
  const dir = await Deno.makeTempDir({ prefix: "squid-auto-ranges-" });
  const entry = `${dir}/auto.sq`;
  try {
    await Deno.writeTextFile(entry, source);
    const chk = await new Deno.Command(compiler, {
      args: [
        "check-project",
        entry,
        "--std-root",
        stdRoot,
        "--prelude",
        `${stdRoot}/prelude.sq`,
        "--require-index-proofs",
      ],
      stdout: "piped",
      stderr: "piped",
    }).output();
    assert.equal(
      chk.success,
      true,
      `expected --require-index-proofs success, got: ${new TextDecoder().decode(chk.stdout)}`,
    );
  } finally {
    await Deno.remove(dir, { recursive: true });
  }

  // Out-of-range places for bytes.append_f64_fixed (0..=12) rejected at compile time
  await compileExpectedFailure(
    `import * as bytes from "std/bytes"
io bad (): U32 =>
  let b = bytes.append_f64_fixed 13 1.5 (bytes.builder ())
  return b.length`,
    "type_mismatch",
    undefined,
    { stdRoot },
  );
});

Deno.test("lowering optimizations: scalar niches, sub-word packing, signed/exhaustive br_table, singleton/nonneg div, and fixed-length folding", async () => {
  const source = `
type Tag6 = 0..=6
type Sign = -1 | 0 | 1
type Small16 = 0..=1000
type Method = "GET" | "POST" | "DELETE"
type Packet = { version: 7, tag: Tag6, sign: Sign, port: Small16, method: Method }

// 1. Scalar-domain niches in 2-variant sums (Maybe Tag6, Maybe Sign, Maybe Method, Maybe Small16, Maybe Bool)
func sum_maybe_tags (xs: Array (Maybe Tag6)): U32 =>
  let total = 0u32
  for x in xs:
    let delta: U32 = case x of
      $Nothing => 100
      $Some v => v
    total := total + delta
  return total

func sum_maybe_signs (xs: Array (Maybe Sign)): I32 =>
  let total = 0i32
  for x in xs:
    let delta: I32 = case x of
      $Nothing => 100
      $Some s => s
    total := total + delta
  return total

func sum_maybe_methods (xs: Array (Maybe Method)): U32 =>
  let total = 0u32
  for x in xs:
    let delta: U32 = case x of
      $Nothing => 1
      $Some m =>
        case m of
          "GET" => 10
          "POST" => 20
          "DELETE" => 30
    total := total + delta
  return total

func sum_maybe_16 (xs: Array (Maybe Small16)): U32 =>
  let total = 0u32
  for x in xs:
    let delta: U32 = case x of
      $Nothing => 1
      $Some v => v
    total := total + delta
  return total

func count_maybe_bool (xs: Array (Maybe Bool)): U32 =>
  let total = 0u32
  for x in xs:
    let delta: U32 = case x of
      $Nothing => 100
      $Some true => 10
      $Some false => 1
    total := total + delta
  return total

// 2. Signed & range exhaustive br_table without trap
func sign_switch (s: Sign): I32 =>
  case s of
    -1 => -11
    0 => 22
    1 => 33

func range_switch (t: Tag6): U32 =>
  case t of
    0..=2 => 10
    3..=5 => 20
    6 => 30

// 3. Singleton constant propagation & non-negative signed division
func div_singleton (d: 1000) -> (x: U32): U32 => x / d

func div_nonneg_signed (x: 0..=1000i32) -> (d: 1..=100i32): I32 => x / d

func div_nonneg_const (x: 0..=1000i32): I32 => x / 10i32

func loop_nonzero_div (n: U32) -> (d: 1..=100): U32 =>
  let acc = 0u32
  for i in 0..n:
    acc := acc + (i / d)
  return acc

// 4. Fixed-length .length folding & small Array.create unrolling / scalar packing
const N = 8

func fixed_len (a: #[N; U32]): U32 => a.length

func small_fill_sum (v: U32): U32 =>
  let a: #[4; U32] = Array.create 4 v
  return a[0] + a[1] + a[2] + a[3]

func packed_dom_local (): U32 =>
  let v5: Tag6 = 5
  let a: #[N; Tag6] = Array.create N v5
  let v1: Tag6 = 1
  let v6: Tag6 = 6
  a[2] := v1
  a[7] := v6
  return a[0] + a[2] + a[7]

func some_tag (v: Tag6): Maybe Tag6 => $Some v
func some_sign (v: Sign): Maybe Sign => $Some v
func some_method (v: Method): Maybe Method => $Some v
func some_16 (v: Small16): Maybe Small16 => $Some v

io test_all (x: U32): #[U32] =>
  let mt: Array (Maybe Tag6) = #[$Nothing, some_tag 0, some_tag 6, $Nothing, some_tag 3]
  let ms: Array (Maybe Sign) = #[$Nothing, some_sign (-1), some_sign 0, some_sign 1]
  let mm: Array (Maybe Method) = #[$Nothing, some_method "GET", some_method "POST", some_method "DELETE"]
  let m16: Array (Maybe Small16) = #[$Nothing, some_16 0, some_16 1000]
  let mb: Array (Maybe Bool) = #[$Nothing, $Some false, $Some true]

  // Packed array of scalar-niche Maybe Tag6
  let pmt: %[Maybe Tag6] = %[$Nothing, some_tag 2, some_tag 5]
  let pmt_sum = 0u32
  for e in pmt:
    let delta: U32 = case e of
      $Nothing => 50
      $Some v => v
    pmt_sum := pmt_sum + delta

  // Record with 0-byte singleton field + 1B/2B domain fields inside an Array
  let pkts: Array Packet = #[
    { version: 7, tag: 4, sign: -1, port: 808, method: "POST" },
    { version: 7, tag: 6, sign: 1, port: 443, method: "DELETE" },
  ]
  let p0 = pkts[0]
  let p1 = pkts[1]
  let pkt_ok = p0.version == 7 and p0.tag == 4 and p0.sign == -1 and p0.port == 808 and p0.method == "POST" and
    p1.version == 7 and p1.tag == 6 and p1.sign == 1 and p1.port == 443 and p1.method == "DELETE"

  let s_res = sign_switch (-1) + sign_switch 0 + sign_switch 1
  let r_res = range_switch 1 + range_switch 4 + range_switch 6

  let d1 = div_singleton 1000 x
  let d2 = div_nonneg_signed 987i32 10i32
  let d3 = div_nonneg_const 987i32
  let d4 = loop_nonzero_div 10 3

  let fa: #[N; U32] = Array.create N 1
  let fl = fixed_len fa
  let sf = small_fill_sum 7
  let pd = packed_dom_local ()

  return #[
    sum_maybe_tags mt,
    (sum_maybe_signs ms).to_u32,
    sum_maybe_methods mm,
    sum_maybe_16 m16,
    count_maybe_bool mb,
    pmt_sum,
    if pkt_ok then 1 else 0,
    s_res.to_u32,
    r_res,
    d1,
    d2.to_u32,
    d3.to_u32,
    d4,
    fl,
    sf,
    pd,
  ]
`;

  await compileAndRun(source, (guest) => {
    const res = guest.call("test_all", 34567) as Uint32Array;
    assert.deepEqual(Array.from(res), [
      209, // 100 + 0 + 6 + 100 + 3
      100, // 100 + (-1) + 0 + 1
      61, // 1 + 10 + 20 + 30
      1001, // 1 + 0 + 1000
      111, // 100 + 1 + 10
      57, // 50 + 2 + 5
      1, // pkt_ok
      44, // -11 + 22 + 33
      60, // 10 + 20 + 30
      34, // 34567 / 1000
      98, // 987 / 10
      98, // 987 / 10
      12, // sum_{i=0..9} (i / 3) = 0+0+0+1+1+1+2+2+2+3
      8, // fixed_len
      28, // 4 * 7
      12, // 5 + 1 + 6
    ]);
  });

  // Verify Wasm-level codegen properties with wasm2wat!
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
    // 1. Sub-word loads & stores emitted for packed domains and scalar niches
    assert.equal(wat.includes("i32.load8_u"), true, "expected i32.load8_u for 1-byte unsigned domain / niche");
    assert.equal(wat.includes("i32.load8_s"), true, "expected i32.load8_s for 1-byte signed domain / niche");
    assert.equal(wat.includes("i32.load16_u"), true, "expected i32.load16_u for 2-byte domain / niche");
    assert.equal(wat.includes("i32.store8"), true, "expected i32.store8 for 1-byte domain / niche");
    assert.equal(wat.includes("i32.store16"), true, "expected i32.store16 for 2-byte domain / niche");
    // 2. br_table emitted for signed / range domain switches
    assert.equal(wat.includes("br_table"), true, "expected br_table for signed / range domain switches");
    // 3. No i32.div_s anywhere (non-negative signed div uses i32.div_u / reciprocal multiply!)
    assert.equal(wat.includes("i32.div_s"), false, "expected zero i32.div_s when operands are non-negative signed domains");
  }
});

Deno.test("extended domain machinery: contextual propagation, flow narrowing, interval arithmetic, @domain.check, length arithmetic, domain for-loops, advanced niches, and bit-packed %[T]", async () => {
  const source = `
type Tag6 = 0..=6
type Nibble = 0..=15
type TwoBit = 0..=3
type Bit = 0 | 1
type Method = "GET" | "POST" | "DELETE"
type Entity = { tag: Tag6, x: F32, y: F32 }

type Status is data = $Ok (0..=127) | $Err (-128..= -1)
type Band is data = $Low (0..=100) | $High (101..=200)

const ROWS = 3
const COLS = 4
type Grid = #[ROWS * COLS; U32]
type Padded = #[ROWS + 1; U32]
type HalfCols = #[COLS / 2; U32]
type Reduced = #[COLS - 1; U32]

// 1. Contextual propagation into $Some / collections / Array.create
func ctx_fill (): U32 =>
  let a: #[4; Tag6] = Array.create 4 5
  return a[0] + a[3]

// 2. Control-flow narrowing (if guards, early return, signed nonneg div, StrDomain)
func guard_tag (x: U32): U32 =>
  if x <= 6:
    let t: Tag6 = x
    return t + 10
  return 99

func early_return_div (x: I32) -> (d: I32): I32 =>
  if x < 0i32:
    return 0i32
  if d <= 0i32:
    return 0i32
  return x / d

func narrow_method (m: Method): U32 =>
  if m == "GET":
    return 1
  return case m of
    "POST" => 2
    "DELETE" => 3

// 3. Interval arithmetic
func grid_lookup (g: #[16; U32]) -> (r: 0..4) -> (c: 0..4): U32 =>
  let idx: 0..16 = r * 4 + c
  return g[idx]

func clamp_tag (x: U32): Tag6 =>
  if x < 6 then x else 6

func high_nibble (b: 0..=255): Nibble => b >> 4

// 4. @domain.check
func parse_tag (x: U32): Maybe Tag6 => @domain.check x
func parse_method (s: Text): Maybe Method => @domain.check s

// 5. Domain-bounded for-loops
func sum_all_tags (): U32 =>
  let lut: #[7; U32] = #[10, 20, 30, 40, 50, 60, 70]
  let acc = 0u32
  for c in Tag6:
    acc := acc + lut[c]
  return acc

func count_all_methods (): U32 =>
  let acc = 0u32
  for m in Method:
    let v: U32 = case m of
      "GET" => 1
      "POST" => 10
      "DELETE" => 100
    acc := acc + v
  return acc

// 6. Nested niche, record-field niche, disjoint-domain sum niche
func sum_nested_maybe (xs: Array (Maybe (Maybe Tag6))): U32 =>
  let acc = 0u32
  for e in xs:
    let v: U32 = case e of
      $Nothing => 1000
      $Some inner => case inner of
        $Nothing => 100
        $Some t => t
    acc := acc + v
  return acc

func sum_nested_bool (xs: Array (Maybe (Maybe Bool))): U32 =>
  let acc = 0u32
  for e in xs:
    let v: U32 = case e of
      $Nothing => 1000
      $Some inner => case inner of
        $Nothing => 100
        $Some b => if b then 10 else 1
    acc := acc + v
  return acc

func sum_entities (xs: Array (Maybe Entity)): U32 =>
  let acc = 0u32
  for e in xs:
    let v: U32 = case e of
      $Nothing => 500
      $Some ent => ent.tag + ent.x.to_u32 + ent.y.to_u32
    acc := acc + v
  return acc

func sum_statuses (xs: Array Status): I32 =>
  let acc = 0i32
  for s in xs:
    let v: I32 = case s of
      $Ok code => code.to_i32
      $Err err => err * 10i32
    acc := acc + v
  return acc

func sum_bands (xs: Array Band): U32 =>
  let acc = 0u32
  for b in xs:
    let v: U32 = case b of
      $Low lo => lo
      $High hi => hi + 1000
    acc := acc + v
  return acc

// 7. Bit-packed %[T] (1-bit, 2-bit, 4-bit)
func test_bitpacked (): U32 =>
  let bits: %[Bool] = %[true, false, true, true, false, false, true, false, true]
  for i in 0u32..40u32:
    bits := bits.push (i % 3 == 0)
  let (bits2, popped_b) = bits.pop
  let true_cnt = 0u32
  for b in bits2:
    if b:
      true_cnt := true_cnt + 1

  let twobits: %[TwoBit] = %[]
  for i in 0u32..32u32:
    let v: TwoBit = i & 3
    twobits := twobits.push v
  let tb_sum = 0u32
  for v in twobits:
    tb_sum := tb_sum + v

  let nibs: %[Nibble] = %[]
  for i in 0u32..25u32:
    let v: Nibble = i & 15
    nibs := nibs.push v
  let (nibs2, nib_pop) = nibs.pop
  let nib_sum = 0u32
  for v in nibs2:
    nib_sum := nib_sum + v

  let mbp: %[Maybe Bool] = %[$Nothing, $Some false, $Some true, $Nothing, $Some true]
  let mb_sum = 0u32
  for e in mbp:
    let d: U32 = case e of
      $Nothing => 100
      $Some b => if b then 10 else 1
    mb_sum := mb_sum + d

  let pm: %[Method] = %["GET", "POST", "DELETE", "GET"]
  let pm_pat = case pm of
    [first, ..., last] => (if first == "GET" then 1 else 0) + (if last == "GET" then 1 else 0)
    _ => 0

  return true_cnt + (if popped_b then 1000 else 0) + tb_sum + nib_pop + nib_sum + mb_sum + pm_pat

io test_extended (): #[U32] =>
  // Contextual $Some in arrays
  let mt: Array (Maybe Tag6) = #[$Nothing, $Some 0, $Some 6]
  let mt_ok = case mt[1] of
    $Some v => v + (case mt[2] of
      $Some w => w
      $Nothing => 0)
    $Nothing => 0
  let mm: Array (Maybe Method) = #[$Nothing, $Some "GET", $Some "DELETE"]
  let mm_ok = case mm[2] of
    $Some m => narrow_method m
    $Nothing => 0

  // Length arithmetic
  let g: Grid = Array.create 12 1
  let p: Padded = Array.create 4 2
  let hc: HalfCols = Array.create 2 3
  let red: Reduced = Array.create 3 4
  let len_sum = g.length + p.length + hc.length + red.length

  // Interval arithmetic
  let g16: #[16; U32] = #[0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
  let gl = grid_lookup g16 2 3
  let ct = clamp_tag 100 + clamp_tag 4
  let hn = high_nibble 0xab

  // @domain.check
  let c1: U32 = case parse_tag 5 of
    $Some t => t
    $Nothing => 99
  let c2: U32 = case parse_tag 99 of
    $Some t => t
    $Nothing => 88
  let c3: U32 = case parse_method "POST" of
    $Some m => narrow_method m
    $Nothing => 99
  let c4: U32 = case parse_method "PATCH" of
    $Some m => narrow_method m
    $Nothing => 77

  // Advanced niches
  let nm: Array (Maybe (Maybe Tag6)) = #[$Nothing, $Some $Nothing, $Some ($Some 0), $Some ($Some 6)]
  let nb: Array (Maybe (Maybe Bool)) = #[$Nothing, $Some $Nothing, $Some ($Some false), $Some ($Some true)]
  let ents: Array (Maybe Entity) = #[$Nothing, $Some ({ tag: 3, x: 10.0, y: 20.0 }), $Some ({ tag: 6, x: 1.0, y: 2.0 })]
  let stats: Array Status = #[$Ok 100, $Err (-5), $Ok 0, $Err (-1)]
  let bands: Array Band = #[$Low 0, $Low 100, $High 101, $High 200]

  return #[
    ctx_fill (),
    mt_ok,
    mm_ok,
    guard_tag 4 + guard_tag 10,
    (early_return_div 99i32 7i32).to_u32,
    narrow_method "GET" + narrow_method "POST" + narrow_method "DELETE",
    len_sum,
    gl,
    ct,
    hn,
    c1 + c2 + c3 + c4,
    sum_all_tags (),
    count_all_methods (),
    sum_nested_maybe nm,
    sum_nested_bool nb,
    sum_entities ents,
    (sum_statuses stats).to_u32,
    sum_bands bands,
    test_bitpacked (),
  ]
`;

  await compileAndRun(source, (guest) => {
    const res = guest.call("test_extended", null) as Uint32Array;
    // Compute expected test_bitpacked:
    // bits: initial 9 elements (5 trues), push 40 elements i=0..39 with i%3==0 (14 trues: 0,3,6,...,39; last i=39 is true!)
    // pop removes i=39 (true -> +1000), leaving 5 + 13 = 18 trues
    // twobits: 8 * (0+1+2+3) = 48
    // nibs: i=0..24 -> 0..15 (sum=120) + 0..8 (sum=36); pop removes 8 -> nib_pop=8, nib_sum=148
    // mbp: 100 + 1 + 10 + 100 + 10 = 221
    // pm_pat: 1 + 1 = 2
    // total bitpacked = 18 + 1000 + 48 + 8 + 148 + 221 + 2 = 1445
    assert.deepEqual(Array.from(res), [
      10, // ctx_fill: 5 + 5
      6, // mt_ok: 0 + 6
      3, // mm_ok: DELETE -> 3
      113, // guard_tag 4 (14) + guard_tag 10 (99)
      14, // 99 / 7
      6, // 1 + 2 + 3
      21, // 12 + 4 + 2 + 3
      11, // 2 * 4 + 3
      10, // 6 + 4
      10, // 0xab >> 4
      172, // 5 + 88 + 2 + 77
      280, // 10+20+30+40+50+60+70
      111, // 1 + 10 + 100
      1106, // 1000 + 100 + 0 + 6
      1111, // 1000 + 100 + 1 + 10
      542, // 500 + (3+10+20) + (6+1+2)
      40, // 100 + (-50) + 0 + (-10)
      2401, // 0 + 100 + 1101 + 1200
      1445,
    ]);
  });

  // Verify Wasm codegen: zero i32.div_s (flow-narrowed nonneg signed div!) + 1-byte signed/unsigned loads!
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
    assert.equal(wat.includes("i32.div_s"), false, "expected zero i32.div_s after flow-narrowed non-negative guard");
    assert.equal(wat.includes("i32.load8_u"), true, "expected i32.load8_u for nested niche / disjoint niche / bitpacked");
    assert.equal(wat.includes("i32.load8_s"), true, "expected i32.load8_s for signed disjoint niche Status");
  }
});

Deno.test("shorthand record fields and field rebindings widen domain values to declared layouts", async () => {
  const source = `
func pick_amount (flag: Bool) =>
  if flag then 4 else 1

func pick_method (write: Bool) =>
  if write then "POST" else "GET"

type BoxedStep is data = $BoxedStep {
  amount: U32,
  interval: F32,
  reach: F32,
  speed: F32,
  label: Text,
  items: &[U32],
}

type BareStep = {
  amount: U32,
  interval: F32,
  reach: F32,
  speed: F32,
  label: Text,
  items: &[U32],
}

func read_boxed (step: BoxedStep): U32 =>
  let $BoxedStep { amount, interval, reach, speed, label, items } = step
  let sum = 0u32
  for x in items:
    sum := sum + x
  return amount + interval.to_u32 + reach.to_u32 + speed.to_u32 + label.length + sum

func read_bare (step: BareStep): U32 =>
  let sum = 0u32
  for x in step.items:
    sum := sum + x
  return step.amount + step.interval.to_u32 + step.reach.to_u32 + step.speed.to_u32 + step.label.length + sum

io test_shorthand_and_rebind (flag: Bool): #[U32] =>
  let backing: #[U32] = #[100, 200]
  let items = &backing[0..2]
  let amount = pick_amount flag
  let label = pick_method flag
  let interval = 2.0
  let reach = 3.0
  let speed = 5.0

  // 1. Boxed nominal constructor with shorthand IntDomain + StrDomain fields
  let boxed = $BoxedStep { amount, interval, reach, speed, label, items }
  let r1 = read_boxed boxed

  // 2. Bare typed record literal with shorthand IntDomain + StrDomain fields
  let bare: BareStep = { amount, interval, reach, speed, label, items }
  let r2 = read_bare bare

  // 3. Direct nominal field rebinding from IntDomain and StrDomain
  boxed.amount := pick_amount (not flag)
  boxed.label := pick_method (not flag)
  let r3 = read_boxed boxed

  // 4. Indexed array-of-nominal field rebinding from IntDomain and StrDomain
  let steps: #[BoxedStep] = #[$BoxedStep { amount, interval, reach, speed, label, items }]
  let r4 = 0u32
  if steps.length > 0:
    steps[0].amount := pick_amount (not flag)
    steps[0].label := pick_method (not flag)
    r4 := read_boxed steps[0]

  return #[r1, r2, r3, r4]
`;

  await compileAndRun(source, (guest) => {
    // flag=true: amount=4, label="POST"(4), interval=2, reach=3, speed=5, data=100+200 => 318
    // not flag:  amount=1, label="GET"(3),  interval=2, reach=3, speed=5, data=100+200 => 314
    assert.deepEqual(Array.from(guest.call("test_shorthand_and_rebind", true) as Uint32Array), [318, 318, 314, 314]);
    assert.deepEqual(Array.from(guest.call("test_shorthand_and_rebind", false) as Uint32Array), [314, 314, 318, 318]);
  });
});

Deno.test("parallel serve-project parse workers relocate region, literal-domain, and string/range pattern AST tags", async () => {
  const dir = await Deno.makeTempDir({ prefix: "squid-par-domain-tags-" });
  try {
    await Deno.writeTextFile(
      `${dir}/dom_mod.sq`,
      `
type Mode = "GET" | "POST"
type Small = 0..=7 | 10

func score (m: Mode) -> (n: Small): U32 =>
  let base: U32 = case m of
    "GET" => 10
    "POST" => 20
  let bonus: U32 = case n of
    0..=3 => 1
    4..=7 => 2
    10 => 3
  let out: U32 = region:
    let tmp: #[2; U32] = #[base, bonus]
    return tmp[0] + tmp[1]
  return out
`,
    );
    await Deno.writeTextFile(
      `${dir}/sib_a.sq`,
      `func a (x: U32): U32 => x + 1\n`,
    );
    await Deno.writeTextFile(
      `${dir}/sib_b.sq`,
      `func b (x: U32): U32 => x + 2\n`,
    );
    const entry = `${dir}/main.sq`;
    await Deno.writeTextFile(
      entry,
      `
import * as bytes from "std/bytes"
import * as dom from "./dom_mod"
import * as sa from "./sib_a"
import * as sb from "./sib_b"

io run_par (flag: Bool): U32 =>
  let m: dom.Mode = if flag then "POST" else "GET"
  let n: dom.Small = if flag then 10 else 5
  let raw = bytes.from_text "42"
  let parsed = case bytes.parse_u32 raw 0 raw.length of
    $Some v => v
    $Nothing => 0
  return dom.score m n + sa.a (sb.b parsed)
`,
    );
    const project = await createProjectCompiler({
      executable: compiler,
      entry,
      stdRoot,
      prelude: `${stdRoot}/prelude.sq`,
      frontendWorkers: 2,
      semanticWorkers: 2,
    });
    try {
      const built = await project.build();
      assert.equal(built.success, true, built.success ? "" : JSON.stringify(built.diagnostics));
      const guest = await instantiateGuest(built.bytes);
      try {
        // flag=false: GET(10) + 5->2 + 42+2+1 = 57
        assert.equal(guest.call("run_par", false), 57);
        // flag=true:  POST(20) + 10->3 + 42+2+1 = 68
        assert.equal(guest.call("run_par", true), 68);
      } finally {
        guest.dispose();
      }
    } finally {
      await project.dispose();
    }
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
});
