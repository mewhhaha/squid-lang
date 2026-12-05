use super::helpers::{assert_call, float_bits, no_prelude, reject, run, run_with};
use squid_cli::test_harness::AbiValue::*;

#[test]
fn nested_shared_scalar_calls_preserve_wrapping_and_floating_point_bits() {
    run(
        r##"
const step = func (value: U32): U32 => return @u32.add value 1
const twice = func (value: U32): U32 => return step (step value)
const four = func (value: U32): U32 => return twice (twice value)
const negative = func (value: F32): F32 => return @f32.neg value
const reverse = func (value: F32): F32 => return negative (negative value)
const identity = func value => return value
io const answer = func (input: U32): U32 => return do:
  let marker: Array U32 = #[input]
  return four (identity marker[0])
io const floating = func (input: F32): F32 => return do:
  let marker: Array F32 = #[input]
  return reverse (identity marker[0])
"##,
        |guest| {
            for value in [0u32, 41, 0xffff_fffd, u32::MAX] {
                assert_call(guest, "answer", U32(value), U32(value.wrapping_add(4)));
            }
            for value in [0.0, -0.0, 1.5, -3.25, f32::INFINITY, f32::NEG_INFINITY] {
                assert_eq!(
                    float_bits(guest.call("floating", F32(value)).unwrap()),
                    value.to_bits()
                );
            }
        },
    );
}

#[test]
fn owned_finite_nested_callbacks_distinguish_selected_callback_identities() {
    run(
        r##"
const invoke = func callback -> value => return callback value
const successor = func (value: U32) => return @u32.add value 1
const outer = func (value: U32) => return invoke successor value
io const answer = func (input: U32) => return do:
  let rows: Array U32 = #[input]
  return invoke outer rows[0]
"##,
        |guest| {
            for input in [0, 1, 40] {
                assert_call(guest, "answer", U32(input), U32(input + 1));
            }
        },
    );
}

#[test]
fn owned_partial_and_oversaturated_applications_do_not_become_selected_cycles() {
    run(
        r##"
const successor = func (value: U32) => return @u32.add value 1
const choose = func callback -> (left: U32) -> (right: U32) => return callback (@u32.add left right)
const shifted = func (base: U32) => return do:
  let saved = base
  return func (value: U32) => return @u32.add saved value
io const answer = func (input: U32) => return do:
  let rows: Array U32 = #[input]
  let partial = choose successor rows[0]
  return @u32.add (shifted rows[0] 2) (@u32.add (partial 1) (partial 2))
"##,
        |guest| {
            for input in [0, 1, 40] {
                assert_call(guest, "answer", U32(input), U32(input * 3 + 7));
            }
        },
    );
}

#[test]
fn owned_source_operators_honor_associated_declarations_without_changing_explicit_primitives() {
    run_with(
        r##"
func (+) left -> right => return @type.call "add" left right
type Number is data = $Number U32
const Number.add = func (left: Number) -> (right: U32) => return do:
  let $Number value = left
  return @u32.sub value right
io const answer = func (input: U32) => return do:
  let rows: Array U32 = #[input]
  return @u32.add (($Number rows[0]) + 2) 1
"##,
        &no_prelude(),
        |guest| {
            assert_call(guest, "answer", U32(43), U32(42));
        },
    );
}

#[test]
fn reusable_scalar_results_retain_their_semantic_type_through_generic_callers() {
    run(
        r##"
const successor = func (value: U32) => return @u32.add value 1
const use_result = func callback -> value => return callback value > 2
io const answer = func (input: U32) => return do:
  let rows: Array U32 = #[input]
  let captured = func value => return @u32.add value 1
  return use_result successor rows[0] and use_result captured rows[0]
"##,
        |guest| {
            assert_call(guest, "answer", U32(2), Bool(true));
            assert_call(guest, "answer", U32(1), Bool(false));
        },
    );
}

#[test]
fn owned_calls_select_associated_declarations_from_checked_operands_in_order() {
    run(
        r##"
type Pair is data = $Pair { x: F32, y: F32 }
const Pair.add = func (left: Pair) -> (right: Pair): Pair => return
  $Pair { x: left.x + right.x, y: left.y + right.y }
const combine = func left -> right => return left + right
const convert = func value => return from value
io const run = func (input: U32): F32 => return do:
  let calls: Array U32 = #[0]
  let point = combine (do:
    calls[0] := calls[0] + 1
    break $Pair { x: convert input, y: 2.0 }
  ) (do:
    calls[0] := calls[0] + 10
    break $Pair { x: 1.0, y: 3.0 }
  )
  let count: F32 = convert calls[0]
  return point.x + point.y + count
"##,
        |guest| {
            assert_call(guest, "run", U32(44), F32(61.0));
            assert_call(guest, "run", U32(3), F32(20.0));
        },
    );
}

