use super::helpers::*;
use squid_cli::test_harness::{compile_project, validate_wasm};

#[test]
fn integer_unions_ranges_refinement_and_widening() {
    check(
        &mut cli(
            r####"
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
"####,
            &BuildOptions::default(),
        ),
        "run_checks",
        AbiValue::Unit,
        words([1; 7]),
    );
}

#[test]
fn string_unions_matching_refinement_equality_and_widening() {
    check(
        &mut cli(
            r####"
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
"####,
            &BuildOptions::default(),
        ),
        "run_string_checks",
        AbiValue::Unit,
        words([1; 4]),
    );
}

fn project_wasm(source: &str) -> BuildResult {
    let result = compile_project([("dom.sq", source)], "dom.sq", &BuildOptions::default()).unwrap();
    result.assert_ok();
    assert!(result.stderr.is_empty(), "{}", result.stderr);
    result
}

#[test]
fn domain_indices_eliminate_bounds_checks() {
    let source = r####"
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
"####;
    let mut guest = cli(source, &BuildOptions::default());
    check(&mut guest, "test_bounds", false, 32u32);
    check(&mut guest, "test_bounds", true, 83u32);

    let result = project_wasm(source);
    let module = validate_wasm(result.wasm()).unwrap();
    let functions = Functions::new(result.wasm(), &module);
    let mut checked = 0;
    for (name, ops) in functions.all() {
        if let Some(name) = name.filter(|name| {
            ["test_bounds", "quadrant", "shifted"]
                .iter()
                .any(|needle| name.contains(needle))
        }) {
            // The epilogue also uses i32.ge_u for owner cleanup.
            assert!(
                !ops.windows(3).any(|ops| ops == [0x4f, 0x04, 0x00]),
                "bounds trap in {name}"
            );
            checked += 1;
        }
    }
    assert!(checked > 0, "missing domain-indexed Wasm functions");
}

#[test]
fn invalid_domains_narrowing_and_non_exhaustive_matches_are_rejected() {
    for (source, code) in [
        (
            r####"io bad (): U32 =>
  let x: 0 | 1 = 2
  return x"####,
            "type_mismatch",
        ),
        (
            r####"io bad (x: U32): U32 =>
  let b: 0 | 1 = x
  return b"####,
            "type_mismatch",
        ),
        (
            r####"func f (x: 1 | 2): 0 | 1 => x
io main (): U32 => return f 1"####,
            "type_mismatch",
        ),
        (
            r####"func f (x: -1 | 0): U8 => x
io main (): U8 => return f 0"####,
            "type_mismatch",
        ),
        (
            r####"io bad (): U32 =>
  let m: "GET" | "POST" = "PUT"
  return 0"####,
            "type_mismatch",
        ),
        (
            r####"func f (m: "GET" | "POST"): Bool => m == "GOT"
io main (): Bool => return f "GET""####,
            "type_mismatch",
        ),
        (
            r####"func f (x: 5..5): U32 => x
io main (): U32 => return 0"####,
            "integer_range",
        ),
        (
            r####"func f (x: 5..=3): U32 => x
io main (): U32 => return 0"####,
            "integer_range",
        ),
        (
            r####"func f (x: 1 | "a"): U32 => 0
io main (): U32 => return 0"####,
            "unsupported_type",
        ),
        (
            r####"func f (x: 0 | 1 | 2): U32 =>
  case x of
    0 => 1
    1 => 2
io main (): U32 => return f 0"####,
            "non_exhaustive_match",
        ),
        (
            r####"func f (x: 0..=255): U32 =>
  case x of
    0..128 => 1
    129..=255 => 2
io main (): U32 => return f 0"####,
            "non_exhaustive_match",
        ),
        (
            r####"func f (m: "GET" | "POST" | "DELETE"): U32 =>
  case m of
    "GET" => 1
    "POST" => 2
io main (): U32 => return f "GET""####,
            "non_exhaustive_match",
        ),
    ] {
        reject(source, code, &BuildOptions::default());
    }
}

fn require_index_proofs(source: &str) {
    build(
        source,
        &BuildOptions {
            check_only: true,
            require_index_proofs: true,
            ..BuildOptions::default()
        },
        CompilerMode::Cli,
    );
}

