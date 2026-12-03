use squid_cli::test_harness::{AbiValue::U32, BuildOptions};
use wtime_runtime::{ErrorKind, RunOutcome, Value::I32};

use super::helpers::{build, call, instantiate, named_function, raw_call, run, words};

const DIVISORS: [u32; 21] = [
    1,
    2,
    3,
    4,
    5,
    6,
    7,
    9,
    10,
    11,
    13,
    19,
    40,
    60,
    100,
    139_968,
    0x7fff_ffff,
    0x8000_0000,
    0x8000_0001,
    0xffff_fffe,
    u32::MAX,
];
const FACTORS: [u32; 6] = [0, 1, 2, 4, 32, 0x8000_0000];

fn dividends(divisor: u32) -> impl Iterator<Item = u32> {
    let d = i64::from(divisor);
    let max = i64::from(u32::MAX);
    let k = max / d;
    let mut cases: Vec<_> = [
        0,
        1,
        d - 1,
        d,
        d + 1,
        2 * d - 1,
        2 * d,
        0x7fff_ffff,
        0x8000_0000,
        max - 1,
        max,
        k * d - 1,
        k * d,
        (k - 1) * d - 1,
        (k - 1) * d,
    ]
    .into_iter()
    .filter_map(|x| u32::try_from(x).ok())
    .collect();
    cases.sort_unstable();
    cases.dedup();
    cases.into_iter()
}