#[test]
fn owned_call_destinations_and_scalar_captures_survive_repeated_invocations() {
    run(
        r##"
const row = func (value: U32) => return #[value, 7]
const number = func (value: U32) => return value + 1
const captured = func (base: U32) => return do:
  let add = func (value: U32) => return base + value
  break add 2 + add 3
io const answer = func (input: U32) => return do:
  let mode: Array U32 = #[]
  let first = row input
  let second = row (input + 1)
  break number (first.at 0) + number (second.at 0) + first.at 1 + captured input
"##,
        |guest| {
            for value in [0, 10, 40, 1, 0] {
                assert_call(guest, "answer", U32(value), U32(4 * value + 15));
            }
        },
    );
}

#[test]
fn generic_array_traversal_retains_cursor_identity_and_known_stage_callbacks() {
    run(
        r##"
const run = func (stages: {update: own {rows: Array U32} -> U32 -> {rows: Array U32}}) -> (access: own {rows: Array U32}) -> events => return do:
  for event in events:
    access := stages.update access event
  return access
const update = func (access: own {rows: Array U32}) -> event => return do:
  access.rows := do:
    let rows = self
    if 0 < rows.length:
      rows[0] := rows[0] + event
    break rows
  return access
const policy = {update}
io const answer = func (input: U32) => return do:
  let rows: Array U32 = #[input]
  let access = {rows}
  access := run policy access #[1, 2, 3]
  let empty: Array U32 = #[]
  access := run policy access empty
  return access.rows.at 0
"##,
        |guest| {
            assert_call(guest, "answer", U32(10), U32(16));
            assert_call(guest, "answer", U32(0), U32(6));
        },
    );
}

#[test]
fn inline_call_results_preserve_record_fields_and_reclaim_caller_scratch() {
    run(
        r##"
type Pair is data = $Pair { left: U32, right: F32 }
const calculate = func (input: Pair) => return do:
  if @u32.eq input.left 0:
    return $Pair { left: 7, right: input.right }
  return $Pair { left: @u32.add input.left 1, right: @f32.add input.right 0.5 }
const adjust = func (input: Pair) => return calculate input
io const answer = func (input: U32) => return do:
  let rows: Array U32 = #[0]
  for index in 0 .. input:
    let result = adjust ($Pair { left: index, right: 1.5 })
    rows[0] := @u32.add rows[0] result.left
  let last = adjust ($Pair { left: 1, right: 1.5 })
  return @u32.add rows[0] (F32.to_u32 last.right)
"##,
        |guest| {
            assert_call(guest, "answer", U32(0), U32(2));
            assert_call(guest, "answer", U32(3), U32(14));
            assert_call(guest, "answer", U32(100000), U32(705082712));
            assert_call(guest, "answer", U32(3), U32(14));
        },
    );
}

#[test]
fn reusable_readers_keep_caller_owners_epochs_and_view_offsets() {
    run(
        r##"
const read = func (rows: &[U32]) -> (index: U32) => return if index < rows.length then @storage.read rows index else 0
const linked = func (value: ^U32) => return @storage.load value
const owned = func (rows: Array U32) => return if 0 < rows.length then @storage.read rows 0 else 0
io const answer = func (input: U32) => return do:
  let rows: Array U32 = #[input, 9]
  let other: Array U32 = #[7, 11]
  let first = read (&rows[1..2]) 0
  let second = read (&other[0..1]) 0
  rows[1] := 12
  let last = read (&rows[1..2]) 0
  let links: Array U32 = #[12]
  let link = @storage.link links 0
  return @u32.add (owned rows) (@u32.add first (@u32.add second (@u32.add last (linked link))))
"##,
        |guest| {
            assert_call(guest, "answer", U32(2), U32(42));
            assert_call(guest, "answer", U32(0), U32(40));
            assert_call(guest, "answer", U32(7), U32(47));
        },
    );
}

