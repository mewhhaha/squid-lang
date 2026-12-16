use super::helpers::{Trace, as_u32, reject, run, words};
use squid_cli::test_harness::AbiValue::U32;

#[test]
fn nested_builders_preserve_empty_extents_and_element_order() {
    let mut guest = run(r#"
io const rectangle = func count => return do:
  let result: Array U32 = #[]
  for x in 0..count:
    for y in 2..5:
      result := #[...self, x * 10 + y]
  break result
io const product = func (values: Array U32) => return #[x * 10 + y | x <- values, y <- values]
io const reversed = func count => return do:
  let result: Array U32 = #[]
  for x in count..2:
    result := #[...self, x]
  break result
io const ragged = func count => return do:
  let result: Array U32 = #[]
  for x in 0..count:
    for y in 0..x:
      result := #[...self, x * 10 + y]
  break result
io const observed = func count => return do:
  let result: Array U32 = #[]
  for x in 0..count:
    result := #[...self, result.length]
  break result
"#);
    for count in [0, 1, 83, 249] {
        let expected = words((0..count * 3).map(|i| i / 3 * 10 + i % 3 + 2));
        assert_eq!(guest.call("rectangle", U32(count)).unwrap(), expected);
    }
    for values in [&[][..], &[3], &[1, 2, 3]] {
        let expected = words(
            values
                .iter()
                .flat_map(|x| values.iter().map(move |y| x * 10 + y)),
        );
        assert_eq!(
            guest
                .call("product", words(values.iter().copied()))
                .unwrap(),
            expected
        );
    }
    for (name, count, expected) in [
        ("reversed", 3, &[][..]),
        ("reversed", 0, &[0, 1]),
        ("ragged", 4, &[10, 20, 21, 30, 31, 32]),
        ("observed", 4, &[0, 1, 2, 3]),
    ] {
        assert_eq!(
            guest.call(name, U32(count)).unwrap(),
            words(expected.iter().copied())
        );
    }
}

#[test]
fn effectful_builders_keep_nested_loop_order() {
    let mut guest = run(r#"
io const run = func (send: U32 -> U32 ! {Foreign}) => return do:
  let result: Array U32 = #[]
  for x in 0..2:
    for y in 1..3:
      use value <- send (x * 10 + y)
      result := #[...self, value]
  break result
"#);
    let calls = Trace::default();
    let trace = calls.clone();
    let result = guest.call_with_callback("run", move |value| {
        let value = as_u32(value);
        trace.push(value);
        Ok(U32(value + 100))
    });
    assert_eq!(result.unwrap(), words([101, 102, 111, 112]));
    assert_eq!(calls.take(), [1, 2, 11, 12]);
}

#[test]
fn exclusive_append_arms_grow_a_private_loop_carry() {
    let mut guest = run(include_str!(
        "../../../../compiler-goose/tests/fixtures/direct/branch_appends.sq"
    ));
    for count in [0, 1, 17, 8192] {
        let expected = words((0..count).filter_map(|i| match i % 5 {
            0 => Some(i),
            1 if i == 1 => Some(99),
            1 => Some(2 * i),
            3 if i % 2 == 0 => Some(3 * i),
            3 => Some(4 * i),
            _ => None,
        }));
        assert_eq!(guest.call("collect", U32(count)).unwrap(), expected);
    }
}

#[test]
fn branch_appends_preserve_saved_prefix_and_item_effect_order() {
    let mut guest = run(r#"
io build (send: U32 -> U32): Array U32 => return do:
  let prefix: Array U32 = #[11]
  let rows = @array.slice prefix 0 1
  for i in 0..9:
    if (i & 1) == 0:
      use word <- send i
      rows := @array.append self word
    else:
      use word <- send (100 + i)
      rows := @array.append self word
  let left = @array.concat rows #[71]
  let right = @array.concat rows #[72]
  return @array.concat prefix (@array.concat rows (@array.concat left right))
"#);
    let calls = Trace::default();
    let trace = calls.clone();
    let result = guest.call_with_callback("build", move |value| {
        let value = as_u32(value);
        trace.push(value);
        Ok(U32(value + 10))
    });
    let values = [0, 101, 2, 103, 4, 105, 6, 107, 8];
    let rows = [11]
        .into_iter()
        .chain(values.map(|value| value + 10))
        .collect::<Vec<_>>();
    let expected = words(
        [11].into_iter()
            .chain(rows.iter().copied())
            .chain(rows.iter().copied())
            .chain([71])
            .chain(rows.iter().copied())
            .chain([72]),
    );
    assert_eq!(result.unwrap(), expected);
    assert_eq!(calls.take(), values);
}

#[test]
fn branch_cannot_grow_array_observed_by_live_alias() {
    reject(
        r#"
io build (count: U32): U32 => return do:
  let rows: Array U32 = #[11]
  let snapshot = rows
  for i in 0..count:
    case i % 3 of
      0 => do:
        rows := @array.append self i
      1 => do:
        rows := @array.append self (i + 1)
      _ => ()
  return snapshot.length + rows.length
"#,
        "aliased_update",
    );
}

#[test]
fn filtered_view_append_checks_capacity_for_each_pass() {
    let mut guest = run(r#"
func select (xs: &[U32]) -> (capacity: U32): #[U32] =>
  let out: #[U32] = Array.with_capacity capacity
  for pass in 0..3:
    for i in 0..xs.length:
      let item = xs[i]
      if item > pass:
        out := self.push (item + pass)
  return out
io run (capacity: U32): #[U32] =>
  let input = #[99, 2, 0, 3, 99]
  return select (&input[1..4]) capacity
"#);
    for capacity in [0, 3, 9] {
        assert_eq!(
            guest.call("run", U32(capacity)).unwrap(),
            words([2, 3, 3, 4, 5])
        );
    }
}