#[test]
fn fixed_length_create_and_wildcards() {
    let source = r####"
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
"####;
    check(
        &mut cli(source, &BuildOptions::default()),
        "main",
        AbiValue::Unit,
        117u32,
    );
    require_index_proofs(source);
    for (source, code) in [
        (
            r####"io bad (): U32 =>
  let xs: #[10; _] = Array.create 1000 10
  return xs[0]"####,
            "type_mismatch",
        ),
        (
            r####"io bad (n: U32): U32 =>
  let xs: #[1000; _] = Array.create n 10
  return xs[0]"####,
            "type_mismatch",
        ),
        (
            r####"type Bad = _
io main (): U32 => 0"####,
            "unsupported_type",
        ),
    ] {
        reject(source, code, &BuildOptions::default());
    }
}

#[test]
fn automatic_range_propagation_and_stdlib_domains() {
    let source = r####"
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
"####;
    check(
        &mut cli(source, &BuildOptions::default()),
        "main",
        10u32,
        306u32,
    );
    require_index_proofs(source);
    reject(
        r####"import * as bytes from "std/bytes"
io bad (): U32 =>
  let b = bytes.append_f64_fixed 13 1.5 (bytes.builder ())
  return b.length"####,
        "type_mismatch",
        &BuildOptions::default(),
    );
}

fn check_opcodes(source: &str, required: &[(u32, &str)]) {
    let result = project_wasm(source);
    let module = validate_wasm(result.wasm()).unwrap();
    let functions = Functions::new(result.wasm(), &module);
    let seen: std::collections::BTreeSet<_> = functions.all().flat_map(|(_, ops)| ops).collect();
    for (opcode, name) in required {
        assert!(seen.contains(opcode), "expected {name}");
    }
    assert!(
        !seen.contains(&0x6d),
        "expected no i32.div_s for nonnegative domains"
    );
}

#[test]
fn scalar_niches_packing_switches_division_and_length_folding() {
    let source = r####"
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
"####;
    check(
        &mut cli(source, &BuildOptions::default()),
        "test_all",
        34567u32,
        words([
            209, 100, 61, 1001, 111, 57, 1, 44, 60, 34, 98, 98, 12, 8, 28, 12,
        ]),
    );
    check_opcodes(
        source,
        &[
            (0x2d, "i32.load8_u"),
            (0x2c, "i32.load8_s"),
            (0x2f, "i32.load16_u"),
            (0x3a, "i32.store8"),
            (0x3b, "i32.store16"),
            (0x0e, "br_table"),
        ],
    );
}

#[test]
fn contextual_domains_flow_arithmetic_lengths_loops_niches_and_packed_arrays() {
    let source = r####"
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
"####;
    check(
        &mut cli(source, &BuildOptions::default()),
        "test_extended",
        AbiValue::Unit,
        words([
            10, 6, 3, 113, 14, 6, 21, 11, 10, 10, 172, 280, 111, 1106, 1111, 542, 40, 2401, 1445,
        ]),
    );
    check_opcodes(source, &[(0x2d, "i32.load8_u"), (0x2c, "i32.load8_s")]);
}

#[test]
fn shorthand_fields_and_rebindings_widen_to_declared_layouts() {
    let mut guest = cli(
        r####"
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
"####,
        &BuildOptions::default(),
    );
    check(
        &mut guest,
        "test_shorthand_and_rebind",
        true,
        words([318, 318, 314, 314]),
    );
    check(
        &mut guest,
        "test_shorthand_and_rebind",
        false,
        words([314, 314, 318, 318]),
    );
}

#[test]
fn parallel_parse_workers_relocate_region_domain_and_pattern_tags() {
    let (_temp, mut compiler) = project(
        BuildOptions {
            frontend_workers: Some(2),
            semantic_workers: Some(2),
            ..BuildOptions::default()
        },
        &[
            (
                "main.sq",
                r####"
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
"####,
            ),
            (
                "dom_mod.sq",
                r####"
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
"####,
            ),
            ("sib_a.sq", "func a (x: U32): U32 => x + 1\n"),
            ("sib_b.sq", "func b (x: U32): U32 => x + 2\n"),
        ],
    );
    let mut guest = instantiate(&compiler.build().unwrap());
    check(&mut guest, "run_par", false, 57u32);
    check(&mut guest, "run_par", true, 68u32);
    compiler.close().unwrap();
}

#[test]
fn character_literals_enforce_ascii_and_opaque_types() {
    let options = BuildOptions::default();
    for ty in ["U8", "Char"] {
        reject(
            &format!("io sample (): {ty} => 'é'\n"),
            "integer_range",
            &options,
        );
    }
    reject(
        "io sample (): U32 => do:\n  let value: #[Char] = \"é\"\n  return value.length\n",
        "type_mismatch",
        &options,
    );
    reject(
        "io sample (): U32 => do:\n  let value: Rune = 0xd800\n  return value.to_u32\n",
        "type_mismatch",
        &options,
    );
}
