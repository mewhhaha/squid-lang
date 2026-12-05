use super::helpers::*;

#[test]
fn refutable_bindings_preserve_fallback_control_flow() {
    let mut guest = session(
        r####"
type Row is data = $Row {text: &[U32]}
const size = func collections: U32 => return do:
  let total = 0
  for item in collections.rows:
    let row: Row = item
    let text_length: U32 = row.text.length
    total := self + text_length
  return total
io const empty = func (count: U32): U32 => return do:
  let rows: Array Row = #[]
  return size {rows: &rows[0..rows.length]}
io const populated = func (count: U32): U32 => return do:
  let labels: Array U32 = #[65, 66]
  let rows: Array Row = #[]
  if count > 0:
    rows := @storage.push self ($Row {text: &labels[0..2]})
  return size {rows: &rows[0..rows.length]}
io const joined = func (count: U32): U32 => return do:
  let labels: Array U32 = #[65, 66]
  let first: Array Row = #[]
  let second: Array Row = #[$Row {text: &labels[0..2]}]
  let selected = if count == 0 then first else second
  return size {rows: &selected[0..selected.length]}
io const fallback_return = func (value: U32): Array U32 => return do:
  let ticks: Array U32 = #[0]
  let absent: Maybe Row = $Nothing
  let $Just row = absent else:
    ticks[0] := self + 1
    return #[value, ticks[0]]
  return #[row.text.at 0, ticks[0]]
io const fallback_break = func (count: U32): Array U32 => return do:
  let ticks: Array U32 = #[0]
  for index in 0 .. count:
    let absent: Maybe Row = $Nothing
    let $Just row = absent else:
      ticks[0] := self + 1
      break
    return #[row.text.at 0, ticks[0]]
  return #[42, ticks[0]]
io const fallback_continue = func (count: U32): Array U32 => return do:
  let ticks: Array U32 = #[0]
  for index in 0 .. count:
    let absent: Maybe Row = $Nothing
    let $Just row = absent else:
      ticks[0] := self + 1
      continue
    return #[row.text.at 0, ticks[0]]
  return #[42, ticks[0]]
io const evaluated = func (value: U32): Array U32 => return do:
  let ticks: Array U32 = #[0]
  ticks[0] := self + 1
  let needle = value
  let absent: Maybe U32 = $Nothing
  let second = do:
    ticks[0] := self + 1
    break value
  let ($Just item, ^needle) = (absent, second) else:
    ticks[0] := self + 1
    return #[99, ticks[0]]
  return #[item, ticks[0]]
io const dynamic = func (value: U32): Array U32 => return do:
  let ticks: Array U32 = #[0]
  let candidate: Maybe U32 = if value == 0 then $Nothing else do:
    ticks[0] := self + 1
    break $Just value
  let $Just item = candidate else:
    ticks[0] := self + 1
    return #[99, ticks[0]]
  return #[item, ticks[0]]
"####,
        &BuildOptions::default(),
    );
    for count in [0u32, 1, 4] {
        check(&mut guest, "empty", count, 0u32);
        for name in ["populated", "joined"] {
            check(&mut guest, name, count, if count == 0 { 0u32 } else { 2 });
        }
        check(
            &mut guest,
            "fallback_break",
            count,
            words([42, u32::from(count != 0)]),
        );
        check(&mut guest, "fallback_continue", count, words([42, count]));
    }
    for value in [0u32, 1, 42, u32::MAX] {
        check(&mut guest, "fallback_return", value, words([value, 1]));
        check(&mut guest, "evaluated", value, words([99, 3]));
        check(
            &mut guest,
            "dynamic",
            value,
            words([if value == 0 { 99 } else { value }, 1]),
        );
    }
}
