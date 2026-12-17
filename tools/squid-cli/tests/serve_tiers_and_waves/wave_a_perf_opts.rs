use super::helpers::{Argument, lanes, run, scalar};
use squid_cli::test_harness::{AbiValue, GuestInstance};

fn unreachable(guest: &mut GuestInstance, name: &str, arg: impl Argument) {
    let trap = guest.call_expect_trap(name, arg.abi());
    assert!(
        trap.message.to_lowercase().contains("unreachable"),
        "{trap:?}"
    );
}

#[test]
fn rodata_tables_appends_and_bounds() {
    let mut guest = run(r###"
const U8_TBL: #[U8] = #[1u8, 2u8, 3u8, 250u8, 255u8]
const U32_TBL: #[U32] = #[10u32, 0xDEADBEEF, 42u32, 999999u32]
const I32_TBL: #[I32] = #[-1i32, -123456i32, 0i32, 777i32]
const U64_TBL: #[U64] = #[1u64, 0x0123456789ABCDEFu64, 99u64]
const F64_TBL: #[F64] = #[1.5f64, -2.25f64, 0.125f64]
const BYTES_1: #[U8] = b"A"
const BYTES_3: #[U8] = b"XYZ"
const BYTES_7: #[U8] = b"0123456"
const BYTES_8: #[U8] = b"ABCDEFGH"
const BYTES_11: #[U8] = b"hello world"
const BYTES_16: #[U8] = b"0123456789abcdef"
const BYTES_25: #[U8] = b"HTTP/1.1 200 OK\r\nServer:!"

io read_tables (i: U32): #[U32] =>
  if i >= U8_TBL.length:
    return @panic "oob"
  let a = U8_TBL[i].to_u32
  let b = U32_TBL[i & 3]
  let c = (I32_TBL[i & 3] + 200000i32).to_u32
  let d = (U64_TBL[i % 3] & 0xFFFFFFFFu64).to_u32
  let e = ((F64_TBL[i % 3] + 10.0f64) * 8.0f64).to_u32
  return #[a, b, c, d, e, U8_TBL.length, BYTES_25.length]

io read_oob (i: U32): U32 =>
  if i >= U8_TBL.length:
    return @panic "oob"
  return U8_TBL[i].to_u32

io extend_all (init_cap: U32): #[U8] =>
  let out: #[U8] = Array.with_capacity init_cap
  out := Array.extend self BYTES_1
  out := Array.extend self BYTES_3
  out := Array.extend self BYTES_7
  out := Array.extend self BYTES_8
  out := Array.extend self BYTES_11
  out := Array.extend self BYTES_16
  out := Array.extend self BYTES_25
  return out

func read_escaped (a: #[U8]) -> (i: U32): U32 =>
  if i >= a.length:
    return @panic "oob"
  return a[i].to_u32 + a.length

io read_escaped_const (i: U32): U32 =>
  return read_escaped U8_TBL i
"###);
    assert_eq!(
        lanes(&mut guest, "read_tables", 1),
        [2, 0xdeadbeef, 200000 - 123456, 0x89abcdef, 62, 5, 25]
    );
    assert_eq!(
        lanes(&mut guest, "read_tables", 4),
        [255, 10, 199999, 0x89abcdef, 62, 5, 25]
    );
    unreachable(&mut guest, "read_oob", 5);
    for cap in [0, 1, 8, 128] {
        assert_eq!(
            guest.call_bytes("extend_all", AbiValue::U32(cap)).unwrap(),
            b"AXYZ0123456ABCDEFGHhello world0123456789abcdefHTTP/1.1 200 OK\r\nServer:!"
        );
    }
    assert_eq!(scalar(&mut guest, "read_escaped_const", 3), 255);
}

#[test]
fn forwards_single_use_locals_and_keeps_multiple_reads() {
    use super::helpers::{build, call, disassemble, guest, open};
    use squid_cli::project_client::BuildOptions;
    use squid_cli::test_harness::TempProject;

    let source = r#"
io use_once (input: U32): U32 =>
  let widened = input.to_u64
  return (widened + 10u64).to_u32 + 13u32

io use_twice (input: U32): U32 =>
  let widened = input.to_u64
  let sum = widened + 10u64
  return (sum * widened).to_u32

io guarded (input: U32): Bool =>
  return input != 0 and 100 / input > 4
"#;
    let project = TempProject::new().unwrap();
    project.write("main.sq", source).unwrap();
    let mut client = open(&project, BuildOptions::default());
    let built = build(&mut client);
    let wat = disassemble(built.wasm());
    let once = wat
        .split_once("(func $named.use_once#")
        .expect("disassembly should contain use_once")
        .1
        .split("\n  (func ")
        .next()
        .unwrap();
    assert!(!once.contains("local.set"), "{once}");

    let mut guest = guest(&built);
    assert_eq!(scalar(&mut guest, "use_once", u32::MAX), 22);
    assert_eq!(scalar(&mut guest, "use_twice", 8), 144);
    assert_eq!(call(&mut guest, "guarded", 0), AbiValue::Bool(false));
    assert_eq!(call(&mut guest, "guarded", 8), AbiValue::Bool(true));

    client.set_files(
        [("main.sq".into(), Some(source.replace("13u32", "14u32")))]
            .into_iter()
            .collect(),
    );
    let edited = build(&mut client);
    assert_eq!(
        edited
            .metrics
            .raw_stats
            .as_ref()
            .and_then(|stats| stats.get("relocatedOperands"))
            .and_then(|count| count.as_u64()),
        Some(1)
    );
    assert_eq!(
        scalar(&mut super::helpers::guest(&edited), "use_once", u32::MAX),
        23
    );
}

#[test]
fn pair_fold_inlines_the_reducer_into_the_loop() {
    use super::helpers::{disassemble, guest, session};
    use squid_cli::project_client::BuildOptions;

    let built = session(
        r#"
import * as iter from "std/iter"

io score (values: #[U32]): U32 =>
  return iter.fold_pairs (func (total, (a, b)) => total + 3 * a + b) 0u32 values
"#,
        &BuildOptions::default(),
    );
    let wat = disassemble(built.wasm());
    let score = wat
        .split_once("(func $named.score#")
        .expect("disassembly should contain score")
        .1
        .split("\n  (func ")
        .next()
        .unwrap();
    assert!(score.contains("loop"), "{score}");
    assert!(!score.contains("call_indirect"), "{score}");
    assert_eq!(scalar(&mut guest(&built), "score", [1, 2, 3]), 20);
}

#[test]
fn static_simd_reads_check_the_full_literal_span() {
    use super::helpers::{disassemble, guest, session};
    use squid_cli::project_client::BuildOptions;

    let bytes = (0..1024)
        .map(|i| (i % 256).to_string())
        .collect::<Vec<_>>()
        .join(", ");
    let source = format!(
        r#"
import * as simd from "std/simd"
const byte_table: #[U8] = #[{bytes}]
const short: #[U8] = #[1, 2, 3]
const words: #[U32] = #[11, 22, 33, 44, 55]
const reals: #[F64] = #[1.5, 2.25, 4.0]

func lanes_of (table: #[U8]) -> (index: U32): simd.U8x16 => @simd.load_u8x16 table index

io bytes (index: U32): #[U32] =>
  let (a, b) = simd.load_u8x16 index byte_table
  return #[a.to_u32, (a >> 32).to_u32, b.to_u32, (b >> 32).to_u32]

io custom (index: U32): U32 =>
  let (a, _) = lanes_of byte_table index
  return a.to_u32

io undersized (index: U32): U32 =>
  let (a, _) = @simd.load_u8x16 short index
  return a.to_u32

io integers (index: U32): #[U32] =>
  let (a, b, c, d) = @simd.load words index
  return #[a, b, c, d]

io floats (index: U32): F64 =>
  let (a, b) = simd.load_f64x2 index reals
  return a + b
"#
    );
    let result = session(&source, &BuildOptions::default());
    assert!(
        result.wasm().len() < 12_000,
        "expanded a literal used only by SIMD loads"
    );
    let wat = disassemble(result.wasm());
    assert!(wat.contains("(data ") && wat.contains("v128.load"));
    let mut guest = guest(&result);
    let at_end = [0xf3f2f1f0, 0xf7f6f5f4, 0xfbfaf9f8, 0xfffefdfc];
    assert_eq!(lanes(&mut guest, "bytes", 1008), at_end);
    assert_eq!(scalar(&mut guest, "custom", 1008), at_end[0]);
    assert_eq!(lanes(&mut guest, "integers", 1), [22, 33, 44, 55]);
    assert_eq!(
        guest.call("floats", AbiValue::U32(1)).unwrap(),
        AbiValue::F64(6.25)
    );
    for (name, first_bad_index) in [
        ("bytes", 1009),
        ("custom", 1009),
        ("integers", 2),
        ("floats", 2),
        ("undersized", 0),
    ] {
        unreachable(&mut guest, name, first_bad_index);
        unreachable(&mut guest, name, u32::MAX);
    }
    assert_eq!(lanes(&mut guest, "bytes", 1008), at_end);
}

#[test]
fn recursive_workers_associative_tails_and_mutual_recursion() {
    let mut guest = run(r###"
const NONE: U32 = 0xFFFFFFFF

type Node is data = $Node { left: U32, right: U32, val: U32 }

func build_tree (pool: own #[Node]) -> (d: U32) -> (seed: U32): (#[Node], U32) =>
  if d == 0:
    let idx = pool.length
    pool := self.push ($Node { left: NONE, right: NONE, val: seed })
    return (pool, idx)
  let (p1, l) = build_tree pool (d - 1) (seed * 3 + 1)
  let (p2, r) = build_tree p1 (d - 1) (seed * 3 + 2)
  let idx = p2.length
  p2 := self.push ($Node { left: l, right: r, val: seed })
  return (p2, idx)

func check_u32 (pool: #[Node]) -> (idx: U32): U32 =>
  if idx >= pool.length:
    return @panic "oob"
  let n = pool[idx]
  if n.left == NONE:
    return 1
  return (1 + check_u32 pool n.left) + check_u32 pool n.right

func sum_i64 (pool: #[Node]) -> (idx: U32): I64 =>
  if idx == NONE or idx >= pool.length:
    return 0i64
  let n = pool[idx]
  return (n.val.to_i64 + sum_i64 pool n.left) + sum_i64 pool n.right

io run_trees (packed: U32): #[U32] =>
  let depth = packed & 0xFF
  let init_cap = packed >> 8
  let pool: #[Node] = Array.with_capacity init_cap
  let (p, root) = build_tree pool depth 1
  let c = check_u32 p root
  let s = sum_i64 p root
  return #[p.length, c, (s & 0xFFFFFFFFi64).to_u32]

io check_oob (): U32 =>
  let pool: #[Node] = Array.with_capacity 1
  let (p, _) = build_tree pool 1 1
  return check_u32 p 99

// Mutual SCC with Mode-R text + Mode-M AST pool + loop-carried pool + inlined helper.
type Expr is data = $Num { v: U32 } | $Add { l: U32, r: U32 } | $Mul { l: U32, r: U32 }

func skip_ws (text: #[U8]) -> (tlen: U32) -> (pos: U32): U32 =>
  if tlen > text.length:
    return pos
  let p = pos
  for ever:
    if p >= tlen:
      break
    if text[p] != ' ':
      break
    p := self + 1
  return p

func parse_atom (text: #[U8]) -> (tlen: U32) -> (pool: own #[Expr]) -> (pos: U32): (#[Expr], U32, U32, U32) =>
  if tlen > text.length:
    return (pool, pos, 0, 1)
  let p = skip_ws text tlen pos
  if p >= tlen:
    return (pool, p, 0, 1)
  let c = text[p]
  if c >= '0' and c <= '9':
    let v: U32 = 0
    for ever:
      if p >= tlen:
        break
      let ch = text[p]
      if ch >= '0' and ch <= '9':
        v := self * 10 + (ch - '0').to_u32
        p := self + 1
      else:
        break
    let idx = pool.length
    pool := self.push ($Num { v })
    return (pool, p, idx, 0)
  if c == '(':
    let (p1, pos1, inner, err) = parse_add text tlen pool (p + 1)
    if err != 0:
      return (p1, pos1, 0, err)
    let pos2 = skip_ws text tlen pos1
    if pos2 >= tlen or text[pos2] != ')':
      return (p1, pos2, 0, 2)
    return (p1, pos2 + 1, inner, 0)
  return (pool, p, 0, 3)

func parse_mul (text: #[U8]) -> (tlen: U32) -> (pool: own #[Expr]) -> (pos: U32): (#[Expr], U32, U32, U32) =>
  if tlen > text.length:
    return (pool, pos, 0, 1)
  let (p0, pos0, lhs0, err0) = parse_atom text tlen pool pos
  if err0 != 0:
    return (p0, pos0, 0, err0)
  pool := p0
  let cur = pos0
  let lhs = lhs0
  for ever:
    cur := skip_ws text tlen self
    if cur >= tlen or text[cur] != '*':
      break
    let (p1, pos1, rhs, err1) = parse_atom text tlen pool (cur + 1)
    if err1 != 0:
      return (p1, pos1, 0, err1)
    let idx = p1.length
    pool := p1.push ($Mul { l: lhs, r: rhs })
    lhs := idx
    cur := pos1
  return (pool, cur, lhs, 0)

func parse_add (text: #[U8]) -> (tlen: U32) -> (pool: own #[Expr]) -> (pos: U32): (#[Expr], U32, U32, U32) =>
  if tlen > text.length:
    return (pool, pos, 0, 1)
  let (p0, pos0, lhs0, err0) = parse_mul text tlen pool pos
  if err0 != 0:
    return (p0, pos0, 0, err0)
  pool := p0
  let cur = pos0
  let lhs = lhs0
  for ever:
    cur := skip_ws text tlen self
    if cur >= tlen or text[cur] != '+':
      break
    let (p1, pos1, rhs, err1) = parse_mul text tlen pool (cur + 1)
    if err1 != 0:
      return (p1, pos1, 0, err1)
    let idx = p1.length
    pool := p1.push ($Add { l: lhs, r: rhs })
    lhs := idx
    cur := pos1
  return (pool, cur, lhs, 0)

func eval_expr (pool: #[Expr]) -> (idx: U32): U32 =>
  if idx >= pool.length:
    return 0
  return case pool[idx] of
    $Num { v } => v
    $Add { l, r } => eval_expr pool l + eval_expr pool r
    $Mul { l, r } => eval_expr pool l * eval_expr pool r

const EXPR_OK: #[U8] = b"(2 + 3) * (4 + 5 * 6) + 7"
const EXPR_BAD: #[U8] = b"(2 + 3"

io eval_case (mode: U32): #[U32] =>
  let init_cap = mode & 0xFF
  let is_bad = (mode >> 8) != 0
  let text = if is_bad then EXPR_BAD else EXPR_OK
  let pool: #[Expr] = Array.with_capacity init_cap
  let (p, end_pos, root, err) = parse_add text text.length pool 0
  if err != 0:
    return #[err, end_pos, 0]
  return #[0, end_pos, eval_expr p root]

// Mode-R mutable worker on >64-byte copiedBox record elements.
type BigNode is data = $BigNode {
  child: U32, sibling: U32,
  a0: F32, a1: F32, a2: F32, a3: F32, a4: F32, a5: F32, a6: F32, a7: F32,
  b0: F32, b1: F32, b2: F32, b3: F32, b4: F32, b5: F32, b6: F32, b7: F32
}

func update_big (nodes: own #[BigNode]) -> (idx: U32) -> (acc: F32): #[BigNode] =>
  if idx >= nodes.length:
    return nodes
  let cur = nodes[idx].a0 + acc
  nodes[idx].b0 := cur
  let ch = nodes[idx].child
  for ever:
    if ch == NONE:
      break
    nodes := update_big self ch cur
    if ch >= nodes.length:
      break
    ch := nodes[ch].sibling
  return nodes

io run_big (): U32 =>
  let nodes: #[BigNode] = Array.with_capacity 4
  nodes := self.push ($BigNode { child: 1, sibling: NONE, a0: 10.0f32, a1: 0.0f32, a2: 0.0f32, a3: 0.0f32, a4: 0.0f32, a5: 0.0f32, a6: 0.0f32, a7: 0.0f32, b0: 0.0f32, b1: 0.0f32, b2: 0.0f32, b3: 0.0f32, b4: 0.0f32, b5: 0.0f32, b6: 0.0f32, b7: 0.0f32 })
  nodes := self.push ($BigNode { child: 2, sibling: 3, a0: 5.0f32, a1: 0.0f32, a2: 0.0f32, a3: 0.0f32, a4: 0.0f32, a5: 0.0f32, a6: 0.0f32, a7: 0.0f32, b0: 0.0f32, b1: 0.0f32, b2: 0.0f32, b3: 0.0f32, b4: 0.0f32, b5: 0.0f32, b6: 0.0f32, b7: 0.0f32 })
  nodes := self.push ($BigNode { child: NONE, sibling: NONE, a0: 2.0f32, a1: 0.0f32, a2: 0.0f32, a3: 0.0f32, a4: 0.0f32, a5: 0.0f32, a6: 0.0f32, a7: 0.0f32, b0: 0.0f32, b1: 0.0f32, b2: 0.0f32, b3: 0.0f32, b4: 0.0f32, b5: 0.0f32, b6: 0.0f32, b7: 0.0f32 })
  nodes := self.push ($BigNode { child: NONE, sibling: NONE, a0: 7.0f32, a1: 0.0f32, a2: 0.0f32, a3: 0.0f32, a4: 0.0f32, a5: 0.0f32, a6: 0.0f32, a7: 0.0f32, b0: 0.0f32, b1: 0.0f32, b2: 0.0f32, b3: 0.0f32, b4: 0.0f32, b5: 0.0f32, b6: 0.0f32, b7: 0.0f32 })
  nodes := update_big self 0 1.0f32
  if nodes.length < 4:
    return 0
  return (nodes[0].b0 + nodes[1].b0 + nodes[2].b0 + nodes[3].b0).to_u32
"###);
    for depth in [0, 1, 2, 5] {
        let expected = (1 << (depth + 1)) - 1;
        let base = lanes(&mut guest, "run_trees", depth);
        assert_eq!(base[..2], [expected, expected]);
        for cap in [1, 64] {
            assert_eq!(lanes(&mut guest, "run_trees", depth | (cap << 8)), base);
        }
    }
    unreachable(&mut guest, "check_oob", ());
    for (input, expected) in [(0, [0, 25, 177]), (1, [0, 25, 177]), (257, [2, 6, 0])] {
        assert_eq!(lanes(&mut guest, "eval_case", input), expected);
    }
    assert_eq!(scalar(&mut guest, "run_big", ()), 63);
}

#[test]
fn wide_leaf_inline_non_resizing_helpers_and_packed_arrays() {
    let mut guest = run(r###"
type Mat12 is data = $Mat12 {
  m0: F32, m1: F32, m2: F32, m3: F32,
  m4: F32, m5: F32, m6: F32, m7: F32,
  m8: F32, m9: F32, m10: F32, m11: F32
}

func compose12 (a: Mat12) -> (b: Mat12): Mat12 =>
  return $Mat12 {
    m0: a.m0 * b.m0 + a.m1 * b.m4 + a.m2 * b.m8,
    m1: a.m0 * b.m1 + a.m1 * b.m5 + a.m2 * b.m9,
    m2: a.m0 * b.m2 + a.m1 * b.m6 + a.m2 * b.m10,
    m3: a.m0 * b.m3 + a.m1 * b.m7 + a.m2 * b.m11 + a.m3,
    m4: a.m4 * b.m0 + a.m5 * b.m4 + a.m6 * b.m8,
    m5: a.m4 * b.m1 + a.m5 * b.m5 + a.m6 * b.m9,
    m6: a.m4 * b.m2 + a.m5 * b.m6 + a.m6 * b.m10,
    m7: a.m4 * b.m3 + a.m5 * b.m7 + a.m6 * b.m11 + a.m7,
    m8: a.m8 * b.m0 + a.m9 * b.m4 + a.m10 * b.m8,
    m9: a.m8 * b.m1 + a.m9 * b.m5 + a.m10 * b.m9,
    m10: a.m8 * b.m2 + a.m9 * b.m6 + a.m10 * b.m10,
    m11: a.m8 * b.m3 + a.m9 * b.m7 + a.m10 * b.m11 + a.m11
  }

io run_compose (n: U32): U32 =>
  let cur = $Mat12 { m0: 1.0f32, m1: 0.0f32, m2: 0.0f32, m3: 0.0f32, m4: 0.0f32, m5: 1.0f32, m6: 0.0f32, m7: 0.0f32, m8: 0.0f32, m9: 0.0f32, m10: 1.0f32, m11: 0.0f32 }
  let step = $Mat12 { m0: 1.0f32, m1: 0.0f32, m2: 0.0f32, m3: 1.0f32, m4: 0.0f32, m5: 1.0f32, m6: 0.0f32, m7: 2.0f32, m8: 0.0f32, m9: 0.0f32, m10: 1.0f32, m11: 3.0f32 }
  for _ in 0 .. n:
    cur := compose12 self step
  return (cur.m3 + cur.m7 + cur.m11).to_u32

// Non-resizing own helper preserving hoisted array descriptors across loops and if merges.
func shift_clear (slots: own #[U32]) -> (mask: U32) -> (at: U32): #[U32] =>
  let i = at
  let j = i
  if i >= slots.length:
    return slots
  for ever:
    j := (self + 1) & mask
    if j >= slots.length:
      break
    let v = slots[j]
    if v == 0:
      break
    if (v & 1) == 1:
      if i < slots.length:
        slots[i] := v
      i := j
  if i < slots.length:
    slots[i] := 0
  return slots

io run_shift (): U32 =>
  let slots = @array.fill 16 0
  for i in 0 .. 12:
    slots[i] := (i * 2) + 1
  for step in 0 .. 8:
    if (step & 1) == 0:
      slots := shift_clear self 15 (step & 7)
    if slots.length >= 16:
      slots[(step + 4) & 15] := self + 2
  let sum: U32 = 0
  for i in 0 .. slots.length:
    sum := self + slots[i]
  return sum

// Tiny <= 16-byte scalar-packed DirectArray (U8 & Bool, zero & non-zero fill, literal, RMW, loop carry, OOB trap).
io run_scalar_packed (v: U32): #[U32] =>
  // 10-byte U8 buffer (crosses low/high 64-bit lanes: indices 0..7 and 8..9)
  let digs = @array.fill 10 0u8
  let n: U32 = 0
  let x = v
  for ever:
    if n >= digs.length:
      break
    digs[n] := (48 + (x % 10)).to_u8
    n := self + 1
    x := self / 10
    if x == 0:
      break
  // 16-byte non-zero fill + RMW update across both lanes
  let buf16 = @array.fill 16 0x5au8
  for i in 0 .. 16:
    buf16[i] := (self + i.to_u8) & 0xFFu8
  // Literal small U8 array + Bool packed array
  let lit: #[U8] = #[3u8, 7u8, 11u8, 13u8, 17u8]
  let flags = @array.fill 12 true
  flags[3] := false
  flags[10] := false
  let fcount: U32 = 0
  for i in 0 .. 12:
    if flags[i]:
      fcount := self + 1
  let dsum: U32 = 0
  if n <= digs.length:
    for i in 0 .. n:
      dsum := self + digs[i].to_u32
  let bsum: U32 = 0
  for i in 0 .. 16:
    bsum := self + buf16[i].to_u32
  return #[n, dsum, bsum, lit[0].to_u32 + lit[4].to_u32, fcount]

io scalar_packed_oob_read (idx: U32): U32 =>
  let buf = @array.fill 10 0u8
  if idx >= buf.length:
    return @panic "oob"
  return buf[idx].to_u32

io scalar_packed_oob_write (idx: U32): U32 =>
  let buf = @array.fill 16 1u8
  if idx >= buf.length:
    return @panic "oob"
  buf[idx] := 2u8
  return buf[0].to_u32

// Selective resize with Array.with_capacity + Array.extend_view + non-resized read array.
io run_extend_view (reps: U32): #[U32] =>
  let dict: #[U8] = b"alpha beta gamma delta"
  let spans: #[U32] = #[5u32, 100u32, 181u32, 277u32]
  let out: #[U8] = Array.with_capacity 2
  for i in 0 .. reps:
    let sp = spans[i & 3]
    let ds = sp >> 4
    let dl = sp & 15
    out := Array.extend_view self (dict.view ds (ds + dl))
    out := self.push ' '
  let h: U32 = 0
  for i in 0 .. out.length:
    h := self * 31 + out[i].to_u32
  return #[out.length, h]
"###);
    assert_eq!(scalar(&mut guest, "run_compose", 10), 60);
    let mut values = [0; 16];
    for (i, value) in values[..12].iter_mut().enumerate() {
        *value = 2 * i as u32 + 1;
    }
    for step in 0..8 {
        if step % 2 == 0 {
            let mut i = step;
            let mut j = i;
            loop {
                j = (j + 1) & 15;
                let v = values[j];
                if v == 0 {
                    break;
                }
                if v % 2 == 1 {
                    values[i] = v;
                    i = j;
                }
            }
            values[i] = 0;
        }
        values[(step + 4) & 15] += 2;
    }
    assert_eq!(scalar(&mut guest, "run_shift", ()), values.iter().sum());
    assert_eq!(
        lanes(&mut guest, "run_scalar_packed", 123456789),
        [9, 477, 1560, 20, 10]
    );
    unreachable(&mut guest, "scalar_packed_oob_read", 10);
    unreachable(&mut guest, "scalar_packed_oob_write", 16);
    let hash = b"alpha beta gamma delta alpha beta gamma delta "
        .iter()
        .fold(0u32, |h, &b| h.wrapping_mul(31).wrapping_add(u32::from(b)));
    let extended = lanes(&mut guest, "run_extend_view", 8);
    assert_eq!(extended[0], 46);
    assert_eq!(extended[1], hash);
}

#[test]
fn iteration_specializes_local_consumers_and_returns_owners() {
    let mut guest = run(include_str!(
        "../../../../compiler-goose/tests/fixtures/iteration_ownership.sq"
    ));
    assert_eq!(lanes(&mut guest, "project", 7), [7, 8]);
    assert_eq!(scalar(&mut guest, "first_missing", 4), 0);
    assert_eq!(scalar(&mut guest, "first_missing", 6), 6);
    assert_eq!(scalar(&mut guest, "run", 0), 2);
    assert_eq!(scalar(&mut guest, "run", 9), 3);
}

#[test]
fn repeated_record_scans_share_code_but_a_single_caller_inlines() {
    use super::helpers::{build, disassemble, guest, open};
    use squid_cli::project_client::BuildOptions;
    use squid_cli::test_harness::TempProject;

    let source = r#"
type Row is data = $Row { a: U32, b: U32, c: U32, d: U32, e: U32, f: U32, g: U32, h: U32, i: U32, j: U32, k: U32, l: U32 }
func sample (rows: &[Row]) -> (x: U32): U32 =>
  let total = x
  for r in rows:
    total := self + r.a + r.b + r.c + r.d + r.e + r.f + r.g + r.h + r.i + r.j + r.k + r.l
  for r in rows:
    total := self + r.a + r.b + r.c + r.d + r.e + r.f + r.g + r.h + r.i + r.j + r.k + r.l
  for r in rows:
    total := self + r.a + r.b + r.c + r.d + r.e + r.f + r.g + r.h + r.i + r.j + r.k + r.l
  return total
@[noinline]
func rows (n: U32) =>
  return #[$Row {a: n, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8, i: 9, j: 10, k: 11, l: 12}]
io run1 (n: U32) => sample (&(rows n)[..]) 1
"#;
    let project = TempProject::new().unwrap();
    project.write("main.sq", source).unwrap();
    let mut client = open(&project, BuildOptions::default());
    let single = build(&mut client);
    assert!(!disassemble(single.wasm()).contains("(func $named.sample#"));
    assert_eq!(scalar(&mut guest(&single), "run1", 1), 235);

    let more = r#"
io run2 (n: U32) => sample (&(rows n)[..]) 2
io run3 (n: U32) => sample (&(rows n)[..]) 3
io run4 (n: U32) => sample (&(rows n)[..]) 4
"#;
    client.set_files([("main.sq".into(), Some(format!("{source}{more}")))].into());
    let shared = build(&mut client);
    let wat = disassemble(shared.wasm());
    assert_eq!(wat.matches("(func $named.sample#").count(), 1);
    assert_eq!(wat.matches("call $named.sample#").count(), 4);
    let mut guest = guest(&shared);
    assert_eq!(scalar(&mut guest, "run1", 1), 235);
    assert_eq!(scalar(&mut guest, "run4", 2), 241);
}

#[test]
fn boxed_iteration_loads_used_fields_and_keeps_whole_values() {
    use super::helpers::{disassemble, guest, session};
    use squid_cli::project_client::BuildOptions;

    let built = session(
        r#"
type Block is data = $Block { a: U32, b: U32, c: U32, d: U32, e: U32, f: U32 }
type Row is data = $Row { first: Block, second: Block, third: Block, key: U32 }
func row (n: U32) =>
  let b = $Block { a: n, b: 1, c: 2, d: 3, e: 4, f: n + 5 }
  return $Row { first: b, second: b, third: b, key: n + 2 }
@[noinline]
func scan (rows: &[Row]) =>
  let total = 0u32
  for r in rows:
    total := self + r.key + r.third.f
  return total
io run (n: U32) =>
  let rows = #[row n, row (n + 10)]
  let copies: #[Row] = #[]
  for r in rows:
    copies := self.push r
  if copies.length < 2: return #[]
  return #[scan (&rows[..]), scan (&rows[1..]), scan (&rows[2..]), copies[0].second.a, copies[1].key]
"#,
        &BuildOptions::default(),
    );
    let wat = disassemble(built.wasm());
    let scan = wat
        .split_once("(func $named.scan#")
        .unwrap()
        .1
        .split("\n  (func ")
        .next()
        .unwrap();
    assert!(
        scan.contains("loop") && !scan.contains("memory.copy"),
        "{scan}"
    );
    assert_eq!(lanes(&mut guest(&built), "run", 3), [46, 33, 0, 3, 15]);
}

#[test]
fn adjacent_stores_share_a_checked_range_across_imports() {
    use super::helpers::{build, disassemble, guest, open};
    use squid_cli::project_client::BuildOptions;
    use squid_cli::test_harness::TempProject;
    let project = TempProject::new().unwrap();
    let helper = r#"
pub func put (i: U32) -> (v: (U32, U32, U32, U32)) -> (dst: own #[U32]): #[U32] =>
  return @simd.store dst i v
"#;
    project.write("writer.sq", helper).unwrap();
    project
        .write(
            "main.sq",
            r#"
import { put } from "./writer"
import * as simd from "std/simd"
@[noinline]
func bytes (i: U32) -> (dst: own #[U8]): #[U8] =>
  let v = simd.u8_splat 42u8
  dst := simd.store_u8x16 i v self
  return simd.store_u8x16 (i + 16) v dst
io byte_tail (i: U32) =>
  let output = bytes i (@array.fill 32 0u8)
  return output[31].to_u32
@[noinline]
func pack (i: U32) -> (dst: own #[U32]): #[U32] =>
  dst := put i (1, 2, 3, 4) self
  dst := put (i + 4) (5, 6, 7, 8) self
  return @simd.store dst (i + 8) (9, 10, 11, 12)
io write (i: U32) => pack i (@array.fill 13 0u32)
io short (size: U32) => pack 0 (@array.fill size 0u32)
"#,
        )
        .unwrap();
    let mut client = open(
        &project,
        BuildOptions {
            runtime_index_checks: true,
            ..BuildOptions::default()
        },
    );
    let result = build(&mut client);
    let wat = disassemble(result.wasm());
    let pack = wat
        .split_once("(func $named.pack#")
        .unwrap()
        .1
        .split("\n  (func ")
        .next()
        .unwrap();
    assert_eq!(pack.matches("i32.gt_u").count(), 1, "{pack}");
    let bytes = wat
        .split_once("(func $named.bytes#")
        .unwrap()
        .1
        .split("\n  (func ")
        .next()
        .unwrap();
    assert_eq!(bytes.matches("i32.gt_u").count(), 1, "{bytes}");
    let mut instance = guest(&result);
    assert_eq!(scalar(&mut instance, "byte_tail", 0), 42);
    unreachable(&mut instance, "byte_tail", 1);
    assert_eq!(
        lanes(&mut instance, "write", 1),
        (0..=12).collect::<Vec<_>>()
    );
    unreachable(&mut instance, "write", 2);
    unreachable(&mut instance, "write", u32::MAX - 3);
    for size in [0, 3, 7, 11] {
        unreachable(&mut instance, "short", size);
    }
    // The second call now writes beyond the end, even with i = 0.
    let shifted = helper.replace("dst i v", "dst (i + 9) v");
    client.set_files([("writer.sq".into(), Some(shifted))].into());
    let changed = build(&mut client);
    unreachable(&mut guest(&changed), "write", 0);
}

#[test]
fn static_tables_use_caller_bounds_and_unsigned_remainders() {
    use super::helpers::{build, disassemble, guest, open};
    use squid_cli::project_client::BuildOptions;
    use squid_cli::test_harness::TempProject;
    let project = TempProject::new().unwrap();
    let source = r#"
const sizes: #[U32] = #[2, 4, 6, 8, 10, 12, 14]
const count: U32 = 7
func lookup (special: Bool) -> (i: U32): U32 =>
  return if special and i == 3 then 1 else sizes[i]
io scan (start: U32): U32 =>
  let total = 0u32
  for i in start .. count:
    total := self + lookup (start == 0) i
  return total
io wrapped (i: U32): U32 => lookup false (i % count)
io unchecked_input (i: U32): U32 => lookup false i
"#;
    project.write("main.sq", source).unwrap();
    let mut client = open(
        &project,
        BuildOptions {
            runtime_index_checks: true,
            ..BuildOptions::default()
        },
    );
    let result = build(&mut client);
    let wat = disassemble(result.wasm());
    for name in ["scan", "wrapped"] {
        let body = wat
            .split_once(&format!("(func $named.{name}#"))
            .unwrap()
            .1
            .split("\n  (func ")
            .next()
            .unwrap();
        assert!(
            body.contains("i32.load") && !body.contains("unreachable"),
            "{body}"
        );
    }
    let mut instance = guest(&result);
    assert_eq!(scalar(&mut instance, "scan", 0), 49);
    assert_eq!(scalar(&mut instance, "scan", 6), 14);
    assert_eq!(scalar(&mut instance, "scan", u32::MAX), 0);
    assert_eq!(scalar(&mut instance, "wrapped", u32::MAX), 8);
    unreachable(&mut instance, "unchecked_input", 7);
    // Rebuild with the same table and a larger bound. Both reads now need guards.
    let edited = source.replace("count: U32 = 7", "count: U32 = 8");
    client.set_files([("main.sq".into(), Some(edited))].into());
    let mut changed = guest(&build(&mut client));
    unreachable(&mut changed, "wrapped", u32::MAX);
    unreachable(&mut changed, "scan", 6);
}
