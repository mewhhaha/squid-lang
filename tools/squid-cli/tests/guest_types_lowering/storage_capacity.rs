use super::helpers::{assert_call, reject, run, words};
use squid_cli::test_harness::AbiValue::{Bool, U32};

#[test]
fn dynamic_growth_preserves_neighboring_lengths_and_borrows() {
    run(
        r##"
io const answer = func (overflow: Bool): Array U32 => return do:
  let large: Array U32 = #[41]
  let small: Array U32 = #[1, 2, 3]
  for index in 0 .. 300000:
    large := @storage.push self index
  if overflow:
    small := @storage.push self 4
    small := @storage.push self 5
  let first = &large[0..1]
  return #[large.length + first[0] + small.length]
"##,
        |guest| {
            for (flag, expected) in [(false, 300045), (true, 300047), (false, 300045)] {
                assert_call(guest, "answer", Bool(flag), words([expected]));
            }
        },
    );
}

#[test]
fn reserve_preallocates_owned_arrays_and_rejects_aliased_ones() {
    run(
        r##"
io const answer = func (count: U32): U32 => return do:
  let rows: Array U32 = #[]
  rows := @storage.reserve self count
  for i in 0 .. count:
    rows := @storage.push self i
  return rows.length
"##,
        |guest| {
            for size in [0, 1024] {
                assert_call(guest, "answer", U32(size), U32(size));
            }
        },
    );
    reject(
        r##"
io const invalid = func (count: U32): U32 => return do:
  let rows: Array U32 = #[1, 2, 3]
  let alias = rows
  let next = @storage.reserve rows count
  return alias.length + next.length
"##,
        "aliased_update",
    );
}

#[test]
fn fixed_application_literals_remain_independent() {
    run(
        r##"const slot_0: Array U32 = #[0]
const slot_1: Array U32 = #[1]
const slot_2: Array U32 = #[2]
const slot_3: Array U32 = #[3]
const slot_4: Array U32 = #[4]
const slot_5: Array U32 = #[5]
const slot_6: Array U32 = #[6]
const slot_7: Array U32 = #[7]
const slot_8: Array U32 = #[8]
const slot_9: Array U32 = #[9]
const slot_10: Array U32 = #[10]
const slot_11: Array U32 = #[11]
io const answer = func (extra: U32): Array U32 => return do:
  let local = @storage.copy slot_0
  for i in 0 .. extra:
    local := @storage.push self i
  return #[local.length - 1 + slot_1[0] + slot_2[0] + slot_3[0] + slot_4[0] + slot_5[0] + slot_6[0] + slot_7[0] + slot_8[0] + slot_9[0] + slot_10[0] + slot_11[0]]
"##,
        |guest| {
            assert_call(guest, "answer", U32(1), words([67]));
            assert_call(guest, "answer", U32(2), words([68]));
        },
    );
}
