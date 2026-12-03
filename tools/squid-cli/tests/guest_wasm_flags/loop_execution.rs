use super::helpers::*;
use std::sync::{Arc, Mutex};
#[test]
fn continue_range_collection_and_pattern_guard() {
    let mut guest = compile(
        r###"
type Maybe a is data = $Some a | $None
io const range = func () => return do:
  let total = 0
  for index in 0..6:
    total := @u32.add self 1
    if @u32.lt index 3:
      continue
    total := @u32.add self index
  break total
io const collection = func () => return do:
  let total = 0
  for value in #[1, 2, 3, 4]:
    if @u32.eq value 2:
      continue
    total := @u32.add self value
  break total
io const nested = func () => return do:
  let total = 0
  for outer in 0..3:
    for inner in 0..3:
      if @u32.eq inner 1:
        continue
      total := @u32.add self 1
  break total
io const guarded = func () => return do:
  let total = 0
  for candidate in #[$None, $Some 2, $Some 5]:
    let $Some value = candidate else:
      continue
    total := @u32.add self value
  break total
io const folded = range ()
"###,
    );
    check(&mut guest, "range", Unit, U32(18));

    check(&mut guest, "collection", Unit, U32(8));

    check(&mut guest, "nested", Unit, U32(6));

    check(&mut guest, "guarded", Unit, U32(7));

    check_constant(&guest, "folded", U32(18));
}

#[test]
fn continue_forever_and_simultaneous_carries() {
    let mut guest = compile(
        r###"
io const forever = func () => return do:
  let total = 0
  for ever:
    total := @u32.add self 1
    if @u32.lt total 7:
      continue
    break
  break total
io const swap = func () => return do:
  let first = 1
  let second = 2
  for 0..3:
    let before = first
    first := second
    second := before
    continue
  break @u32.add (@u32.mul first 10) second
io const shadow = func () => return do:
  let total = 0
  for 0..1:
    total := @u32.add self 1
    let total = 99
    continue
  break total
io const snapshot = func () => return do:
  let values = #[1, 2]
  let total = 0
  for value in values:
    values := #[99]
    total := @u32.add self value
    continue
  break total
io const row = func () => return do:
  let total = 0
  for (left, right) in #[(1, 2), (3, 4)]:
    if @u32.eq left 3:
      continue
    total := @u32.add self (@u32.add left right)
  break @u32.add total 3
"###,
    );
    check(&mut guest, "forever", Unit, U32(7));

    check(&mut guest, "swap", Unit, U32(21));

    check(&mut guest, "shadow", Unit, U32(99));

    check(&mut guest, "snapshot", Unit, U32(3));

    check(&mut guest, "row", Unit, U32(6));
}

#[test]
fn range_carry() {
    let mut guest = compile(
        r###"
const sum = func limit => return do:
  let total = 0
  for index in 0..limit:
    total := @u32.add self index
  break total
io const folded = sum 10
io const run = func (limit: U32) => return sum limit
io const reversed = func () => return do:
  let total = 42
  for index in 9..2:
    total := @u32.add self index
  break total
io const maximum = func () => return do:
  let total = 0
  for index in 4294967294..4294967295:
    total := @u32.add self 1
  break total
"###,
    );
    check_constant(&guest, "folded", U32(45));
    check(&mut guest, "run", U32(10), U32(45));

    check(&mut guest, "reversed", Unit, U32(42));

    check(&mut guest, "maximum", Unit, U32(1));
}

#[test]
fn ordinary_use_forever() {
    let mut guest = compile(
        r###"
const identity = func value => return value
io const run = func () => return do:
  let total = 0
  for 0..5:
    total := @u32.add self 1
  for let value in #[2, 3]:
    use next <- identity (@u32.add total value)
    total := next
  for ever:
    total := @u32.add self 1
    if @u32.eq total 13:
      break total
"###,
    );
    check(&mut guest, "run", Unit, U32(13));
}

#[test]
fn nested_scopes() {
    let mut guest = compile(
        r###"
io const nested = func () => return do:
  let total = 0
  for row in 0..3:
    for column in 0..4:
      total := @u32.add self (@u32.add (@u32.mul row 10) column)
  break total
io const shadowed = func () => return do:
  let total = 42
  for index in #[1, 2]:
    let total = index
    total := @u32.add self 1
  break total
io const shadow_after = func () => return do:
  let total = 0
  for index in 0..3:
    total := @u32.add self 1
    let total = 99
    total := @u32.add self 1
  break total
io const nested_do = func () => return do:
  let total = 0
  for index in 0..3:
    let amount = do:
      break @u32.add index 1
    total := @u32.add self amount
  break total
"###,
    );
    check(&mut guest, "nested", Unit, U32(138));

    check(&mut guest, "shadowed", Unit, U32(42));

    check(&mut guest, "shadow_after", Unit, U32(3));

    check(&mut guest, "nested_do", Unit, U32(6));
}

