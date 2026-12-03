use crate::helpers::{f32s, guest, session_guest, u32s};
use squid_cli::test_harness::AbiValue::{self, *};
use squid_cli::wasm_abi::{ArrayType, ParamType, ResultType, ValueType};
#[test]
fn exclusive_fresh_arrays_update_through_nested_loop_carries() {
    let mut guest = guest(
        r#"
const fill = func count => return func value => return @array.fill count value
io const build = func (count: U32) : Array U32 => return do:
  let values = fill (@u32.mul count 2) 0
  for outer in 0 .. count:
    for inner in 0 .. 2:
      let pos = @u32.add (@u32.mul outer 2) inner
      if pos < values.length:
        values[pos] := outer
  break values
io const floating = func (count: U32) : Array F32 => return do:
  let values = @array.generate count (func index => return @u32.to_f32 index)
  for index in 0 .. values.length:
    values[index] := @f32.add self 0.5
  break values
"#,
    );
    for count in [0, 1, 32, 20020] {
        assert_eq!(
            guest.call("build", U32(count)).unwrap(),
            u32s((0..count * 2).map(|i| i / 2))
        );
    }
    assert_eq!(
        guest.call("floating", U32(1000)).unwrap(),
        f32s((0..1000).map(|i| i as f32 + 0.5))
    );
}
#[test]
fn owned_updates_preserve_copies_parameters_state_and_nested_rows() {
    let mut guest = guest(
        r#"
type Cell value is data = $Cell value
const stored = #[1, 2]
const read = func values => return values.at 1
const delay = func (value: Array U32) => return func () => return value.at 1
io const copy_snapshot = func () => return do:
  let values = #[1, 2]
  let before = values.copy
  values[1] := 9
  break @u32.add before[1] values[1]
io const callback = func () => return do:
  let values = #[1, 2]
  let before = values.copy
  let read_before = func () => return before.at 1
  values[1] := 9
  break @u32.add (read_before ()) values[1]
io const suspended = func () => return do:
  let values = #[1, 2]
  let before = delay values.copy
  values[1] := 9
  break @u32.add (before ()) values[1]
io const parameter = func (values: own Array U32) => return do:
  if 1 < values.length:
    values[1] := 9
  break values
io const global_copy = func () => return do:
  let values = stored.copy
  if 1 < values.length:
    values[1] := 9
  break @u32.add (stored.at 1) (values.at 1)
io const retained = func () => return do:
  let values = #[1, 2]
  let state = $Cell values.copy
  values[1] := 9
  let ($Cell before, _) = @state.run state (func () => return ())
  break @u32.add (before.at 1) values[1]
io const calls = func () => return do:
  let values = #[1, 2]
  let before = read values
  values[1] := 9
  break @u32.add before values[1]
io const nested = func () => return do:
  let values = #[#[1], #[1]]
  values[0] := do:
    let row = self
    if 0 < row.length:
      row[0] := 9
    break row
  break @u32.add (values[0].at 0) (values[1].at 0)
"#,
    );
    for name in [
        "copy_snapshot",
        "callback",
        "suspended",
        "global_copy",
        "retained",
        "calls",
    ] {
        for _ in 0..4 {
            assert_eq!(guest.call(name, Unit).unwrap(), U32(11), "{name}");
        }
    }
    assert_eq!(guest.call("nested", Unit).unwrap(), U32(10));
    let values = u32s([1, 2]);
    assert_eq!(guest.call("parameter", &values).unwrap(), u32s([1, 9]));
    assert_eq!(values, u32s([1, 2]));
}
#[test]
fn read_only_callees_and_generators_observe_in_place_updates() {
    let mut guest = guest(
        r#"
import * as array from "std/array"
const get1 = func index => return func values => return values.at index
const total = func (values: Array F32) => return do:
  let sum = 0.0
  for value in values:
    sum := sum + value
  break sum
const matched = func (values: Array F32) -> (index: U32) => return case true of
  true => values.at index
  false => 0.0
io const inlined = func (n: U32) : F32 => return do:
  let values = @array.generate n (func i => return @u32.to_f32 i)
  for i in 0..values.length:
    let x = get1 i values
    values[i] := x * 0.5 + 0.25
  break values.at (n - 1)
io const called = func (n: U32) : F32 => return do:
  let values = @array.fill n 1.0
  for i in 0..values.length:
    values[i] := total values / @u32.to_f32 n + 1.0
  break values.at (n - 1)
const double_values = func (n: U32) -> (values: Array F32) => return @array.generate n (func i => return values.at i * 2.0)
io const generated = func (n: U32) : F32 => return do:
  let values = @array.generate n (func i => return @u32.to_f32 i)
  let doubled = double_values n values
  for i in 0..values.length:
    values[i] := values[i] + doubled.at i
  break values.at (n - 1)
io const mapped = func (n: U32) : F32 => return do:
  let values = @array.generate n (func i => return @u32.to_f32 i)
  let doubled = array.map (func value => return value * 2.0) values
  for i in 0..values.length:
    values[i] := values[i] + doubled.at i
  break values.at (n - 1)
io const local = func (n: U32) : F32 => return do:
  let values = @array.fill n 1.0
  let read = func (xs: Array F32) -> (index: U32) => return xs.at index
  for i in 0..values.length:
    let x = read values i
    values[i] := x + 1.0
  break values.at (n - 1)
io const match_read = func (n: U32) : F32 => return do:
  let values = @array.fill n 1.0
  for i in 0..values.length:
    let x = matched values i
    values[i] := x + 1.0
  break values.at (n - 1)
"#,
    );
    for n in [8, 64, 512] {
        let mut values = vec![1.0_f32; n as usize];
        for i in 0..n as usize {
            let sum: f32 = values.iter().copied().sum();
            values[i] = sum / n as f32 + 1.0;
        }
        for (name, expected) in [
            ("inlined", (n - 1) as f32 * 0.5 + 0.25),
            ("called", values[n as usize - 1]),
            ("generated", (3 * (n - 1)) as f32),
            ("mapped", (3 * (n - 1)) as f32),
            ("local", 2.0),
            ("match_read", 2.0),
        ] {
            assert_eq!(
                guest.call(name, U32(n)).unwrap(),
                F32(expected),
                "{name} at {n}"
            );
        }
    }
}
#[test]
fn explicit_copies_remain_independent_across_borrowing_helpers() {
    let mut guest = guest(
        r#"
type Cell value is data = $Cell value
const pass = func values => return values
const wrap = func values => return $Cell values
const pair = func values => return (values, 1)
const first_elem = func (values: Array (Array U32)) => return (values.at 0).at 0
const reader = func values => return func index => return values.at index
const left = func a => return func b => return a.at 0 + b.at 0
io const returned = func (n: U32) => return do:
  let values = @array.fill n 1
  let sum = 0
  for i in 0..values.length:
    let before = pass values.copy
    values[i] := 9
    sum := sum + before.at i + values[i]
  break sum
io const stored = func (n: U32) => return do:
  let values = @array.fill n 1
  let sum = 0
  for i in 0..values.length:
    let $Cell before = wrap values.copy
    values[i] := 9
    sum := sum + before.at i + values[i]
  break sum
io const paired = func (n: U32) => return do:
  let values = @array.fill n 1
  let sum = 0
  for i in 0..values.length:
    let (before, _) = pair values.copy
    values[i] := 9
    sum := sum + before.at i + values[i]
  break sum
io const captured = func (n: U32) => return do:
  let values = @array.fill n 1
  let snapshot = values.copy
  let read = reader snapshot
  let sum = 0
  for i in 0..values.length:
    values[i] := 9
    sum := sum + read i + values[i]
  break sum
const copy_values = func (n: U32) -> (values: Array U32) => return @array.generate n (func index => return values.at index)
io const kept = func (n: U32) => return do:
  let values = @array.fill n 1
  let copied = copy_values n values
  let sum = 0
  for i in 0..values.length:
    values[i] := 9
    sum := sum + values[i] + copied.at i
  break sum
io const nested = func (n: U32) => return do:
  let values = @array.generate n (func i => return @array.fill 2 i)
  let sum = 0
  for i in 0..n:
    let before = first_elem values
    if 0 < values.length:
      values[0] := #[9, values[0].at 1]
      sum := sum + values[0].at 0 - (if i == 0 then before else 0)
  break sum
io const ordered = func (n: U32) => return do:
  let values = @array.fill n 1
  break left values (if 0 < values.length then @array.set values 0 9 else values)
io const indexed = func (n: U32) => return do:
  let values = @array.fill n 1
  break values.at ((if 0 < values.length then @array.set values 0 5 else values).at 1 - 1)
"#,
    );
    for n in [8, 64] {
        for name in ["returned", "stored", "paired", "captured", "kept"] {
            assert_eq!(guest.call(name, U32(n)).unwrap(), U32(10 * n), "{name}");
        }
        for (name, expected) in [("nested", 9 * n), ("ordered", 10), ("indexed", 1)] {
            assert_eq!(guest.call(name, U32(n)).unwrap(), U32(expected), "{name}");
        }
    }
}
#[test]
fn slices_and_branch_writes_preserve_sources() {
    let mut guest = guest(
        r#"
io const sliced = func (count: U32) => return do:
  let source = @array.generate count (func i => return i)
  let values = @array.slice source 0 count
  for i in 0 .. values.length:
    values[i] := self + 1
  break #[source.at 0, source.at (count - 1), values.at 0, values.at (count - 1)]
io const branched = func (count: U32) => return do:
  let values = @array.fill count 0
  for i in 0 .. values.length:
    if i % 2 == 0:
      values[i] := i + 1
    else:
      values[i] := i + 3
  break values
io const retained = func (flag: Bool) => return do:
  let values = #[10, 20]
  let previous = values.copy
  if flag:
    values[0] := 1
  else:
    values[0] := 3
  break #[previous[0], previous[1], values[0], values[1]]
io const nested_slice = func (value: U32) => return do:
  let source = #[#[value], #[value]]
  let values = #[source[0].copy, source[1].copy]
  values[0] := do:
    let row = self
    if 0 < row.length:
      row[0] := value + 1
    break row
  break #[source[0].at 0, source[1].at 0, values[0].at 0, values[1].at 0]
"#,
    );
    for count in [1, 32, 4096, 20020] {
        assert_eq!(
            guest.call("sliced", U32(count)).unwrap(),
            u32s([0, count - 1, 1, count])
        );
        assert_eq!(
            guest.call("branched", U32(count)).unwrap(),
            u32s((0..count).map(|i| i + if i % 2 == 0 { 1 } else { 3 }))
        );
    }
    assert_eq!(
        guest.call("retained", Bool(true)).unwrap(),
        u32s([10, 20, 1, 20])
    );
    assert_eq!(
        guest.call("retained", Bool(false)).unwrap(),
        u32s([10, 20, 3, 20])
    );
    assert_eq!(
        guest.call("nested_slice", U32(9)).unwrap(),
        u32s([9, 9, 10, 9])
    );
}
#[test]
fn numeric_array_abi_copies_inputs_and_results_bit_exactly() {
    let mut guest = session_guest(
        r#"
io const integers = func (values: Array U32) => return values
io const floats = func (values: Array F32) => return values
io const change = func (values: Array F32) => return if @u32.lt 0 (@array.length values) then @array.set values 0 42.5 else @panic "empty"
io const first = func (values: Array F32) => return if @u32.lt 0 (@array.length values) then @array.get values 0 else @panic "empty"
io const filled = func (count: U32) => return @array.fill count 3.5
io const empty = func () => return @array.fill 0 0
io const constant = func () => return #[1, 4_294_967_295]
io const callback = func (io: U32 -> U32 ! {Foreign}) => return do:
  use value <- io 40
  break value
"#,
    );
    let abi = guest.abi().unwrap();
    assert_eq!(abi.version, 8);
    let first = &abi.functions[0];
    let integers = ValueType::Array(ArrayType::U32);
    assert_eq!(first.name, "integers");
    assert_eq!(first.parameter, ParamType::Value(integers));
    assert_eq!(first.result, ResultType::Value(integers));
    assert_eq!(
        guest.call("integers", u32s([0, 42, u32::MAX])).unwrap(),
        u32s([0, 42, u32::MAX])
    );

    let bits = [0x7f800001, 0x7fc12345, 0xffc12345, 0x80000000, 0x3f800001];
    for length in [0, 1, 3, 5, 32, 33, 4096] {
        let mut storage = vec![0xdeadbeef; length + 2];
        let words = &mut storage[1..length + 1];
        for (word, bit) in words.iter_mut().zip(bits.iter().cycle()) {
            *word = *bit;
        }
        let snapshot = words.to_vec();
        let integer_copy = guest.call("integers", u32s(words.iter().copied())).unwrap();
        let float_copy = guest
            .call("floats", f32s(words.iter().copied().map(f32::from_bits)))
            .unwrap();
        words.fill(0);
        assert_eq!(integer_copy, u32s(snapshot.iter().copied()));
        assert_eq!(float_bits(float_copy), snapshot);
    }

    let floats = [0.0, -0.0, 1.1, f32::INFINITY, f32::NEG_INFINITY, f32::NAN];
    let input = f32s(floats);
    assert_eq!(
        float_bits(guest.call("floats", &input).unwrap()),
        floats.map(f32::to_bits)
    );
    let Array(mut output) = guest.call("change", &input).unwrap() else {
        panic!("expected array")
    };
    assert_eq!(output[0], F32(42.5));
    output[0] = F32(999.0);
    assert_eq!(guest.call("first", &input).unwrap(), F32(0.0));
    assert_eq!(guest.call("empty", Unit).unwrap(), u32s([]));
    assert_eq!(guest.call("constant", Unit).unwrap(), u32s([1, u32::MAX]));

    let large = f32s(vec![2.25; 70_000]);
    let changed = guest.call("change", &large).unwrap();
    let mut expected = vec![2.25; 70_000];
    expected[0] = 42.5;
    for _ in 0..70 {
        assert_eq!(
            guest.call("filled", U32(70_000)).unwrap(),
            f32s(vec![3.5; 70_000])
        );
    }
    assert_eq!(changed, f32s(expected));
    assert_eq!(large, f32s(vec![2.25; 70_000]));
    for invalid in [u32s([1]), Array(vec![F64(1.0)]), Unit, U32(0)] {
        assert!(guest.call("floats", invalid).is_err());
    }
    assert!(guest.call("integers", f32s([1.0])).is_err());
    guest.call_expect_trap("first", f32s([]));
    guest.call_expect_trap("filled", U32(1_073_741_823));
    assert_eq!(guest.call("first", f32s([7.0])).unwrap(), F32(7.0));
    assert_eq!(
        guest
            .call_with_callback("callback", |value| {
                assert_eq!(value, U32(40));
                Ok(U32(42))
            })
            .unwrap(),
        U32(42)
    );
}

fn float_bits(value: AbiValue) -> Vec<u32> {
    let Array(values) = value else {
        panic!("expected array")
    };
    values
        .into_iter()
        .map(|value| {
            let F32(value) = value else {
                panic!("expected F32")
            };
            value.to_bits()
        })
        .collect()
}