#[test]
fn partially_applied_global_constructors_retain_each_remaining_argument_type() {
    run(
        r##"
type Rect is data = $Rect {x: U32}
type Node is data = $Node {role: U32, id: U32, parent: U32, name: &[U32], rect: Rect}
const node = func (role: U32) -> (id: U32) -> (parent: U32) -> (name: &[U32]) -> (rect: Rect) => return
  $Node {role, id, parent, name, rect}
const group = node 7
io const answer = func (input: U32) => return do:
  let names: Array U32 = #[input]
  let made = group 2 3 (&names[0..1]) ($Rect {x: 5})
  return made.role + made.id + made.parent + made.name.at 0 + made.rect.x
"##,
        |guest| {
            assert_call(guest, "answer", U32(25), U32(42));
            assert_call(guest, "answer", U32(0), U32(17));
        },
    );
}

#[test]
fn generic_dependent_readers_establish_empty_owner_element_types_before_emission() {
    run(
        r##"
import * as array from "std/array"
type Reader is data = $Reader { value: F32 }
const Reader.length = func (reader: Reader): U32 => return 3
const Reader.at = func (reader: Reader) -> (index: U32): F32 => return reader.value + U32.to_f32 index
io const answer = func (input: U32): F32 => return do:
  let values: Array U32 = #[input, 2, 9]
  let selected = array.filter (func value => return value > 3) (&values[0..values.length])
  let floats = array.filter (func value => return value > 1.5) ($Reader { value: 1.0 })
  let empty = array.filter (func value => return value > 10) selected
  let positions = array.generate 3 identity
  let copied = array.map identity floats
  return U32.to_f32 (selected.length + empty.length + positions.at 2 - 2) + copied.at 0 + copied.at 1
"##,
        |guest| {
            assert_call(guest, "answer", U32(5), F32(7.0));
            assert_call(guest, "answer", U32(1), F32(6.0));
        },
    );
}

#[test]
fn owned_selected_bodies_have_separate_bounded_syntax_and_call_depths() {
    let chain = (0..44)
        .map(|index| {
            format!(
                "const call{index} = func (rows: &[U32]) => return call{} rows",
                index + 1
            )
        })
        .collect::<Vec<_>>()
        .join("\n");
    let source = r##"__CHAIN__
const call44 = func (rows: &[U32]) => return rows.at 0
io const answer = func (input: U32) => return do:
  let rows: Array U32 = #[input]
  return call0 (&rows[0..1])
"##
    .replace("__CHAIN__", &chain);
    run(&source, |guest| {
        assert_call(guest, "answer", U32(42), U32(42));
    });
    let mut nested = "rows[0]".to_owned();
    for _ in 0..140 {
        nested = format!("@u32.add 0 ({nested})");
    }
    let source = r##"io const answer = func (input: U32) => return do:
  let rows: Array U32 = #[input]
  return __NESTED__
"##
    .replace("__NESTED__", &nested);
    reject(&source, "nesting_limit");
}

#[test]
fn owned_descriptor_callbacks_keep_runtime_owners_offsets_and_fresh_contents() {
    run(
        r##"
const reading = func (rows: &[U32]) -> (index: U32) => return do:
  let callback = func (at: U32) => return rows.at at
  return callback index
io const answer = func (input: U32) => return do:
  let first: Array U32 = #[input, 9]
  let second: Array U32 = #[7, 11]
  let before = reading (&first[1..2]) 0
  let other = reading (&second[0..1]) 0
  first[1] := 12
  let after = reading (&first[1..2]) 0
  return @u32.add input (@u32.add before (@u32.add other after))
"##,
        |guest| {
            assert_call(guest, "answer", U32(14), U32(42));
            assert_call(guest, "answer", U32(0), U32(28));
        },
    );
    run(
        r##"
const reading = func (rows: &[U32]) -> (index: U32) => return do:
  let callback = func (at: U32) => return rows.at at
  return callback index
io const answer = func (input: U32) => return do:
  let rows: Array U32 = #[7]
  return reading (&rows[0..1]) input
"##,
        |guest| {
            assert_call(guest, "answer", U32(0), U32(7));
            guest.call_expect_trap("answer", U32(1));
            assert_call(guest, "answer", U32(0), U32(7));
        },
    );
}