#[test]
fn constant_arithmetic_covers_reciprocal_paths_and_unsigned_boundaries() {
    use std::fmt::Write;

    let mut source = String::new();
    for (i, d) in std::iter::once(0).chain(DIVISORS).enumerate() {
        writeln!(source, "io divide_{i} (x: U32): U32 => return x / {d}").unwrap();
        writeln!(source, "io remainder_{i} (x: U32): U32 => return x % {d}").unwrap();
    }
    for (i, c) in FACTORS.into_iter().enumerate() {
        writeln!(source, "io multiply_{i} (x: U32): U32 => return x * {c}").unwrap();
        writeln!(
            source,
            "io multiply_left_{i} (x: U32): U32 => return {c} * x"
        )
        .unwrap();
    }
    source.push_str(
        r#"
const DIVISOR: U32 = 19
io global_constant (x: U32): U32 => return x / DIVISOR
io staged_constant (x: U32): U32 => return x / (#run (10 + 9))
io bound_constant (x: U32): U32 =>
  let d = 19
  let alias = d
  return x / alias
io discarded_dividend (values: #[U32]): U32 => return values.at 0 * 0
io discarded_remainder (values: #[U32]): U32 => return values.at 0 % 1
"#,
    );
    let mut guest = run(&source);
    for (i, d) in DIVISORS.into_iter().enumerate() {
        let i = i + 1;
        for x in dividends(d) {
            call(&mut guest, &format!("divide_{i}"), U32(x), U32(x / d));
            call(&mut guest, &format!("remainder_{i}"), U32(x), U32(x % d));
        }
    }
    for (i, factor) in FACTORS.into_iter().enumerate() {
        for x in dividends(factor.max(1)) {
            let expected = U32(x.wrapping_mul(factor));
            call(
                &mut guest,
                &format!("multiply_{i}"),
                U32(x),
                expected.clone(),
            );
            call(&mut guest, &format!("multiply_left_{i}"), U32(x), expected);
        }
    }
    for name in ["global_constant", "staged_constant", "bound_constant"] {
        call(&mut guest, name, U32(u32::MAX), U32(u32::MAX / 19));
    }
    for x in [0, 1, u32::MAX] {
        guest.call_expect_trap("divide_0", U32(x));
        guest.call_expect_trap("remainder_0", U32(x));
    }
    for name in ["discarded_dividend", "discarded_remainder"] {
        guest.call_expect_trap(name, words([]));
    }
}

#[test]
fn invariant_reciprocals_preserve_empty_loops_traps_and_carries() {
    let mut guest = run(r#"
io range (args: #[U32]): #[U32] =>
  if args.length < 3:
    return #[]
  let x = args[0]
  let d = args[1]
  let count = args[2]
  let q: U32 = 99
  let r: U32 = 99
  for i in 0 .. count:
    q := (x + i) / d
    r := (x + i) % d
  return #[q, r]
io guarded (args: #[U32]): U32 =>
  if args.length < 3:
    return 0
  let x = args[0]
  let d = args[1]
  let enabled = args[2]
  let r: U32 = 99
  for i in 0 .. 2:
    if i == enabled:
      r := x % d
  return r
io infinite (args: #[U32]): U32 =>
  if args.length < 2:
    return 0
  let x = args[0]
  let d = args[1]
  let out: U32 = 99
  for ever:
    out := x / d
    break
  return out
io early_break (args: #[U32]): U32 =>
  if args.length < 2:
    return 0
  let d = args[0]
  let stop = args[1]
  let out: U32 = 99
  for ever:
    if stop == 1:
      break
    out := 12 / d
    break
  return out
io changing (count: U32): U32 =>
  let d: U32 = 2
  let out: U32 = 0
  for i in 0 .. count:
    out := self + ((17 + i) / d)
    d := self - 1
  return out
"#);
    for d in DIVISORS {
        for x in dividends(d) {
            call(
                &mut guest,
                "range",
                words([x.wrapping_sub(1), d, 2]),
                words([x / d, x % d]),
            );
            call(&mut guest, "infinite", words([x, d]), U32(x / d));
        }
    }
    call(&mut guest, "range", words([12, 0, 0]), words([99, 99]));
    guest.call_expect_trap("range", words([12, 0, 1]));
    call(&mut guest, "guarded", words([12, 0, 2]), U32(99));
    guest.call_expect_trap("guarded", words([12, 0, 1]));
    guest.call_expect_trap("infinite", words([12, 0]));
    call(&mut guest, "early_break", words([0, 1]), U32(99));
    guest.call_expect_trap("early_break", words([0, 0]));
    call(&mut guest, "changing", U32(2), U32(26));
    guest.call_expect_trap("changing", U32(3));
}

#[test]
fn range_and_borrowed_descriptors_keep_bounds_and_invalidate_on_resize() {
    let mut guest = run(r#"
io write_range (input: U32): U32 =>
  let count = 8
  let rows = @array.fill count 0
  for i in 0 .. 8:
    rows[i] := input + i
  return rows[7]
io long_range (input: U32): U32 =>
  let rows = @array.fill 8 0
  for i in 0 .. 9:
    rows := self.replace i (input + i)
  return rows.at 7
func nested (words: #[U32]) -> (count: U32): U32 =>
  let sum = words.at 0
  for i in 0 .. 2:
    for j in 0 .. count:
      if i == 0:
        sum := self + words.at j
      else:
        sum := self + words.at (j + 1)
  return sum
io borrowed (words: #[U32]): U32 => return nested words (words.at 0)
io grown (value: U32): U32 =>
  let rows = #[10]
  let before = rows[0]
  rows := @storage.push self value
  if rows.length > 1:
    return before + rows[1] + rows.length
  return 0
io truncated (choose: U32): U32 =>
  let rows = #[10, 20]
  let before = rows[1]
  if choose == 0:
    rows := @storage.truncate self 1
  else:
    rows[0] := 30
  return before + rows.at 1
io merged (choose: U32): U32 =>
  let rows = if choose == 0 then #[10] else #[20]
  if rows.length > 0:
    rows[0] := self + 1
    return rows[0]
  return 0
"#);
    call(&mut guest, "write_range", U32(100), U32(107));
    guest.call_expect_trap("long_range", U32(100));
    call(&mut guest, "borrowed", words([2, 7, 9]), U32(27));
    guest.call_expect_trap("borrowed", words([2, 7]));
    guest.call_expect_trap("borrowed", words([]));
    call(&mut guest, "grown", U32(99), U32(111));
    call(&mut guest, "truncated", U32(1), U32(40));
    guest.call_expect_trap("truncated", U32(0));
    call(&mut guest, "merged", U32(0), U32(11));
    call(&mut guest, "merged", U32(1), U32(21));
}

#[test]
fn fresh_arrays_are_writable_and_static_pool_handles_trap() {
    let built = build(
        r#"
const POOL: #[U32] = #[10, 20, 30, 40]
io get_pool (): #[U32] => return POOL
io read_pool (index: U32): U32 => return if index < POOL.length then POOL[index] else 0
io mutate (items: own #[U32]): U32 =>
  if items.length < 1:
    return 0
  items[0] := 77
  return items[0]
"#,
        &BuildOptions::default(),
    );
    let mut guest = instantiate(&built);
    call(&mut guest, "mutate", words([10]), U32(77));

    // Call the internal mutator with the raw static-pool handle. Source
    // ownership rules reject passing that handle to an own parameter.
    let mut raw = instantiate(&built);
    let pool = named_function(&raw, "pool.POOL");
    let mutate = named_function(&raw, "named.mutate");
    assert_eq!(raw_call(&mut raw, "read_pool", &[I32(0)]), [I32(10)]);
    let RunOutcome::Returned(handle) = raw.runtime.store.invoke(pool, &[]).unwrap() else {
        panic!("pool accessor must return its handle");
    };
    assert!(matches!(handle.as_slice(), [I32(_), I32(_)]), "{handle:?}");
    let error = raw.runtime.store.invoke(mutate, &handle).unwrap_err();
    assert_eq!(error.kind, ErrorKind::Trap, "{error}");
    assert_eq!(raw_call(&mut raw, "read_pool", &[I32(0)]), [I32(10)]);
}

#[test]
fn associative_u32_recursion_agrees_with_reference_recurrences() {
    let mut guest = run(r#"
io fibonacci (n: U32): U32 =>
  if n < 2:
    return n
  return fibonacci (n - 1) + fibonacci (n - 2)
io branch_sum (n: U32): U32 =>
  if n == 0:
    return 4294967295
  if n == 1:
    return 4160749568
  if (n & 1) == 0:
    return branch_sum (n - 1) + branch_sum (n - 2)
  return 3900000001 + branch_sum (n - 1)
io branch_product (n: U32): U32 =>
  if n < 2:
    return n + 17
  if (n & 1) != 0:
    return 4294967295 * branch_product (n - 1)
  return branch_product (n - 1) * branch_product (n - 2)
io branch_xor (n: U32): U32 =>
  if n < 2:
    return n + 2400000000
  if (n & 1) == 0:
    return branch_xor (n - 1) ^ branch_xor (n - 2)
  return 3500000000 ^ branch_xor (n - 1)
io subtract (n: U32): U32 =>
  if n < 2:
    return n
  return subtract (n - 1) - subtract (n - 2)
"#);
    let mut fib = vec![0_u32, 1];
    let mut sum = vec![u32::MAX, 4_160_749_568];
    let mut product = vec![17_u32, 18];
    let mut xor = vec![2_400_000_000, 2_400_000_001];
    let mut sub = vec![0_u32, 1];

    for n in 2..=30 {
        fib.push(fib[n - 1] + fib[n - 2]);
        let odd = n % 2 == 1;
        sum.push(sum[n - 1].wrapping_add(if odd { 3_900_000_001 } else { sum[n - 2] }));
        product.push(product[n - 1].wrapping_mul(if odd { u32::MAX } else { product[n - 2] }));
        xor.push(xor[n - 1] ^ if odd { 3_500_000_000 } else { xor[n - 2] });
        sub.push(sub[n - 1].wrapping_sub(sub[n - 2]));
    }
    for (name, expected) in [
        ("fibonacci", fib),
        ("branch_sum", sum),
        ("branch_product", product),
        ("branch_xor", xor),
        ("subtract", sub),
    ] {
        for (n, expected) in expected.into_iter().enumerate() {
            call(&mut guest, name, U32(n as u32), U32(expected));
        }
    }
}
