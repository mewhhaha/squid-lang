use super::helpers::*;
use squid_cli::test_harness::{BuildOptions, BuildResult};
use squid_cli::wasm_abi::extract_custom_sections;
use wtime_runtime::{Config, ErrorKind, RunOutcome, Value};

fn project_build(source: &str, single_shot: bool) -> BuildResult {
    build_project(
        &[("main.sq", source)],
        &BuildOptions {
            single_shot,
            ..BuildOptions::default()
        },
    )
}

fn single_shot(source: &str) -> BuildResult {
    project_build(source, true)
}

#[test]
fn nullable_niche_sums() {
    let result = project_build(
        r###"
import * as bytes from "std/bytes"

func next_step (x: U32): Maybe (U32, U32) =>
  if x == 0:
    return $Nothing
  return $Just (x * 3, x - 1)

@[cold]
func boxed_pair (k: U32): Maybe (U32, U32) =>
  if k == 0:
    return $Nothing
  return $Just (k + 100, k + 200)

func mixed_next (mode: U32) -> (k: U32) -> (existing: Maybe (U32, U32)): Maybe (U32, U32) =>
  if mode == 0:
    return $Nothing
  if mode == 1:
    return $Just (k, k * 2)
  if mode == 2:
    return existing
  return boxed_pair k

func nested_outer (x: U32): Maybe (U32, U32) =>
  if let $Just (p, q) = next_step x:
    return $Just (p + 1, q)
  return $Nothing

io sum_lines (input: &[U8]): U32 =>
  let total: U32 = 0
  for line in bytes.lines input:
    if let $Just n = bytes.parse_u32_view line:
      total := self + n
  return total

io test_control (x: U32): U32 =>
  let acc: U32 = 0
  let cur: U32 = x
  for ever:
    let $Just (v, rest) = next_step cur else:
      break
    acc := self + v
    cur := rest
  let n_val: U32 = 999
  if let $Just (a, b) = nested_outer x:
    n_val := a + b
  return acc * 10000 + n_val

io test_mixed (mode: U32): U32 =>
  let saved: Maybe (U32, U32) = if mode == 9 then $Nothing else $Just (7, 11)
  let m = if mode == 9 then 2 else mode
  return case mixed_next m 5 saved of
    $Nothing => 0
    $Just (a, b) => a * 1000 + b
"###,
        false,
    );
    let mut guest = guest(&result);
    check(&mut guest, "sum_lines", bytes(""), U32(0));
    check(
        &mut guest,
        "sum_lines",
        bytes("10\n20\r\n30\nbad\n5"),
        U32(65),
    );
    check(&mut guest, "test_control", U32(0), U32(999));
    check(&mut guest, "test_control", U32(3), U32(180012));
    check(&mut guest, "test_mixed", U32(0), U32(0));
    check(&mut guest, "test_mixed", U32(1), U32(5010));
    check(&mut guest, "test_mixed", U32(2), U32(7011));
    check(&mut guest, "test_mixed", U32(9), U32(0));
    check(&mut guest, "test_mixed", U32(3), U32(105205));
}

#[test]
fn aggregate_direct_view_provenance() {
    let result = project_build(
        r###"
import * as bytes from "std/bytes"

type Cursor is data = $Cursor {
  view: &[U8],
  step: U32,
}

func advance_switch (c: Cursor) -> (fallback: &[U8]): Cursor =>
  if c.step == 0:
    return $Cursor { view: fallback, step: 1 }
  return $Cursor { view: c.view, step: c.step + 1 }

func Cursor.bump (self: Cursor) -> (fallback: &[U8]): Cursor =>
  if self.step == 0:
    return $Cursor { view: fallback, step: 1 }
  return $Cursor { view: self.view, step: self.step + 1 }

io sum_host_lines (input: &[U8]): U32 =>
  let acc: U32 = 0
  for line in bytes.lines input:
    if line.length > 0:
      acc := self + U8.to_u32 line[0]
  return acc

// Soundness negative #1: carry starts as host_ro view (mem 1), switches to guest view (mem 0) in loop.
io switch_direct (input: &[U8]): U32 =>
  let local_arr: #[U8] = #[71u8, 72u8, 73u8]
  let c = $Cursor { view: input, step: 0 }
  let sum: U32 = 0
  for i in 0..2:
    if c.view.length > 0:
      sum := self * 1000 + U8.to_u32 c.view[0]
    c := advance_switch c (&local_arr[0..local_arr.length])
  return sum

// Soundness negative #2: same switch through method projection dispatch (c.bump).
io switch_method (input: &[U8]): U32 =>
  let local_arr: #[U8] = #[81u8, 82u8, 83u8]
  let c = $Cursor { view: input, step: 0 }
  let sum: U32 = 0
  for i in 0..2:
    if c.view.length > 0:
      sum := self * 1000 + U8.to_u32 c.view[0]
    c := c.bump (&local_arr[0..local_arr.length])
  return sum

// Soundness negative #3: dynamic if-merge between host_ro view and guest view inside tuple.
io dynamic_merge (input: &[U8]): U32 =>
  let local_arr: #[U8] = #[91u8, 92u8]
  let p0: (&[U8], U32) = if input.length > 2 then (input, 1) else (&local_arr[0..local_arr.length], 2)
  let p1: (&[U8], U32) = if input.length > 10 then (input, 3) else (&local_arr[0..local_arr.length], 4)
  let (v0, t0) = p0
  let (v1, t1) = p1
  if v0.length > 0 and v1.length > 0:
    return U8.to_u32 v0[0] * 1000 + U8.to_u32 v1[0] + t0 + t1
  return 0
"###,
        false,
    );
    let mut guest = guest(&result);
    let big_text = format!("{}\n", "A".repeat(70)).repeat(1050);
    assert!(big_text.len() > 70_000);
    check(
        &mut guest,
        "sum_host_lines",
        bytes(big_text),
        U32(1050 * 65),
    );
    check(&mut guest, "switch_direct", bytes("ABC"), U32(65071));
    check(&mut guest, "switch_method", bytes("ABC"), U32(65081));
    check(&mut guest, "dynamic_merge", bytes("ABC"), U32(65096));
    check(&mut guest, "dynamic_merge", bytes("A"), U32(91097));
}

