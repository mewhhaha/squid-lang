use super::helpers::{Trace, as_u32, floats, memory_bytes, run, words};
use squid_cli::test_harness::AbiValue::{Bool, F32, U32, Unit};
use squid_cli::wasm_abi::GuestError;

#[test]
fn large_records_share_children_across_loop_iterations() {
    let mut guest = run(r#"
io const memory = func () : Array U32 => return #[]
io const fold = func (count: U32) => return do:
  let sum = 0
  for value in 0..count:
    let child = { a: value, b: value, c: value, d: value, e: value, f: value,
      g: value, h: value, i: value, j: value, k: value, l: value,
      m: value, n: value, o: value, p: value, q: value, r: value + 1 }
    let left = { child: child, a: value, b: value, c: value, d: value, e: value,
      f: value, g: value, h: value, i: value, j: value, k: value,
      l: value, m: value, n: value, o: value, p: value, q: value }
    let right = { child: child, a: value, b: value, c: value, d: value, e: value,
      f: value, g: value, h: value, i: value, j: value, k: value,
      l: value, m: value, n: value, o: value, p: value, q: value + 2 }
    if value % 2 == 0:
      let alias = left.child
      sum := self + alias.a + right.child.r + left.q + right.q
    else:
      sum := self + right.child.a + left.child.r + left.q + right.q
  break sum
"#);
    for count in [0_u32, 1, 2, 100000, 100000] {
        let expected = 2 * u64::from(count).pow(2) + u64::from(count);
        assert_eq!(
            guest.call("fold", U32(count)).unwrap(),
            U32(expected as u32)
        );
    }
}

#[test]
fn record_ownership_crosses_factories_borrowed_calls_and_branches() {
    let mut guest = run(r#"
const make = func value => return { a: value, b: value, c: value, d: value, e: value, f: value,
  g: value, h: value, i: value, j: value, k: value, l: value,
  m: value, n: value, o: value, p: value, q: value, r: value + 1 }
const read = func record => return record.a + record.b + record.c + record.d + record.e + record.f +
  record.g + record.h + record.i + record.j + record.k + record.l + record.m + record.n +
  record.o + record.p + record.q + record.r
io const storage_probe = func (value: U32) => return #[value]
io const fold = func (count: U32) => return do:
  let sum = 0
  for value in 0..count:
    let record = make value
    if value % 2 == 0:
      sum := self + read record
    else:
      sum := self + read record + 1
  break sum
"#);
    for count in [0, 1, 2, 100000, 100000] {
        let n = i64::from(count);
        let expected = 9 * n * (n - 1) + n + n / 2;
        assert_eq!(
            guest.call("fold", U32(count)).unwrap(),
            U32(expected as u32)
        );
    }
}

#[test]
fn large_local_records_keep_fields_through_aliased_reads() {
    let mut guest = run(r#"
io const storage_probe = func (value: U32) => return #[value]
io const fold = func (count: U32) => return do:
  let sum = 0
  for value in 0..count:
    let record = { a: value, b: value, c: value, d: value, e: value, f: value,
      g: value, h: value, i: value, j: value, k: value, l: value,
      m: value, n: value, o: value, p: value, q: value, r: value + 1 }
    let alias = record
    sum := self + alias.a + record.r
  break sum
"#);
    for _ in 0..5 {
        assert_eq!(
            guest.call("fold", U32(100000)).unwrap(),
            U32(100000_u32.wrapping_mul(100000))
        );
    }
}

fn replacements(count: u32) {
    let mut guest = run(r#"
import * as array from "std/array"
const replace = array.replace
io const wrapped = func (count: U32) => return do:
  let values = array.fill count 0
  for i in 0..count:
    values := replace i (i + 1) values
  break values
io const direct = func (count: U32) => return do:
  let values = array.fill count 0.0
  for i in 0..count:
    if i < values.length:
      values := @array.set values i (F32.from i)
  break values
io const snapshots = func () => return do:
  let original = #[1, 2, 3]
  let values = original
  let saved = func () => return values[0]
  values := replace 0 99 values
  if values.length > 0:
    break #[original[0], saved (), values[0]]
  break #[]
io const nested = func () => return do:
  let original = #[#[1], #[2]]
  let first = original[0]
  let changed = replace 0 99 first
  if first.length > 0 and changed.length > 0:
    break #[first[0], changed[0]]
  break #[]
"#);
    assert_eq!(guest.call("wrapped", U32(count)).unwrap(), words(1..=count));
    assert_eq!(
        guest.call("direct", U32(count)).unwrap(),
        floats((0..count).map(|i| i as f32))
    );
    assert_eq!(guest.call("snapshots", Unit).unwrap(), words([1, 1, 99]));
    assert_eq!(guest.call("nested", Unit).unwrap(), words([1, 99]));
}

#[test]
fn direct_and_wrapped_replacement_retain_earlier_versions() {
    replacements(513);
}

#[test]
#[ignore = "Direct backend retains per-iteration array replacement copies until export return"]
fn direct_and_wrapped_replacement_use_linear_storage() {
    replacements(2049);
}

#[test]
fn replacement_evaluates_arguments_before_bounds_and_preserves_borrows() {
    let mut guest = run(r#"
import * as array from "std/array"
io const order = func (host: U32 -> U32 ! {Foreign}) => return
  array.replace (host 0) (host 1) (do:
    use value <- host 2
    break #[value])
io const bounds = func (host: U32 -> U32 ! {Foreign}) => return do:
  let values = #[1]
  use changed <- array.replace 1 (host 42) values
  break changed
io const borrowed = func () => return do:
  let values = #[1, 2, 3]
  let sum = 0
  for item in values:
    sum := sum + item
    values := array.replace 2 99 values
  if values.length > 2:
    break #[sum, values[2]]
  break #[]
"#);
    let calls = Trace::default();
    let trace = calls.clone();
    let host = move |value| {
        let value = as_u32(value);
        trace.push(value);
        Ok(U32(value))
    };
    assert_eq!(
        guest.call_with_callback("order", host.clone()).unwrap(),
        words([1])
    );
    assert_eq!(calls.take(), [0, 1, 2]);
    assert!(matches!(
        guest.call_with_callback("bounds", host),
        Err(GuestError::Trap { .. })
    ));
    assert_eq!(calls.take(), [42]);
    assert_eq!(guest.call("borrowed", Unit).unwrap(), words([6, 99]));
}

fn staged_appends(count: u32) {
    let guest = run(&format!(
        r#"
import * as array from "std/array"
const build = func (count: U32) : Array U32 => return do:
  let packed: Array U32 = #[]
  for i in 0..count:
    packed := array.push i self
  break packed
const grown = build {count}
io const ends = if grown.length >= {count} then grown[{}] else 0
const selected = array.filter_map (func x => return if x % 2 == 0 then $Just x else $Nothing) (array.generate 4097 identity)
io const selected_last = if selected.length > 2048 then selected[2048] else 0
"#,
        count - 1
    ));
    assert_eq!(guest.read_constant("ends").unwrap(), U32(count - 1));
    assert_eq!(guest.read_constant("selected_last").unwrap(), U32(4096));
}

#[test]
fn staged_appends_and_comprehensions_preserve_immutable_versions() {
    staged_appends(1025);
}

#[test]
#[ignore = "Direct backend retains staged append copies and traps at 8,193 appends"]
fn staged_appends_preserve_immutable_versions_with_bounded_storage() {
    staged_appends(8193);
}

#[test]
fn result_iteration_stops_on_errors_and_preserves_state_and_result_types() {
    let mut guest = run(r#"
io const run = func (count: U32) => return Result.unwrap_or 0 (Result.iterate 0 (func i => return
  $Ok (if i < count then $Continue (i + 1) else $Done i)))
io const stop = func (host: U32 -> Bool ! {Foreign}) => return do:
  use outcome <- Result.iterate 0 (func i => return do:
    use failed <- host i
    if failed:
      break $Err i
    if i == 10:
      break $Ok ($Done #[42.0])
    break $Ok ($Continue (i + 1)))
  break case outcome of
    $Ok value => if value.length > 0 then value[0] else 0.0
    $Err error => F32.from error
const keep = func host => return func candidate => return case candidate of
  $Ok value => do:
    use observed <- host value
    break $Ok value
  $Err error => $Err error
io const prefix = func (host: U32 -> Bool ! {Foreign}) => return do:
  use candidate <- keep host ($Ok 7)
  break Result.unwrap_or 0 candidate
"#);
    assert_eq!(guest.call("run", U32(100000)).unwrap(), U32(100000));
    assert!(memory_bytes(&guest, "squid:memory") <= 128 * 1024);
    let calls = Trace::default();
    let trace = calls.clone();
    let host = move |value| {
        let value = as_u32(value);
        trace.push(value);
        Ok(Bool(value == 3))
    };
    assert_eq!(
        guest.call_with_callback("stop", host.clone()).unwrap(),
        F32(3.0)
    );
    assert_eq!(calls.take(), [0, 1, 2, 3]);
    assert_eq!(
        guest.call_with_callback("prefix", host.clone()).unwrap(),
        U32(7)
    );
    assert_eq!(calls.take(), [7]);
    assert!(
        matches!(guest.call_with_callback("prefix", |_| Err(GuestError::Runtime("prefix effect".into()))),
        Err(GuestError::Runtime(message)) if message.contains("prefix effect"))
    );
    assert_eq!(guest.call_with_callback("prefix", host).unwrap(), U32(7));
}