#[test]
fn associated_function_results_retain_selected_latent_effect_rows() {
    reject(
        r##"
io const answer = func (input: F32): U32 => return do:
  let rows: Array F32 = #[input, 10.0]
  let wrong: F32 -> U32 = lerp rows[0] rows[1]
  return wrong 0.5
"##,
        "type_mismatch",
    );
    run(
        r##"
io const answer = func (input: F32): F32 => return do:
  let rows: Array F32 = #[input, 10.0]
  let partial = lerp rows[0] rows[1]
  return partial 0.5
"##,
        |guest| {
            assert_call(guest, "answer", F32(2.0), F32(6.0));
            assert_call(guest, "answer", F32(10.0), F32(10.0));
        },
    );
    run(
        r##"
import { Vec3 } from "std/vector"
io const answer = func (input: F32): F32 => return do:
  let rows: Array F32 = #[input]
  let left = $Vec3 {x: rows[0], y: 2.0, z: 4.0}
  let right = $Vec3 {x: 10.0, y: 6.0, z: 8.0}
  let value = lerp left right 0.5
  return value.x + value.y + value.z
"##,
        |guest| {
            assert_call(guest, "answer", F32(2.0), F32(16.0));
        },
    );
}

#[test]
fn captured_callbacks_keep_each_checked_nominal_result_instance() {
    run(
        r##"
type Box is data = $Box U32
const mapped = func transform -> candidate => return Maybe.map transform candidate
io const answer = func (input: U32): U32 => return do:
  let rows: Array U32 = #[input]
  let first = mapped (func value => return $Just (value + rows[0])) ($Just 2)
  let second = mapped (func value => return $Box (value + rows[0])) ($Just 3)
  let $Just ($Just a) = first else:
    return 0
  let $Just ($Box b) = second else:
    return 0
  return a + b
"##,
        |guest| {
            assert_call(guest, "answer", U32(10), U32(25));
            assert_call(guest, "answer", U32(0), U32(5));
        },
    );
    reject(
        r##"
type First is data = $First U32
type Second is data = $Second U32
io const answer = func (input: U32): U32 => return do:
  let rows: Array U32 = #[input]
  let callback: U32 -> First = func value => return $Second (value + rows[0])
  let $First value = callback 2
  return value
"##,
        "type_mismatch",
    );
}

#[test]
fn nested_active_maybe_maps_isolate_captured_actual_type_environments() {
    run(
        r##"
type Box is data = $Box U32
io const answer = func (input: U32): U32 => return do:
  let rows: Array U32 = #[input]
  let result = Maybe.map (func (outer: U32) => return do:
    let previous = Maybe.map (func value => return $Just (value + rows[0])) ($Just outer)
    return Maybe.map (func candidate => return do:
      let $Just value = candidate else:
        return $Box 0
      return $Box (value + 3)) previous) ($Just 2)
  let $Just ($Just ($Box value)) = result else:
    return 0
  return value
"##,
        |guest| {
            assert_call(guest, "answer", U32(10), U32(15));
            assert_call(guest, "answer", U32(0), U32(5));
        },
    );
}

#[test]
fn selected_generic_numeric_helpers_preserve_arithmetic_and_overload_boundaries() {
    run(
        r##"
const difference = func left -> right => return if left > right then left - right else right - left
const choose = func (hash: U32) -> (x: F32) -> (y: F32): F32 => return do:
  let value = if (hash & 1) == 0 then x else 0.0 - x
  return value + (if (hash & 2) == 0 then y else 0.0 - y)
type Number is data = $Number U32
const Number.add = func (left: Number) -> (right: U32) => return do:
  let $Number value = left
  return value - right
io const answer = func (input: U32): F32 => return do:
  let rows: Array U32 = #[input, 2]
  let count = difference rows[0] rows[1]
  let first = choose rows[0] 2.0 4.0
  let second = choose rows[1] 3.0 5.0
  let custom = ($Number 10) + 3
  return U32.to_f32 (count + custom) + first + second
"##,
        |guest| {
            assert_call(guest, "answer", U32(4), F32(13.0));
            assert_call(guest, "answer", U32(1), F32(8.0));
        },
    );
}

#[test]
fn selected_inline_data_helpers_preserve_nominal_fields_and_result_independence() {
    run(
        r##"
type Point is data = $Point {x: F32, y: F32}
const adjust = func (point: Point) -> (amount: F32): Point => return
  $Point {x: point.x + amount, y: point.y - amount}
const finish = func (point: Point) -> (amount: F32): Point => return do:
  let next = adjust point amount
  return $Point {x: next.x * 2.0, y: next.y + 1.0}
io const answer = func (input: F32): F32 => return do:
  let rows: Array F32 = #[input]
  let first = finish ($Point {x: rows[0], y: 10.0}) 2.0
  let second = finish ($Point {x: 3.0, y: 8.0}) 1.0
  return first.x + first.y + second.x + second.y
"##,
        |guest| {
            assert_call(guest, "answer", F32(1.0), F32(31.0));
            assert_call(guest, "answer", F32(5.0), F32(39.0));
        },
    );
}