#[test]
fn array_pattern_return() {
    let mut guest = compile(
        r###"
const first = func values => return do:
  for value in values:
    if @u32.lt 10 value:
      break value
  break 0
io const folded = first #[1, 42, 99]
io const run = func () => return first #[2, 12, 42]
io const empty = func () => return first #[]
io const product = func () => return do:
  let total = 0
  for (left, right) in #[(10, 1), (30, 1)]:
    total := @u32.add self (@u32.add left right)
  break total
"###,
    );
    check_constant(&guest, "folded", U32(42));
    check(&mut guest, "run", Unit, U32(12));

    check(&mut guest, "empty", Unit, U32(0));

    check(&mut guest, "product", Unit, U32(42));
}

#[test]
fn break_current_state() {
    let mut guest = compile(
        r###"
io const before = func () => return do:
  let total = 0
  for index in 0..10:
    if @u32.eq index 2:
      break
    total := @u32.add self index
  break total
io const after = func () => return do:
  let total = 0
  for ever:
    total := @u32.add self 1
    break
  break total
io const nested = func () => return do:
  let total = 0
  for outer in 0..3:
    for inner in 0..10:
      total := @u32.add self 1
      break
  break total
io const crossing_do = func () => return do:
  let total = 42
  for ever:
    let ignored = do:
      break
    total := 99
  break total
"###,
    );
    check(&mut guest, "before", Unit, U32(1));

    check(&mut guest, "after", Unit, U32(1));

    check(&mut guest, "nested", Unit, U32(3));

    check(&mut guest, "crossing_do", Unit, U32(42));
}

#[test]
fn captured_iteration() {
    let mut guest = compile(
        r###"
io const run = func () => return do:
  let callbacks = @array.fill 3 (func () => return 0)
  for index in 0..3:
    if @u32.lt index (@array.length callbacks):
      callbacks := @array.set self index (func () => return index)
  if @u32.lt 2 (@array.length callbacks):
    break @u32.add (@u32.mul ((@array.get callbacks 0) ()) 100) (@u32.add (@u32.mul ((@array.get callbacks 1) ()) 10) ((@array.get callbacks 2) ()))
  break 0
"###,
    );
    check(&mut guest, "run", Unit, U32(12));
}

#[test]
fn simultaneous_carries_and_array_snapshot() {
    let mut guest = compile(
        r###"
io const swap = func () => return do:
  let first = 1
  let second = 2
  for 0..3:
    let before = first
    first := second
    second := before
  break @u32.add (@u32.mul first 10) second
io const branch = func () => return do:
  let total = 0
  for index in 0..4:
    if @u32.lt index 2:
      total := @u32.add self 1
    else:
      total := @u32.add self 10
  break total
io const shadow_break = func () => return do:
  let total = 0
  for ever:
    total := @u32.add self 1
    let total = 99
    break
  break total
io const snapshot = func () => return do:
  let values = #[1, 2]
  let total = 0
  for value in values:
    values := #[99]
    total := @u32.add self value
  break total
io const floating = func () => return do:
  let total = 0.0
  for value in #[1.0, 1.5, 2.0]:
    total := @f32.add self value
  break total
"###,
    );
    check(&mut guest, "swap", Unit, U32(21));

    check(&mut guest, "branch", Unit, U32(22));

    check(&mut guest, "shadow_break", Unit, U32(99));

    check(&mut guest, "snapshot", Unit, U32(3));

    check(&mut guest, "floating", Unit, F32(4.5));
}

#[test]
fn conditional_successor_shadow() {
    let mut guest = compile(
        r###"
io const run = func () => return do:
  let total = 0
  for index in 0..3:
    if true:
      total := @u32.add self 1
      let total = 99
      use total
  break total
"###,
    );
    check(&mut guest, "run", Unit, U32(3));
}

#[test]
fn invalid_bounds_sources_and_control_scopes() {
    for (source, code) in [
        // unreachable after break
        (
            "io const run = func () => return do:
  for ever:
    break
    use ()
  break 0
",
            "unreachable_statement",
        ),
        // break outside
        (
            "io const run = func () => return do:
  break
",
            "break_scope",
        ),
        // continue outside
        (
            "io const run = func () => return do:
  continue
",
            "continue_scope",
        ),
        // continue lambda boundary
        (
            "io const run = func () => return do:
  for ever:
    let closure = func () => return do:
      continue
    break
  break 0
",
            "continue_scope",
        ),
        // unreachable after continue
        (
            "io const run = func () => return do:
  for ever:
    continue
    use ()
",
            "unreachable_statement",
        ),
        // break lambda boundary
        (
            "io const run = func () => return do:
  for ever:
    let closure = func () => return do:
      break
    break 42
",
            "break_scope",
        ),
        // loop local escape
        (
            "io const run = func () => return do:
  for index in 0..3:
    use ()
  break index
",
            "unknown_value",
        ),
        // loop carry type change
        (
            "io const run = func () => return do:
  let total = 0
  for index in 0..3:
    total := true
  break total
",
            "type_mismatch",
        ),
        // range f32
        (
            "io const run = func () => return do:
  for index in 0.0..3:
    use ()
  break 0
",
            "type_mismatch",
        ),
        // array scalar
        (
            "io const run = func () => return do:
  for value in 3:
    use ()
  break 0
",
            "missing_member",
        ),
    ] {
        reject(source, code);
    }
}