#[test]
fn in_place_tuple_carries() {
    let result = project_build(
        r###"
func insert_top3 (a: U32) -> (b: U32) -> (c: U32) -> (v: U32): (U32, U32, U32) =>
  if v >= a:
    return (v, a, b)
  if v >= b:
    return (a, v, b)
  if v >= c:
    return (a, b, v)
  return (a, b, c)

func rot3 (a: U32) -> (b: U32) -> (c: U32): (U32, U32, U32) =>
  return (b, c, a)

func swap2 (a: U32) -> (b: U32): (U32, U32) =>
  return (b, a)

io top3_sum (xs: #[U32]): U32 =>
  let top: (U32, U32, U32) = (0, 0, 0)
  for x in xs:
    let (a, b, c) = top
    top := insert_top3 a b c x
  let (a, b, c) = top
  return a * 10000 + b * 100 + c

io test_cycles (steps: U32): U32 =>
  let tri: (U32, U32, U32) = (1, 2, 3)
  let pair: (U32, U32) = (10, 20)
  for i in 0..steps:
    let (a, b, c) = tri
    tri := rot3 a b c
    if (i & 1) == 0:
      let (x, y) = pair
      pair := swap2 x y
  let (a, b, c) = tri
  let (x, y) = pair
  return a * 10000 + b * 1000 + c * 100 + x + y * 2
"###,
        false,
    );
    let mut guest = guest(&result);
    check(
        &mut guest,
        "top3_sum",
        words([5, 12, 3, 12, 7, 1, 9]),
        U32(121209),
    );
    check(&mut guest, "top3_sum", words([4]), U32(40000));
    check(&mut guest, "top3_sum", words([8, 8, 8, 8]), U32(80808));
    check(&mut guest, "test_cycles", U32(0), U32(12350));
    check(&mut guest, "test_cycles", U32(1), U32(23140));
    check(&mut guest, "test_cycles", U32(2), U32(31240));
    check(&mut guest, "test_cycles", U32(3), U32(12350));
}

#[test]
fn bitmask_popcnt_constant_switch() {
    let result = project_build(
        r###"
type SmallDom = 1 | 5 | 9 | 13 | 20

func color_or_panic (b: U8): U32 =>
  return case b of
    'b' => 0
    'g' => 1
    'r' => 2
    'w' => 3
    'y' => 4
    _ => @panic "bad color"

func color_default (b: U8): U32 =>
  return case b of
    'b' => 0
    'g' => 1
    'r' => 2
    'w' => 3
    'y' => 4
    other => U8.to_u32 other + 100

// 12 active cases (uses i64 packed nibble table) across span 30
func twelve_cases (x: U32): U32 =>
  return case x of
    10 => 0
    11 => 1
    13 => 2
    16 => 3
    19 => 4
    20 => 5
    23 => 6
    25 => 7
    28 => 8
    31 => 9
    35 => 12
    39 => 15
    _ => 99

// Signed negative I32 range (span 26)
func signed_switch (x: I32): U32 =>
  return case x of
    -10i32 => 1
    -5i32 => 2
    0i32 => 3
    5i32 => 4
    15i32 => 5
    _ => 77

// Unsigned U32 near 0xffffffff (span 32, includes d == 0 and d == 31)
func high_u32_switch (x: U32): U32 =>
  return case x of
    0xffffffe0u32 => 2
    0xffffffe5u32 => 6
    0xfffffff0u32 => 11
    0xffffffffu32 => 14
    _ => 88

// Exhaustive literal domain with no wildcard
func domain_switch (x: SmallDom): U32 =>
  return case x of
    1 => 3
    5 => 7
    9 => 11
    13 => 14
    20 => 15

io run_color_panic (b: U8): U32 => return color_or_panic b
io run_color_default (b: U8): U32 => return color_default b
io run_twelve (x: U32): U32 => return twelve_cases x
io run_signed (x: I32): U32 => return signed_switch x
io run_high (x: U32): U32 => return high_u32_switch x
io run_domain (k: U32): U32 =>
  if k == 0:
    return domain_switch 1
  if k == 1:
    return domain_switch 5
  if k == 2:
    return domain_switch 9
  if k == 3:
    return domain_switch 13
  return domain_switch 20
"###,
        false,
    );
    let mut guest = guest(&result);
    for (code, expected) in [(b'b', 0), (b'g', 1), (b'r', 2), (b'w', 3), (b'y', 4)] {
        check(&mut guest, "run_color_panic", U8(code), U32(expected));
        check(&mut guest, "run_color_default", U8(code), U32(expected));
    }
    for bad in [0, 97, 99, 100, 104, 115, 122, 255] {
        guest.call_expect_trap("run_color_panic", U8(bad));
        check(
            &mut guest,
            "run_color_default",
            U8(bad),
            U32(u32::from(bad) + 100),
        );
    }
    let twelve = [
        (10, 0),
        (11, 1),
        (13, 2),
        (16, 3),
        (19, 4),
        (20, 5),
        (23, 6),
        (25, 7),
        (28, 8),
        (31, 9),
        (35, 12),
        (39, 15),
    ];
    for x in [0, 9].into_iter().chain(10..45).chain([100, u32::MAX]) {
        let expected = twelve
            .iter()
            .find(|&&(key, _)| key == x)
            .map_or(99, |&(_, value)| value);
        check(&mut guest, "run_twelve", U32(x), U32(expected));
    }
    let signed = [(-10, 1), (-5, 2), (0, 3), (5, 4), (15, 5)];
    for x in [
        i32::MIN,
        -100,
        -11,
        -10,
        -9,
        -5,
        -1,
        0,
        1,
        5,
        14,
        15,
        16,
        100,
        i32::MAX,
    ] {
        let expected = signed
            .iter()
            .find(|&&(key, _)| key == x)
            .map_or(77, |&(_, value)| value);
        check(&mut guest, "run_signed", I32(x), U32(expected));
    }
    for (x, expected) in [
        (0xffffffe0, 2),
        (0xffffffe5, 6),
        (0xfffffff0, 11),
        (0xffffffff, 14),
    ] {
        check(&mut guest, "run_high", U32(x), U32(expected));
    }
    for bad in [0, 1, 31, 32, 0xffffffdf, 0xffffffe1, 0xfffffffe] {
        check(&mut guest, "run_high", U32(bad), U32(88));
    }
    check(&mut guest, "run_domain", U32(0), U32(3));
    check(&mut guest, "run_domain", U32(1), U32(7));
    check(&mut guest, "run_domain", U32(2), U32(11));
    check(&mut guest, "run_domain", U32(3), U32(14));
    check(&mut guest, "run_domain", U32(4), U32(15));
}

#[test]
fn single_shot_static_storage_recursion_and_native_divrem() {
    let build = single_shot(
        r###"
const WEIGHTS: #[U32] = #[10, 20, 30, 40, 50, 60, 70, 80]

io solve (input: &[U8]): U32 =>
  if input.length == 0:
    @panic "empty input"
  let counts = Array.create 1000 0u32
  let seeded = Array.create 16 7u32
  for i in 0..input.length:
    let b = U8.to_u32 input[i]
    let idx = (b * 13 + i) % 1000
    counts[idx] := self + 1
  let sum: U32 = 0
  for i in 0..1000:
    sum := self + counts[i] * ((i % 7) + 1)
  for j in 0..16:
    sum := self + seeded[j]
  // Verify .rodata WEIGHTS was never overwritten by .bss scratch writes!
  for k in 0..WEIGHTS.length:
    sum := self + WEIGHTS[k]
  return sum
"###,
    );
    let raw = RawModule::new(build.wasm(), Config::default());
    let (mut store, instance) = raw.instantiate().unwrap();
    let sections = extract_custom_sections(build.wasm(), "squid:single_shot").unwrap();
    assert_eq!(sections.len(), 1);
    let ptr = u32::from_le_bytes(sections[0][1..5].try_into().unwrap());
    assert!(
        ptr >= 2048 + 1000 * 4 + 16 * 4 + 8 * 4,
        "expected .bss and .rodata before input, got {ptr}"
    );
    let data: Vec<u8> = (0..=255).collect();
    let mem = memory(&store, instance);
    store.write_memory(mem, u64::from(ptr), &data).unwrap();
    let mut counts = [0u32; 1000];
    for (i, &byte) in data.iter().enumerate() {
        counts[(usize::from(byte) * 13 + i) % 1000] += 1;
    }
    let expected = counts
        .iter()
        .enumerate()
        .map(|(i, count)| count * ((i % 7) as u32 + 1))
        .sum::<u32>()
        + 16 * 7
        + (1..=8).map(|i| i * 10).sum::<u32>();
    assert_eq!(
        raw_u32(&mut store, instance, "solve", &[ptr, data.len() as u32]),
        expected
    );
    let trap = invoke_raw(
        &mut store,
        instance,
        "solve",
        &[Value::I32(ptr as i32), Value::I32(0)],
    )
    .unwrap_err();
    assert_eq!(trap.kind, ErrorKind::Trap, "{trap}");

    let build = single_shot(
        r###"
io rec_sum (depth: U32): U32 =>
  let buf = Array.create 8 0u32
  buf[0] := depth + 10
  buf[7] := depth * 3 + 1
  let child = if depth > 0 then rec_sum (depth - 1) else 0
  return buf[0] + buf[7] + child
"###,
    );
    let (mut store, instance) = RawModule::new(build.wasm(), Config::default())
        .instantiate()
        .unwrap();
    assert_eq!(raw_u32(&mut store, instance, "rec_sum", &[4]), 95);

    let build = single_shot(
        r###"
io check_u32 (x: U32): U32 =>
  let a = (x / 3) ^ (x % 3)
  let b = (x / 7) ^ (x % 7)
  let c = (x / 10) ^ (x % 10)
  let d = (x / 1000) ^ (x % 1000)
  return a ^ b ^ c ^ d

io check_u64 (x: U64): U64 =>
  let a = (x / 3u64) ^ (x % 3u64)
  let b = (x / 7u64) ^ (x % 7u64)
  let c = (x / 10u64) ^ (x % 10u64)
  let d = (x / 1000u64) ^ (x % 1000u64)
  return a ^ b ^ c ^ d
"###,
    );
    let (mut store, instance) = RawModule::new(build.wasm(), Config::default())
        .instantiate()
        .unwrap();
    for x in [
        0,
        1,
        2,
        3,
        6,
        7,
        9,
        10,
        999,
        1000,
        1001,
        0x7fff_ffff,
        0x8000_0000,
        u32::MAX,
    ] {
        let expected = [3, 7, 10, 1000]
            .into_iter()
            .fold(0, |acc, d| acc ^ (x / d) ^ (x % d));
        assert_eq!(raw_u32(&mut store, instance, "check_u32", &[x]), expected);
    }
    for x in [
        0,
        1,
        2,
        3,
        6,
        7,
        9,
        10,
        999,
        1000,
        1001,
        0xffff_ffff,
        0x1_0000_0000,
        0x7fff_ffff_ffff_ffff,
        0x8000_0000_0000_0000,
        u64::MAX,
    ] {
        let expected = [3, 7, 10, 1000]
            .into_iter()
            .fold(0, |acc, d| acc ^ (x / d) ^ (x % d));
        assert_eq!(
            invoke_raw(&mut store, instance, "check_u64", &[Value::I64(x as i64)]).unwrap(),
            RunOutcome::Returned(vec![Value::I64(expected as i64)]),
        );
    }
}

#[test]
fn in_place_iterator_carries() {
    let result = project_build(
        r###"
type SwapIter is data = $SwapIter { a: U32, b: U32, left: U32 }
func SwapIter.iter (self: SwapIter): SwapIter => self
func SwapIter.next (self: SwapIter): Maybe (U32, SwapIter) =>
  if self.left == 0:
    return $Nothing
  return $Just (self.a, $SwapIter { a: self.b, b: self.a + self.b, left: self.left - 1 })

type TagItem is data = $Zero | $Val U32

func next_tagged (k: U32): Maybe (TagItem, U32) =>
  if k == 0:
    return $Nothing
  if (k & 1) == 0:
    return $Just ($Zero, k - 1)
  return $Just ($Val (k * 10), k - 1)

io fib_iter (n: U32): U32 =>
  let sum: U32 = 0
  for x in $SwapIter { a: 1, b: 1, left: n }:
    sum := self + x
  return sum

// Negative #1: manual loop reads old cursor AFTER next_step -> must not clobber old cursor!
io manual_read_old (n: U32): U32 =>
  let cur = $SwapIter { a: 2, b: 5, left: n }
  let acc: U32 = 0
  for ever:
    let $Just (v, rest) = cur.next else:
      break
    // Uses old cur.b AFTER rest is produced!
    acc := self + v * 10 + cur.b
    cur := rest
  return acc

// Negative #2: manual loop reads carry.outgoing after loop exits (both $Nothing and mid-body break)!
io manual_outgoing (packed: U32): U32 =>
  let n = packed / 1000
  let stop_at = packed % 1000
  let cur = $SwapIter { a: 1, b: 2, left: n }
  for ever:
    let $Just (v, rest) = cur.next else:
      break
    cur := rest
    if v >= stop_at:
      break
  return cur.a * 10000 + cur.b * 100 + cur.left

// Negative #3: refutable item pattern ($Val x) inside $Just with outgoing cursor read!
io refutable_item (start: U32): U32 =>
  let cur: U32 = start
  let acc: U32 = 0
  for ever:
    let $Just ($Val v, rest) = next_tagged cur else:
      break
    acc := self + v
    cur := rest
  return acc * 100 + cur
"###,
        false,
    );
    let mut guest = guest(&result);
    check(&mut guest, "fib_iter", U32(0), U32(0));
    check(&mut guest, "fib_iter", U32(1), U32(1));
    check(&mut guest, "fib_iter", U32(6), U32(20));
    check(&mut guest, "manual_read_old", U32(3), U32(164));
    check(&mut guest, "refutable_item", U32(5), U32(5004));
    check(&mut guest, "refutable_item", U32(0), U32(0));
}

#[test]
fn bounds_elimination_and_oob_soundness() {
    let result = project_build(
        r###"
import * as bytes from "std/bytes"

// Positive: both host_ro (&[U8]) and guest (#[U8]) subslice and index-1 patterns
io count_stripped_len (input: &[U8]): U32 =>
  let total: U32 = 0
  for line in bytes.lines input:
    total := self + line.length
  return total

io guest_lines_len (arr: #[U8]): U32 =>
  let v = &arr[0..arr.length]
  let total: U32 = 0
  for line in bytes.lines v:
    total := self + line.length
  return total

// Positive: inverted polarity (else arm is x - 1)
io inverted_trim (input: &[U8]): U32 =>
  let start: U32 = 0
  for i in start..input.length:
    if input[i] == 10:
      let end = if i <= start or input[i - 1] != 13 then i else i - 1
      return (&input[start..end]).length
  return input.length

// Negative #1: unguarded (i - 1) at i == 0 without i > 0 MUST trap on view slice!
// First byte encodes i, rest is payload view.
io bad_sub1 (input: &[U8]): U32 =>
  if input.length < 2:
    return 0
  let i = U8.to_u32 input[0]
  let payload = &input[1..input.length]
  if i < payload.length:
    return (payload.view (i - 1) i).length
  return 0

// Negative #2: 'or' instead of 'and' does NOT prove index > start -> MUST trap at index == 0 when flag is true!
io bad_or_slice (input: &[U8]): U32 =>
  if input.length < 2:
    return 0
  let flag = input[0] != 0
  let payload = &input[1..input.length]
  let start: U32 = 0
  for i in start..payload.length:
    let end = if i > start or flag then i - 1 else i
    return (payload.view start end).length
  return 0

// Negative #3: start > end or end > length MUST trap!
io bad_slice (input: &[U8]): U32 =>
  if input.length < 2:
    return 0
  let s = U8.to_u32 input[0]
  let e = U8.to_u32 input[1]
  let payload = &input[2..input.length]
  return (payload.view s e).length
"###,
        false,
    );
    let mut guest = guest(&result);
    for (text, expected) in [
        ("", 0),
        ("\n", 0),
        ("\r\n", 0),
        ("\r", 1),
        ("a", 1),
        ("a\nb\r\nc", 3),
        ("hello\r\nworld\n", 10),
    ] {
        for name in ["count_stripped_len", "guest_lines_len"] {
            check(&mut guest, name, bytes(text), U32(expected));
        }
    }
    check(&mut guest, "inverted_trim", bytes("\n"), U32(0));
    check(&mut guest, "inverted_trim", bytes("\r\n"), U32(0));
    check(&mut guest, "inverted_trim", bytes("abc\r\n"), U32(3));
    check(&mut guest, "inverted_trim", bytes("abc\n"), U32(3));
    check(&mut guest, "bad_sub1", bytes([1, 97, 98]), U32(1));
    check(&mut guest, "bad_or_slice", bytes([0, 97, 98]), U32(0));
    check(
        &mut guest,
        "bad_slice",
        bytes([1, 3, 97, 98, 99, 100]),
        U32(2),
    );

    guest.call_expect_trap("bad_sub1", bytes([0, 97, 98]));
    guest.call_expect_trap("bad_or_slice", bytes([1, 97, 98]));
    guest.call_expect_trap("bad_slice", bytes([3, 1, 97, 98, 99, 100]));
    guest.call_expect_trap("bad_slice", bytes([0, 5, 97, 98, 99, 100]));
}

#[test]
fn unsigned_range_checks_short_circuit_and_parsing() {
    let result = project_build(
        r###"
import * as bytes from "std/bytes"

type TriSum is data = $Empty | $One U32 | $Two (U32, U32)

io u8_out (b: U8): Bool => return b < 48 or b > 57
io u8_out_rev (b: U8): Bool => return b > 57 or b < 48
io u8_out_le_ge (b: U8): Bool => return b <= 47 or b >= 58
io u8_in (b: U8): Bool => return b >= 9 and b <= 13
io u8_in_flip (b: U8): Bool => return 9 <= b and b <= 13
io u8_in_strict (b: U8): Bool => return b > 8 and b < 14
io u8_edge_zero (b: U8): Bool => return b < 0 or b > 5
io u8_edge_max (b: U8): Bool => return b >= 250 and b <= 255
io u8_singleton (b: U8): Bool => return b >= 42 and b <= 42
io u8_inverted_or (b: U8): Bool => return b < 50 or b > 40
io u8_inverted_and (b: U8): Bool => return b >= 50 and b <= 40

io u32_out (x: U32): Bool => return x < 100 or x > 200
io u32_in (x: U32): Bool => return x >= 0xfffffff0u32 and x <= 0xffffffffu32
io u32_edge_hi (x: U32): Bool => return x < 1 or x > 0xffffffffu32

// Short-circuit preservation: RHS reads arr[x] which traps if evaluated when x >= arr.length!
io sc_or (x: U32): Bool =>
  let arr: #[U8] = #[7u8, 0u8, 5u8]
  return x >= arr.length or arr[x] == 0

io sc_and (x: U32): Bool =>
  let arr: #[U8] = #[7u8, 0u8, 5u8]
  return x < arr.length and arr[x] == 7

func make_maybe (k: U32): Maybe U32 =>
  if k == 0:
    return $Nothing
  if (k & 1) == 0:
    return $Nothing
  return $Just (k * 100 + 7)

func make_tri (k: U32): TriSum =>
  if k == 0:
    return $Empty
  if k == 1:
    return $One 777
  if k == 2:
    return $Two (11, 22)
  return $Empty

io test_unit_deliver (n: U32): U32 =>
  let acc: U32 = 0
  for k in 0..n:
    let m = make_maybe k
    let dm = case m of
      $Nothing => 1
      $Just v => v
    acc := self + dm
    let t = make_tri (k % 4)
    let dt = case t of
      $Empty => 2
      $One x => x
      $Two (a, b) => a + b
    acc := self + dt
  return acc

io parse_view_code (input: &[U8]): U64 =>
  return case bytes.parse_u32_view input of
    $Nothing => 0xffffffffffffffffu64
    $Just v => U32.to_u64 v

io parse_bytes_code (arr: #[U8]): U64 =>
  return case bytes.parse_u32 arr 0 arr.length of
    $Nothing => 0xffffffffffffffffu64
    $Just v => U32.to_u64 v
"###,
        false,
    );
    let mut guest = guest(&result);
    for b in 0..=255u8 {
        for (name, expected) in [
            ("u8_out", !(48..=57).contains(&b)),
            ("u8_out_rev", !(48..=57).contains(&b)),
            ("u8_out_le_ge", b <= 47 || b >= 58),
            ("u8_in", (9..=13).contains(&b)),
            ("u8_in_flip", (9..=13).contains(&b)),
            ("u8_in_strict", b > 8 && b < 14),
            ("u8_edge_zero", b > 5),
            ("u8_edge_max", b >= 250),
            ("u8_singleton", b == 42),
            ("u8_inverted_or", true),
            ("u8_inverted_and", false),
        ] {
            check(&mut guest, name, U8(b), Bool(expected));
        }
    }
    for x in [
        0, 1, 99, 100, 150, 200, 201, 0x7fffffff, 0x80000000, 0xffffffef, 0xfffffff0, 0xfffffffe,
        0xffffffff,
    ] {
        check(
            &mut guest,
            "u32_out",
            U32(x),
            Bool(!(100..=200).contains(&x)),
        );
        check(&mut guest, "u32_in", U32(x), Bool(x >= 0xfffffff0));
        check(&mut guest, "u32_edge_hi", U32(x), Bool(x == 0));
    }
    for (name, input, expected) in [
        ("sc_or", 10, true),
        ("sc_or", 1, true),
        ("sc_or", 0, false),
        ("sc_and", 10, false),
        ("sc_and", 0, true),
        ("sc_and", 1, false),
    ] {
        check(&mut guest, name, U32(input), Bool(expected));
    }
    check(&mut guest, "test_unit_deliver", U32(5), U32(1233));

    const NONE: u64 = u64::MAX;
    for (input, expected) in [
        (&b""[..], NONE),
        (b"0", 0),
        (b"000000000000000000000042", 42),
        (b"4294967295", 4294967295),
        (b"4294967296", NONE),
        (b"4294967299", NONE),
        (b"99999999999999999999999999", NONE),
        (b"/", NONE),
        (b":", NONE),
        (b"12a", NONE),
        (b" 12", NONE),
        (b"12 ", NONE),
        (b"\0", NONE),
        (&[0xff], NONE),
    ] {
        check(&mut guest, "parse_view_code", bytes(input), U64(expected));
        check(&mut guest, "parse_bytes_code", bytes(input), U64(expected));
    }
}

#[test]
fn single_shot_zero_bss_elides_fill_and_folds_offsets() {
    let result = single_shot(
        r###"
io test_bss (idx: U32): U32 =>
  let zeros: #[64; _] = Array.create 64 0u32
  let nines: #[16; _] = Array.create 16 9u32
  zeros[0] := 100
  zeros[63] := 200
  if idx < zeros.length:
    zeros[idx] := self + 5
  let total: U32 = 0
  for i in 0..zeros.length:
    total := self + zeros[i]
  for j in 0..nines.length:
    total := self + nines[j]
  return total
"###,
    );
    let raw = RawModule::new(result.wasm(), Config::default());
    let functions = Functions::new(result.wasm(), &raw.module);
    let entry = Functions::export(&raw.module, "test_bss");
    let entry_body = functions.instructions(entry).unwrap();
    let bodies: Vec<_> = std::iter::once(entry)
        .chain(entry_body.calls)
        .filter_map(|index| functions.instructions(index))
        .collect();
    assert!(
        bodies.iter().all(|body| !body.memory_fill),
        "zero .bss should elide memory.fill"
    );
    assert!(
        bodies
            .iter()
            .any(|body| body.i32_loads.contains(&(2, 2048))),
        "expected a static .bss load with offset 2048"
    );
    assert!(
        bodies
            .iter()
            .any(|body| body.i32_stores.contains(&(2, 2048))),
        "expected a static .bss store with offset 2048"
    );

    let (mut store, instance) = raw.instantiate().unwrap();
    assert_eq!(raw_u32(&mut store, instance, "test_bss", &[17]), 449);
    let (mut store, instance) = raw.instantiate().unwrap();
    assert_eq!(raw_u32(&mut store, instance, "test_bss", &[64]), 444);
}

#[test]
fn direct_branch_on_variant_inlining() {
    let result = project_build(
        r###"
type Trace is effect = U32 -> U32
type OptU32 is data = $None | $Val U32

func inline_u32 (x: U32): Maybe U32 =>
  if x == 0:
    return $Nothing
  if x == 7:
    return $Nothing
  return $Just (x * 10 + 1)

@[cold]
func cold_u32 (x: U32): Maybe U32 =>
  if x == 0:
    return $Nothing
  return $Just (x + 500)

func dynamic_u32 (mode: U32) -> (saved: Maybe U32): Maybe U32 =>
  if mode == 0:
    return $Nothing
  if mode == 1:
    return saved
  return cold_u32 mode

func effect_u32 (x: U32): Maybe U32 =>
  let total: U32 = 10
  handler h_trace: Trace => delta =>
    total := self + delta
    return total
  let v = @handle h_trace (func () =>
    use r <- Trace x
    return r
  )
  if x == 0:
    return $Nothing
  return $Just (total + v)

func effect_nested_u32 (x: U32): Maybe U32 ! {Trace} =>
  use v <- Trace x
  if x == 0:
    return $Nothing
  return $Just v

io test_branch_variant (x: U32): U32 =>
  // 1. if-let with scalar merge (no else)
  let s: U32 = 3
  if let $Just v = inline_u32 x:
    s := self + v
  // 2. if-let with DirectArray merge (no else)
  let arr: #[U32] = #[0, 0, 0, 0, 0, 0, 0, 0]
  if let $Just v = inline_u32 x:
    let slot = v & 7
    arr[slot] := self + 1
  // 3. Swapped match arms ($Nothing first, $Just second)
  let swapped: U32 = case inline_u32 x of
    $Nothing => 70
    $Just v => v + 2
  // 4. Cold non-inlined fallback
  let cold_res: U32 = case cold_u32 x of
    $Just v => v
    $Nothing => 9
  // 5. Direct Tag.construct scrutinees
  let direct_none: U32 = case $None of
    $Val v => v
    $None => 11
  let direct_some: U32 = case $Val 13u32 of
    $Val v => v
    $None => 0
  // 6. let-else on flat nominal inside a loop
  let loop_sum: U32 = 0
  let k: U32 = if x > 4 then 4 else x
  for ever:
    let $Just v = inline_u32 k else:
      break
    loop_sum := self + v
    k := self - 1
  let arr_sum: U32 = 0
  for i in 0..arr.length:
    arr_sum := self + arr[i]
  return s + arr_sum * 100 + swapped + cold_res + direct_none + direct_some + loop_sum

io test_dynamic_and_effects (packed: U32): U32 =>
  let mode = packed / 100
  let flag = packed % 100
  let saved: Maybe U32 = if flag == 0 then $Nothing else $Just 42
  let d: U32 = 0
  if let $Just v = dynamic_u32 mode saved:
    d := v
  let e1: U32 = case effect_u32 flag of
    $Just v => v
    $Nothing => 1000
  let acc: U32 = 5
  handler h_outer: Trace => delta =>
    acc := self + delta
    return acc
  let e2: U32 = @handle h_outer (func () =>
    use r <- effect_nested_u32 flag
    return case r of
      $Just v => v
      $Nothing => 2000
  )
  return d * 10000 + e1 + e2 + acc
"###,
        false,
    );
    let mut guest = guest(&result);
    check(&mut guest, "test_branch_variant", U32(0), U32(106));
    check(&mut guest, "test_branch_variant", U32(7), U32(708));
    check(&mut guest, "test_branch_variant", U32(2), U32(705));
    check(&mut guest, "test_dynamic_and_effects", U32(0), U32(3005));
    check(&mut guest, "test_dynamic_and_effects", U32(100), U32(3005));
    check(
        &mut guest,
        "test_dynamic_and_effects",
        U32(103),
        U32(420042),
    );
    check(
        &mut guest,
        "test_dynamic_and_effects",
        U32(204),
        U32(5020046),
    );
}

#[test]
fn pointer_iterated_host_ro_views() {
    let result = project_build(
        r###"
io sum_u8_view (v: &[U8]): U32 =>
  let acc: U32 = 0
  for b in v:
    acc := self + U8.to_u32 b
  return acc

io sum_u8_subslice_ctrl (v: &[U8]): U32 =>
  if v.length < 4:
    return 0
  let sub = &v[2..v.length - 1]
  let acc: U32 = 0
  for b in sub:
    if b == 45u8:
      continue
    if b == 33u8:
      break
    acc := self + U8.to_u32 b
  return acc

io sum_u32_view (v: &[U32]): U32 =>
  let acc: U32 = 0
  for x in v:
    acc := self + x
  return acc

io sum_u32_subslice (v: &[U32]): U32 =>
  if v.length < 3:
    return 0
  let sub = &v[1..v.length - 1]
  let acc: U32 = 0
  for x in sub:
    acc := self + x * 2
  return acc

io sum_u64_view (v: &[U64]): U64 =>
  let acc: U64 = 0u64
  for x in v:
    acc := self + x
  return acc
"###,
        false,
    );
    let mut guest = guest(&result);
    assert!(guest.has_host_ro());
    let big = vec![3; 72_000];
    check(&mut guest, "sum_u8_view", bytes([]), U32(0));
    check(&mut guest, "sum_u8_view", bytes([42]), U32(42));
    check(&mut guest, "sum_u8_view", bytes("ABC"), U32(65 + 66 + 67));
    check(&mut guest, "sum_u8_view", bytes(&big), U32(72_000 * 3));
    check(
        &mut guest,
        "sum_u8_subslice_ctrl",
        bytes("XXA-B!CZ"),
        U32(65 + 66),
    );
    check(&mut guest, "sum_u8_subslice_ctrl", bytes("AB"), U32(0));
    check(&mut guest, "sum_u32_view", words([]), U32(0));
    check(
        &mut guest,
        "sum_u32_view",
        words([10, 20, 30, 40]),
        U32(100),
    );
    check(
        &mut guest,
        "sum_u32_subslice",
        words([10, 20, 30, 40]),
        U32(100),
    );
    check(
        &mut guest,
        "sum_u64_view",
        Array([10000000000, 20000000000, 5].into_iter().map(U64).collect()),
        U64(30000000005),
    );
}

#[test]
fn bottom_of_loop_increment_soundness() {
    let result = project_build(
        r###"
// Continue-free range loop (uses bottom-of-loop increment)
io sum_no_continue (packed: U32): U32 =>
  let a = packed / 100
  let b = packed % 100
  let s: U32 = 0
  for i in a..b:
    s := self + i
  return s

// Negative test: range loop WITH continue MUST still advance index on continue
io sum_with_continue (n: U32): U32 =>
  let s: U32 = 0
  for i in 0..n:
    if (i & 1) == 0:
      continue
    s := self + i
  return s

// Outer continue-free loop containing an inner loop WITH continue
io nested_inner_continue (n: U32): U32 =>
  let s: U32 = 0
  for i in 0..n:
    for j in 0..n:
      if j == i:
        continue
      s := self + 1
  return s

// Early break preserving induction variable in carry
io find_first_gt (packed: U32): U32 =>
  let n = packed / 100
  let target = packed % 100
  let found: U32 = 999
  for i in 0..n:
    if i * i > target:
      found := i
      break
  return found
"###,
        false,
    );
    let mut guest = guest(&result);
    check(&mut guest, "sum_no_continue", U32(10), U32(45));
    check(&mut guest, "sum_no_continue", U32(505), U32(0));
    check(&mut guest, "sum_no_continue", U32(703), U32(0));
    check(&mut guest, "sum_with_continue", U32(10), U32(25));
    check(&mut guest, "nested_inner_continue", U32(5), U32(20));
    check(&mut guest, "find_first_gt", U32(1020), U32(5));
    check(&mut guest, "find_first_gt", U32(420), U32(999));
}

#[test]
fn range_step_bounds_and_bytes_edges() {
    let result = project_build(
        r###"
import * as bytes from "std/bytes"

func scan_prefix_len (buf: &[U8]) -> (start: U32) -> (delim: U8): U32 =>
  if start >= buf.length:
    return 0
  let idx = start
  for i in start..buf.length:
    if buf[i] == delim:
      break
    idx := i + 1
  let slice = buf.view start idx
  return slice.length

io test_scan_prefix (buf: &[U8]): U32 =>
  let a = scan_prefix_len buf 0 58u8
  let b = scan_prefix_len buf 4 58u8
  let c = scan_prefix_len buf 3 58u8
  let d = scan_prefix_len buf 10 58u8
  return a * 1000 + b * 100 + c * 10 + d

io lines_stats (buf: &[U8]): U32 =>
  let count: U32 = 0
  let total_len: U32 = 0
  let cr_seen: U32 = 0
  for line in bytes.lines buf:
    count := self + 1
    total_len := self + line.length
    for b in line:
      if b == 13u8:
        cr_seen := self + 1
  return count * 10000 + total_len * 10 + cr_seen

io parse_edge (buf: &[U8]): U32 =>
  return case bytes.parse_u32_view buf of
    $Just v => v
    $Nothing => 123456
"###,
        false,
    );
    let mut guest = guest(&result);
    check(&mut guest, "test_scan_prefix", bytes("abc:def"), U32(3300));
    check(&mut guest, "lines_stats", bytes(""), U32(0));
    check(&mut guest, "lines_stats", bytes("\n"), U32(10000));
    check(&mut guest, "lines_stats", bytes("\r\n"), U32(10000));
    check(&mut guest, "lines_stats", bytes("ab\r"), U32(10031));
    check(&mut guest, "lines_stats", bytes("a\r\n\nb"), U32(30020));
    check(&mut guest, "parse_edge", bytes("0"), U32(0));
    check(
        &mut guest,
        "parse_edge",
        bytes("4294967295"),
        U32(4294967295),
    );
    check(&mut guest, "parse_edge", bytes("4294967296"), U32(123456));
    check(&mut guest, "parse_edge", bytes("42949672950"), U32(123456));
    check(&mut guest, "parse_edge", bytes(""), U32(123456));
}
