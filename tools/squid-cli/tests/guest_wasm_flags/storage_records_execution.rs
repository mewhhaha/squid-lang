use super::helpers::*;

#[test]
fn closed_catalog_layouts_preserve_independent_state() {
    let fields = (0..305)
        .map(|i| format!("f{i}: U32"))
        .collect::<Vec<_>>()
        .join(", ");
    let values = (0..305)
        .map(|i| format!("f{i}: {i}"))
        .collect::<Vec<_>>()
        .join(", ");
    let owners = (0..160)
        .map(|i| format!("const owner_{i}: Array Catalog = #[]"))
        .collect::<Vec<_>>()
        .join("\n");
    let reads = (0..160)
        .map(|i| format!("  total := @u32.add total (@array.length owner_{i})"))
        .collect::<Vec<_>>()
        .join("\n");
    let source = format!(
        r###"type Catalog is data = $Catalog {{{fields}}}
const catalog: Catalog = $Catalog {{{values}}}
{owners}
io const answer = func () => return do:
  let selected: Array U32 = #[0]
  let changed = #[catalog]
  let independent = #[catalog]
  changed[0].f0 := 900
  let total = selected[0]
{reads}
  return #[total, changed[0].f0, independent[0].f0]
"###
    );
    let mut guest = compile(&source);
    check(&mut guest, "answer", Unit, words([0, 900, 0]));
    check(&mut guest, "answer", Unit, words([0, 900, 0]));
}

#[test]
fn impossible_variant_arms() {
    let mut guest = compile(
        r###"
type Choice is data = $No | $Rows &[U32]
const count = func (choice: Choice): U32 => return case choice of
  $No => 42
  $Rows rows => do:
    let total = 0
    for value in rows:
      total := self + value
    break total
io const answer = func (): U32 => return do:
  let marker: Array U32 = #[]
  let rows: Array Choice = #[$No]
  return count rows[0]
"###,
    );
    check(&mut guest, "answer", Unit, U32(42));
}

#[test]
fn nested_inactive_payloads() {
    let mut guest = compile(
        r###"
type Choice is data = $No | $Rows &[U32]
const choose = func (absent: Bool): Maybe Choice => return do:
  if absent:
    return $Nothing
  return $Some $No
io const answer = func (absent: Bool): U32 => return do:
  let marker: Array U32 = #[]
  let values: Array (Maybe Choice) = #[choose absent]
  return case values[0] of
    $Nothing => 7
    $Some $No => 42
    $Some ($Rows rows) => rows.at 0
"###,
    );
    check(&mut guest, "answer", Bool(false), U32(42));
    check(&mut guest, "answer", Bool(true), U32(7));
}

#[test]
fn empty_owner_alternatives() {
    let mut guest = compile(
        r###"
io const answer = func (present: Bool): U32 => return do:
  let source: Array U32 = #[21]
  let early_empty: Array {rows: &[U32]} = #[]
  let populated: Array {rows: &[U32]} = #[{rows: &source[0..1]}]
  let late_empty: Array {rows: &[U32]} = #[]
  let first = if present then populated else early_empty
  let second = if present then populated else late_empty
  let total = 0
  for item in first:
    total := self + item.rows.at 0
  for item in second:
    total := self + item.rows.at 0
  return total
"###,
    );
    check(&mut guest, "answer", Bool(true), U32(42));
    check(&mut guest, "answer", Bool(false), U32(0));
}

#[test]
fn data_stack_layouts() {
    let result = build(
        r###"
type Position is data = $Position {z: U32, x: F32}
type Box a is data = $Box {value: a}
const seed_positions: Array Position = #[$Position (7, 1.5)]
io const read = func (): Array F32 => return do:
  let positions = @storage.copy seed_positions
  let first = positions.at 0
  let $Position (z, x) = first
  let boxes: Array (Box U32) = #[$Box 40]
  let pushed = @storage.push positions ($Position {x: 2.5, z: 9})
  boxes[0] := $Box 42
  let $Box number = boxes[0]
  return #[first.x, x, U32.to_f32 z, (positions.at 1).x, U32.to_f32 boxes[0].value, U32.to_f32 number]
"###,
    );
    let mut guest = guest(&result);
    check(
        &mut guest,
        "read",
        Unit,
        floats([1.5, 1.5, 7.0, 2.5, 42.0, 42.0]),
    );
    check(
        &mut guest,
        "read",
        Unit,
        floats([1.5, 1.5, 7.0, 2.5, 42.0, 42.0]),
    );
    assert!(guest.guest.module().exports().iter().all(|(name, _, _)| {
        ["retain", "release", "cycle"]
            .iter()
            .all(|part| !name.contains(part))
    }));
}