#[test]
fn readonly_descriptor_records_preserve_nested_owners_and_independent_results() {
    run(
        r##"
type Bundle is data = $Bundle {rows: &[U32], bias: U32}
const folded = func (input: Bundle) => return do:
  let total = input.bias
  let rows = input.rows
  for index in 0..rows.length:
    total := self + rows[index]
  return {total, count: rows.length}
const folded_slice = func (rows: Array U32) -> (start: U32) -> (end: U32) -> (bias: U32) => return
  folded ($Bundle {rows: rows.slice_clamped start end, bias})
io const answer = func (input: U32): U32 => return do:
  let first: Array U32 = #[99, input, 7]
  let second: Array U32 = #[11]
  let older = folded_slice first 1 3 1
  let other = folded_slice second 0 1 2
  first[1] := 5
  let fresh = folded_slice first 1 3 1
  return older.total + other.total + fresh.total + older.count
"##,
        |guest| {
            assert_call(guest, "answer", U32(6), U32(42));
            assert_call(guest, "answer", U32(0), U32(36));
        },
    );
    run(
        r##"
const read = func (rows: &[Maybe U32]): U32 => return case rows.at 0 of
  $Just value => value
  $Nothing => 3
io const answer = func (input: U32): U32 => return do:
  let first: Array (Maybe U32) = #[$Just input]
  let second: Array (Maybe U32) = #[$Nothing]
  return read (&first[0..1]) + read (&second[0..1])
"##,
        |guest| {
            assert_call(guest, "answer", U32(39), U32(42));
            assert_call(guest, "answer", U32(4), U32(7));
        },
    );
}

#[test]
fn static_readonly_callbacks_preserve_captures_targets_and_mutable_fallback() {
    run(
        r##"
const folded = func transform -> (rows: &[U32]): U32 => return do:
  let total = 0
  for value in rows:
    total := self + transform value
  return total
const folded_with_bias = func (bias: Array U32) -> (rows: &[U32]): U32 => return do:
  let captured = bias.view 0 1
  let add = func (value: U32): U32 => return value + captured.at 0
  return folded add rows
io const answer = func (input: U32): U32 => return do:
  let first: Array U32 = #[input, 2]
  let second: Array U32 = #[3]
  let bias: Array U32 = #[7]
  let a = folded_with_bias bias (&first[0..2])
  let b = folded_with_bias bias (&second[0..1])
  let subtract = func (value: U32): U32 => return value - 1
  let c = folded subtract (&first[0..2])
  bias[0] := 9
  let d = folded_with_bias bias (&second[0..1])
  return a + b + c + d
"##,
        |guest| {
            assert_call(guest, "answer", U32(2), U32(42));
            assert_call(guest, "answer", U32(0), U32(38));
        },
    );
    run(
        r##"
const apply_callback = func (callback: own Array U32 -> U32 -> (Array U32, U32)) -> (rows: own Array U32) -> (value: U32): (Array U32, U32) => return callback rows value
io const answer = func (input: U32): U32 => return do:
  let rows: Array U32 = #[1]
  let change = func (rows: own Array U32) -> (value: U32): (Array U32, U32) => return do:
    if 0 < rows.length:
      rows[0] := rows[0] + value
    let v = rows.at 0
    return (rows, v)
  let (rows, first) = apply_callback change rows input
  let (rows, second) = apply_callback change rows 2
  return first + second + rows.at 0
"##,
        |guest| {
            assert_call(guest, "answer", U32(3), U32(16));
        },
    );
}

#[test]
fn returned_reader_aliases_remap_owners_variants_and_captured_view_bounds() {
    run(
        r##"
const window = func (rows: &[U32]) -> (end: U32) => return rows.view 1 end
io const answer = func (input: U32): U32 => return do:
  let rows: Array U32 = #[7, 11]
  let returned = window (&rows[0..2]) input
  return returned.at 0
"##,
        |guest| {
            assert_call(guest, "answer", U32(2), U32(11));
            guest.call_expect_trap("answer", U32(3));
            assert_call(guest, "answer", U32(2), U32(11));
        },
    );
    run(
        r##"
const copied = func (rows: Array U32) => return @copy rows
io const answer = func (input: U32): U32 => return do:
  let original: Array U32 = #[input]
  let independent = copied original
  if 0 < independent.length:
    independent[0] := 9
  return original[0] + independent.at 0
"##,
        |guest| {
            assert_call(guest, "answer", U32(3), U32(12));
            assert_call(guest, "answer", U32(7), U32(16));
        },
    );
}