#[test]
fn large_runtime_bounds_keep_constant_stack() {
    let mut guest = compile(
        r###"
io const run = func (limit: U32) : U32 => return do:
  let total = 0
  for index in 0..limit:
    total := @u32.add self index
  break total
"###,
    );
    check(&mut guest, "run", U32(0), U32(0));
    check(&mut guest, "run", U32(100000), U32(704982704));
    check(&mut guest, "run", U32(100001), U32(705082704));
}

#[test]
fn continue_and_guarded_body_perform_same_effects() {
    let mut guest = compile(
        r###"
io const skipped = func (record: U32 -> U32 ! {Foreign}) => return do:
  let total = 0
  for index in 0..5:
    if @u32.eq index 2:
      continue
    use record index
    total := @u32.add self index
  break total
io const guarded = func (record: U32 -> U32 ! {Foreign}) => return do:
  let total = 0
  for index in 0..5:
    if @u32.eq index 2:
      use ()
    else:
      use record index
      total := @u32.add self index
  break total
"###,
    );
    let run = |guest: &mut squid_cli::test_harness::GuestInstance, name| {
        let events = Arc::new(Mutex::new(Vec::new()));
        let trace = Arc::clone(&events);
        let total = guest
            .call_with_callback(name, move |value| {
                trace.lock().unwrap().push(value.clone());
                Ok(value)
            })
            .unwrap();
        assert_eq!(total, U32(8));
        Arc::try_unwrap(events).unwrap().into_inner().unwrap()
    };
    let skipped = run(&mut guest, "skipped");
    assert_eq!(skipped, [U32(0), U32(1), U32(3), U32(4)]);
    assert_eq!(run(&mut guest, "guarded"), skipped);
}

#[test]
fn continue_preserves_iteration_array_values() {
    let mut guest = compile(
        r###"
io const run = func (count: U32) => return do:
  let checksum = 0
  for index in 0..count:
    let discarded = @array.fill 8192 index
    checksum := @u32.add self discarded[8191]
    continue
  break checksum
"###,
    );
    for iterations in [8, 40, 8] {
        check(
            &mut guest,
            "run",
            U32(iterations),
            U32(iterations * (iterations - 1) / 2),
        );
    }
}

#[test]
fn continue_advances_packed_rows_across_boundaries() {
    let mut guest = compile(
        r###"
io const run = func (count: U32) => return do:
  let rows = @array.generate count (func index => return {value: index, extra: @u32.add index 1})
  let total = 0
  for row in rows:
    if @u32.eq (@u32.rem row.value 2) 0:
      continue
    total := @u32.add self row.value
  break total
"###,
    );
    for count in [0, 1, 2, 83, 244, 245, 1000, 1025] {
        check(&mut guest, "run", U32(count), U32((count / 2).pow(2)));
    }
}

#[test]
fn for_patterns_skip_nonmatching_elements() {
    let mut guest = compile(
        r###"
import { lines, parse_u32 } from "std/text"

io parsed_ids (input: Text): U32 =>
  let parsed = #[parse_u32 line | line <- lines input]
  let total = 0
  for $Some id in parsed:
    total := self * 10 + id
    if id == 3:
      break
  return total

io first_digit_of_single_character_lines (input: Text): U32 =>
  let total = 0
  for [digit] in lines input:
    total := self * 10 + digit - 48
  return total

io packed_matches (): U32 =>
  let total = 0
  for (true, value) in %[(false, 9), (true, 2), (false, 8), (true, 4)]:
    total := self * 10 + value
  return total

io literal_range (limit: U32): U32 =>
  let count = 0
  for 2 in 0..limit:
    count := self + 1
  return count
"###,
    );
    check(
        &mut guest,
        "parsed_ids",
        Text("bad\n1\nnope\n3\n4".into()),
        U32(13),
    );
    check(&mut guest, "parsed_ids", Text("bad\nnope".into()), U32(0));
    check(
        &mut guest,
        "first_digit_of_single_character_lines",
        Text("20\n1\n\n3\n40".into()),
        U32(13),
    );
    check(&mut guest, "packed_matches", Unit, U32(24));
    check(&mut guest, "literal_range", U32(2), U32(0));
    check(&mut guest, "literal_range", U32(5), U32(1));
}