#[test]
fn nominal_wrapper_borrows() {
    let mut guest = compile(
        r###"
type Borrow is data = $Borrow {target: &U32}
io const answer = func () => return do:
  let items: Array U32 = #[40]
  items[0] := 42
  let borrowed = $Borrow (&items[0])
  return @storage.load borrowed.target
"###,
    );
    check(&mut guest, "answer", Unit, U32(42));
}

#[test]
fn inline_updates_and_explicit_copies() {
    let mut guest = compile(
        r###"
type Point is data = $Point {z: U32, x: F32}
type World is data = $World {points: Array Point}
const points: Array Point = #[$Point (7, 1.5)]
io const answer = func (step: F32): Array F32 => return do:
  let current = $Point (points[0].z, points[0].x + step)
  let world = $World #[current]
  let checkpoint = @storage.copy world.points
  let before = world.points.at 0
  world.points := do:
    let pts = self
    if 0 < pts.length:
      pts[0].x := self + 1.0
    break pts
  let row = world.points.at 0
  row.z := 42
  let record = {nested: {z: 3, x: 2.0}, count: 1}
  let old = record
  record.nested.x := self * 2.0
  return #[(world.points.at 0).x, (checkpoint.at 0).x, before.x, U32.to_f32 row.z, U32.to_f32 points[0].z, record.nested.x, old.nested.x]
"###,
    );
    check(
        &mut guest,
        "answer",
        F32(0.0),
        floats([2.5, 1.5, 1.5, 42.0, 7.0, 4.0, 2.0]),
    );
    check(
        &mut guest,
        "answer",
        F32(1.0),
        floats([3.5, 2.5, 2.5, 42.0, 7.0, 4.0, 2.0]),
    );
}

#[test]
fn indexed_update_selects_once_and_pins_extent() {
    let mut guest = compile(
        r###"
io const answer = func () => return do:
  let calls: Array U32 = #[0]
  let values: Array U32 = #[40]
  values[(do:
    calls[0] := self + 1
    break 0) % 1] := self + calls[0] + 1
  return values[0]
"###,
    );
    check(&mut guest, "answer", Unit, U32(42));
    let mut guest = compile(
        r###"
io const bad = func () => return do:
  let values: Array U32 = #[40]
  values[0] := do:
    let removed = @storage.pop values
    break 42
  return values.at 0
"###,
    );
    guest.call_expect_trap("bad", Unit);
}

#[test]
fn generic_pool_specialization() {
    let mut guest = compile(
        r###"
type Pool a is data = $Pool {values: Array a}
const empty = func (): Pool a => return $Pool #[]
const add = func (pool: own Pool a) -> (value: a): Pool a => return do:
  pool.values := @storage.push self value
  return pool
const first = func (pool: Pool a): a => return pool.values.at 0
const create = func (value: a): Pool a => return do:
  let pool: Pool a = empty ()
  return add pool value
io const answer = func (): Array F32 => return do:
  let integers = create 41
  let floats = create 2.5
  let points = create {x: 1.5, z: 9}
  integers := add self 42
  return #[U32.to_f32 (first integers), first floats, (first points).x, U32.to_f32 (integers.values.at 1)]
"###,
    );
    check(&mut guest, "answer", Unit, floats([41.0, 2.5, 1.5, 42.0]));
}

#[test]
fn nested_writes_preserve_sibling_mutations() {
    let mut guest = compile(
        r###"
type Point is data = $Point {z: U32, x: U32}
io const answer = func (): Array U32 => return do:
  let rows: Array {point: Point, count: U32} = #[{point: $Point (7, 1), count: 3}]
  rows[0].point.x := do:
    rows[0].point.z := 9
    rows[0].count := 4
    break self + 1
  return #[rows[0].point.x, rows[0].point.z, rows[0].count]
"###,
    );
    check(&mut guest, "answer", Unit, words([2, 9, 4]));
}

