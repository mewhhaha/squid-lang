use super::helpers::*;

#[test]
fn selected_fields_preserve_order_and_bounds() {
    let mut guest = session(
        r####"type Point is data = $Point {padding: U32, x: F32, y: F32}
type Row is data = $Row {prefix: U32, count: U32, untouched: U32, point: Point}
const row = func (value: U32): Row => return $Row {point: $Point {y: -0.0, padding: 29, x: 1.25}, untouched: 100, count: value, prefix: 71}
io const ordered = func (input: U32) => return do:
  let rows: Array Row = #[row input]
  let effects: Array U32 = #[0]
  let idx0 = do:
    effects[0] := self + 1
    break 0
  if idx0 < rows.length:
    rows[idx0].count := do:
      effects[0] := self * 10 + 2
      if 0 < rows.length:
        rows[0].untouched := 77
      break @u32.add self 5
  if 0 < rows.length:
    rows[0].count := do:
      let grown = @storage.extend rows (@array.generate 64 row)
      if 64 < grown.length:
        if grown[64].count != 63:
          @panic "Expected appended rows"
      if 0 < rows.length:
        rows[0].prefix := 83
      break @u32.add self 7
  let idx1 = do:
    effects[0] := self + 1
    break 0
  if idx1 < rows.length and 0 < rows.length and 64 < rows.length:
    let selected = rows[idx1].count
    return #[rows[0].count, rows[0].untouched, rows[0].prefix, effects[0], @storage.length rows, rows[64].count, selected]
  return #[]
io const floating = func (input: F32) => return do:
  let rows: Array Row = #[row 0]
  rows[0].point.x := input
  rows[0].point.y := do:
    rows[0].point.padding := 47
    break self
  return #[rows[0].point.x, rows[0].point.y, @u32.to_f32 rows[0].point.padding, @u32.to_f32 rows[0].prefix]
io const joined = func (choose_left: Bool) => return do:
  let left: Array Row = #[row 10]
  let right: Array Row = #[row 20]
  if choose_left:
    left[0].count := @u32.add self 9
  else:
    right[0].count := @u32.add self 9
  return #[left[0].count, right[0].count, left[0].untouched, right[0].untouched]
io const out_of_bounds_trap = func (at: U32): U32 => return do:
  let rows: Array Row = #[row 1]
  if at < rows.length:
    rows[at].count := @u32.div 99 0
    return rows[0].count
  @panic "oob"
io const out_of_bounds_ok = func (): Array U32 => return do:
  let rows: Array Row = #[row 1]
  let trace: Array U32 = #[0]
  rows[0].count := do:
    trace[0] := 1
    break 99
  return #[rows[0].count, trace[0]]
io const empty = func (): U32 => return do:
  let rows: Array Row = #[]
  if 0 < rows.length:
    rows[0].count := @u32.div 99 0
    return 0
  @panic "oob"
const Row.consume = func (value: Row): U32 => return value.count
io const getter = func (input: U32) => return do:
  let getter_rows: Array Row = #[]
  getter_rows := @storage.push self (row input)
  let view = &getter_rows[0..1]
  let value = if 0 < view.length then view[0].consume else 0
  getter_rows := @storage.truncate self 0
  return #[value, @storage.length getter_rows]
io const view_bound = func (at: U32): U32 => return do:
  let rows: Array Row = #[row 10, row 20, row 30]
  return ((&rows[1..2]).at at).count
"####,
        &BuildOptions::default(),
    );
    for input in [0u32, 1, 41, 0xffff_fffd, 3, 0] {
        check(&mut guest, "getter", input, words([input, 0]));
        let sum = input.wrapping_add(12);
        check(
            &mut guest,
            "ordered",
            input,
            words([sum, 77, 83, 13, 65, 63, sum]),
        );
    }
    for input in [-0.0f32, 1.25, -10.5, -0.0] {
        check_floats(&mut guest, "floating", input, [input, -0.0, 47.0, 71.0]);
    }
    check(&mut guest, "joined", true, words([19, 20, 100, 100]));
    check(&mut guest, "joined", false, words([10, 29, 100, 100]));
    check(&mut guest, "view_bound", 0u32, 20u32);
    trap(&mut guest, "view_bound", 1u32);
    assert!(trap(&mut guest, "out_of_bounds_trap", 1u32).contains("unreachable"));
    assert!(trap(&mut guest, "empty", AbiValue::Unit).contains("unreachable"));
    assert!(trap(&mut guest, "out_of_bounds_trap", 0u32).contains("divide by zero"));
    check(
        &mut guest,
        "out_of_bounds_ok",
        AbiValue::Unit,
        words([99, 1]),
    );
}