#[test]
fn returned_optional_views_preserve_impossible_and_dynamic_borrow_alternatives() {
    run(
        r##"
const absent = func (rows: &[U32]): Maybe (&[U32]) => return $Nothing
const maybe = func (rows: &[U32]) -> (present: Bool): Maybe (&[U32]) => return
  if present then $Just rows else $Nothing
io const answer = func (input: U32): U32 => return do:
  let rows: Array U32 = #[input, 7]
  let empty = absent (&rows[0..2])
  let first = maybe (&rows[1..2]) (input > 0)
  let second = maybe (&rows[0..1]) (input == 0)
  let a = case empty of
    $Nothing => 1
    $Just view => view.at 0
  let b = case first of
    $Nothing => 2
    $Just view => view.at 0
  let c = case second of
    $Nothing => 3
    $Just view => view.at 0
  return a + b + c
"##,
        |guest| {
            assert_call(guest, "answer", U32(9), U32(11));
            assert_call(guest, "answer", U32(0), U32(3));
        },
    );
}

#[test]
fn unit_writers_preserve_callback_aliases_growth_views_and_ordered_updates() {
    reject(
        r##"
const execute = func callback -> (rows: Array U32) -> (amount: U32): Unit => return do:
  callback amount
  rows := @storage.push self 1
io const answer = func (input: U32): U32 => return do:
  let rows: Array U32 = #[input]
  let other: Array U32 = #[10]
  let view = &rows[0..1]
  let grow = func (amount: U32): Unit => return do:
    rows := @storage.push self amount
  execute grow rows 2
  execute grow other 3
  execute grow rows 1
  return rows[0] + other[0] + rows.length + view[0]
"##,
        "aliased_update",
    );
    run(
        r##"
type Stage is data = $Cold | $Hot U32
const publish = func (rows: own Array Stage) -> (value: U32): Array Stage => return do:
  if 0 < rows.length:
    rows[0] := $Hot value
  return rows
io const answer = func (input: U32): U32 => return do:
  let rows: Array Stage = #[$Cold]
  let total = 0
  for index in 0..3:
    rows := publish rows (input + index)
    let value = case rows.at 0 of
      $Cold => 0
      $Hot value => value
    total := self + value
  return total
"##,
        |guest| {
            assert_call(guest, "answer", U32(3), U32(12));
            assert_call(guest, "answer", U32(0), U32(3));
        },
    );
    reject(
        r##"
const shrink = func (rows: Array U32): Array U32 => return @storage.truncate rows 0
io const answer = func (input: U32): U32 => return do:
  let rows: Array U32 = #[input]
  let view = &rows[0..1]
  let _ = shrink rows
  return view[0]
"##,
        "aliased_update",
    );
}

#[test]
fn selected_pure_reference_aliases_preserve_numeric_conversion_boundaries() {
    run(
        r##"
const round_down = floor
const again = round_down
const cell = func (value: F32): U32 => return do:
  let rounded = again value
  return if rounded >= 0.0 then F32.to_u32 rounded else 0 - F32.to_u32 (0.0 - rounded)
io const answer = func (input: F32): U32 => return do:
  let rows: Array F32 = #[input, 1.25]
  return cell rows[0] + cell rows[1]
"##,
        |guest| {
            assert_call(guest, "answer", F32(3.9), U32(4));
            assert_call(guest, "answer", F32(-2.3), U32(4294967294));
            assert_call(guest, "answer", F32(0.0), U32(1));
        },
    );
}

#[test]
fn selected_associated_partials_preserve_nested_descriptor_interpolation() {
    run(
        r##"
type Grid is data = $Grid {values: &[F32]}
const sample = func (grid: Grid) -> (x: F32) -> (y: F32): F32 => return do:
  let gx = clamp 0.0 1.0 x
  let gy = clamp 0.0 1.0 y
  return lerp (lerp (grid.values.at 0) (grid.values.at 1) gx) (lerp (grid.values.at 2) (grid.values.at 3) gx) gy
io const answer = func (input: F32): F32 => return do:
  let values: Array F32 = #[input, 2.0, 4.0, 8.0]
  return sample ($Grid {values: &values[0..4]}) 0.25 0.5
"##,
        |guest| {
            assert_call(guest, "answer", F32(2.0), F32(3.5));
            assert_call(guest, "answer", F32(6.0), F32(5.0));
        },
    );
}