#[test]
fn fixed_array_builders() {
    let mut guest = compile(
        r###"
import * as array from "std/array"
const copied = func (items: Array a): Array a => return array.generate items.length (func index => return items.at index)
io const answer = func (count: U32): Array U32 => return do:
  let storage: Array U32 = #[1]
  let values = array.generate count (func index => return index + 10)
  let checkpoint = copied values
  let replaced = array.replace 0 42 values
  let filled = array.fill 2 7
  let joined = array.concat (array.slice 0 1 replaced) filled
  let borrowed = joined.view 1 joined.length
  let extended = array.push 9 borrowed
  if 1 < joined.length:
    joined[1] := 100
  return array.concat #[values.at 0, checkpoint.at 0, @storage.length storage] extended
"###,
    );
    check(&mut guest, "answer", U32(3), words([10, 10, 1, 7, 7, 9]));
}

#[test]
fn optional_owner_descriptors() {
    let mut guest = compile(
        r###"
const choose = func (value: U32): Maybe (Array U32) => return do:
  if value == 0:
    return $Nothing
  let rows: Array U32 = #[value, value + 1]
  return $Some rows
io const answer = func (value: U32): U32 => return do:
  let result = choose value
  let other = choose (value + 2)
  let total = case result of
    $Some rows => rows.at 0 + rows.at 1
    $Nothing => 10
  let $Some rows = other else:
    return 999
  return total + rows.at 0 + rows.at 1
"###,
    );
    for _ in 0..100 {
        check(&mut guest, "answer", U32(0), U32(15));
        check(&mut guest, "answer", U32(3), U32(18));
    }
}

#[test]
fn inactive_generic_variant_binders() {
    let mut guest = compile(
        r###"
type Wrapped [left, right] is data = $Wrapped { value: left, count: right }
type Read is data = $Items { rows: Wrapped [&[U32], U32], next: U32 } | $Reset U32
const read = func (rows: &[U32]) -> (reset: Bool): Read => return
  if reset then $Reset 7 else $Items { rows: $Wrapped { value: rows, count: 1 }, next: 3 }
io const answer = func (reset: Bool): U32 => return do:
  let values: Array U32 = #[42]
  return case read (&values[0..1]) reset of
    $Reset next => next
    $Items {rows, next} => rows.value.at 0 + next
"###,
    );
    check(&mut guest, "answer", Bool(true), U32(7));
    check(&mut guest, "answer", Bool(false), U32(45));
}

#[test]
fn copy_only_initialized_borrow_alternatives() {
    let mut guest = compile(
        r###"
type Choice is data = $No | $Rows &[U32] | $Other Bool
io const answer = func (borrow: Bool): U32 => return do:
  let owner: Array U32 = #[42]
  let plain: Array Choice = #[$No, $Other true]
  let copied = @array.generate plain.length (func i => return plain.at i)
  let mixed: Array Choice = #[if borrow then $Rows (&owner[0..1]) else copied.at 1]
  let again = @array.generate mixed.length (func i => return mixed.at i)
  return case again.at 0 of
    $No => 0
    $Rows rows => rows.at 0
    $Other flag => if flag then 7 else 8
"###,
    );
    check(&mut guest, "answer", Bool(false), U32(7));
    check(&mut guest, "answer", Bool(true), U32(42));
}

#[test]
fn complete_borrow_shape_before_loop() {
    let mut guest = compile(
        r###"
type Choice is data = $No | $Rows &[U32]
io const answer = func (): Array U32 => return do:
  let owner: Array U32 = #[42]
  let total = 0
  for i in 0 .. 2:
    let rows: Array Choice = #[$No]
    rows[0] := $Rows (&owner[0..1])
    let copied = @storage.copy rows
    total := self + (case copied.at 0 of
      $No => 0
      $Rows view => view.at 0)
  let counts = @array.generate 2 (func i => return do:
    let generated_rows: Array Choice = #[$No]
    generated_rows[0] := $Rows (&owner[0..1])
    let copied = @storage.copy generated_rows
    return case copied.at 0 of
      $No => 0
      $Rows view => view.at 0)
  return #[total, counts.at 0, counts.at 1]
"###,
    );
    check(&mut guest, "answer", Unit, words([84, 42, 42]));
}
