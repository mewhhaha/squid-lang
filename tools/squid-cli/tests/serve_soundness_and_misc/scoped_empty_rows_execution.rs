use super::helpers::*;
use std::sync::{
    Arc,
    atomic::{AtomicU32, Ordering::Relaxed},
};
#[test]
fn empty_borrowed_row_traversal_and_bounds_traps() {
    let mut guest = session_guest(
        r####"
type Row is data = $Row {text: &[U32]}
type Plain is data = $Plain {amount: U32}
const append = func (rows: own Array Row) -> (text: &[U32]): Array Row => return do:
  rows := @storage.push self ($Row {text})
  return rows
const consume = func (row: Row): U32 => return row.text.at 0
io const empty = func (count: U32): U32 => return do:
  let rows: Array Row = #[]
  let total = 0
  for row in rows:
    for code in row.text:
      total := self + code
  return total
io const seeded = func (count: U32): U32 => return do:
  let labels: Array U32 = #[65]
  let rows: Array Row = #[]
  if count > 0:
    rows := @storage.push self ($Row {text: &labels[0..1]})
  let total = 0
  for row in rows:
    for code in row.text:
      total := self + code
  return total
io const joined = func (choose: U32): U32 => return do:
  let first: Array Row = #[]
  let second: Array Row = #[]
  let rows = if choose == 0 then first else second
  let total = 0
  for row in rows:
    for code in row.text:
      total := self + code
  return total
io const mixed = func (choose: U32): U32 => return do:
  let labels: Array U32 = #[65]
  let first: Array Row = #[]
  let second: Array Row = #[$Row {text: &labels[0..1]}]
  let rows = if choose == 0 then first else second
  let total = 0
  for row in rows:
    for code in row.text:
      total := self + code
  return total
io const alias_write = func (count: U32): U32 => return do:
  let labels: Array U32 = #[65]
  let rows: Array Row = #[]
  for index in 0 .. count:
    rows := append self (&labels[0..1])
  let total = 0
  for row in rows:
    for code in row.text:
      total := self + code
  return total
io const skipped = func (index_effect: U32 -> U32 ! {Foreign}): U32 ! {Foreign} => return do:
  let labels: Array U32 = #[65]
  let rows: Array Row = #[]
  if false:
    use idx <- index_effect 0
    let row = rows.at idx
    return row.text.at 0
  rows := @storage.push self ($Row {text: &labels[0..1]})
  if 0 < rows.length:
    return rows[0].text.at 0
  return 0
io const direct = func (index_effect: U32 -> U32 ! {Foreign}): U32 ! {Foreign} => return do:
  let rows: Array Row = #[]
  use idx <- index_effect 0
  return (rows.at idx).text.at 0
io const pattern = func (index_effect: U32 -> U32 ! {Foreign}): U32 ! {Foreign} => return do:
  let rows: Array Row = #[]
  use idx <- index_effect 0
  let $Row {text} = rows.at idx
  return text.at 0
io const argument = func (index_effect: U32 -> U32 ! {Foreign}): U32 ! {Foreign} => return do:
  let rows: Array Row = #[]
  use idx <- index_effect 0
  return consume (rows.at idx)
io const record = func (index_effect: U32 -> U32 ! {Foreign}): U32 ! {Foreign} => return do:
  let rows: Array Row = #[]
  use idx <- index_effect 0
  let stored = {row: rows.at idx}
  return stored.row.text.at 0
io const array = func (index_effect: U32 -> U32 ! {Foreign}): Array U32 ! {Foreign} => return do:
  let rows: Array Row = #[]
  use idx <- index_effect 0
  return #[(rows.at idx).text.at 0]
io const copied = func (): U32 => return do:
  let rows: Array Row = #[]
  let copy = @storage.copy rows
  return copy.length
io const plain = func (count: U32): U32 => return do:
  let rows: Array Plain = #[]
  let total = 0
  for index in 0 .. count:
    if index > 0 and 0 < rows.length:
      total := self + rows[0].amount
    rows := @storage.push self ($Plain {amount: index + 1})
  return total
"####,
        &Default::default(),
    );
    for count in [0_u32, 1, 4] {
        let seeded = if count == 0 { 0 } else { 65 };
        for (name, expected) in [
            ("empty", 0),
            ("seeded", seeded),
            ("joined", 0),
            ("mixed", seeded),
            ("alias_write", count * 65),
            ("plain", count.saturating_sub(1)),
        ] {
            assert_eq!(word(&mut guest, name, count), expected, "{name}");
        }
    }
    let effects = Arc::new(AtomicU32::new(0));
    let skipped = Arc::clone(&effects);
    assert_eq!(
        guest
            .call_with_callback("skipped", move |_| {
                skipped.fetch_add(1, Relaxed);
                Ok(U32(0))
            })
            .unwrap(),
        U32(65)
    );
    assert_eq!(call(&mut guest, "copied", Unit), U32(0));
    assert_eq!(effects.load(Relaxed), 0);
    for name in ["direct", "pattern", "argument", "record", "array"] {
        for index in [0, 1, u32::MAX] {
            let effects = Arc::clone(&effects);
            callback_trap(guest.call_with_callback(name, move |_| {
                effects.fetch_add(1, Relaxed);
                Ok(U32(index))
            }));
        }
    }
    assert_eq!(effects.load(Relaxed), 15);
    assert_eq!(word(&mut guest, "seeded", 1), 65);
    assert_eq!(word(&mut guest, "empty", 0), 0);
}
