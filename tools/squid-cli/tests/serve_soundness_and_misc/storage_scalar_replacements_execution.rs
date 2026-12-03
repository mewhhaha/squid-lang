use super::helpers::*;

#[test]
fn scalar_replacements_preserve_aliases_bits_and_trap_order() {
    let mut guest = overlay_guest(
        r####"io const copied = func (input: U32): Array U32 => return do:
  let rows: Array U32 = #[input, 7, 9]
  for index in 1 .. 3:
    rows[index] := rows[index - 1]
  rows[1] := @u32.add self 5
  return rows
io const self_value = func (input: U32): U32 => return do:
  let rows: Array U32 = #[@u32.add input 9]
  rows[0] := @u32.add self 5
  return rows[0]
io const floats = func (input: F32): Array F32 => return do:
  let (negative_zero, nan, _, _) = @simd.u32x4.from_bits (0x80000000, 0x7fc01234, 0, 0)
  let rows: Array F32 = #[input, 0.0, 0.0, negative_zero, nan]
  rows[1] := rows[3]
  rows[2] := rows[4]
  return rows
io const booleans = func (input: Bool): Bool => return do:
  let rows: Array Bool = #[input, false, true]
  rows[1] := rows[2]
  rows[1] := self and true
  if rows[0]:
    if rows[1]:
      return false
    return true
  return rows[1]
const target: Array U32 = #[9]
io const rhs_trap = func (denominator: U32): U32 => return do:
  let local = @storage.copy target
  let value = @u32.div 42 denominator
  if 0 < local.length:
    local[0] := value
  return local.at 0
io const read = func (): U32 => return target.at 0
io const destination_first = func (index: U32): U32 => return do:
  let rows = @storage.copy target
  if index >= rows.length:
    @panic "out of bounds"
  rows[index] := @u32.div 42 (@u32.sub index 1)
  return rows.at 0
"####,
        &Default::default(),
        30,
    );
    for input in [0, 7, u32::MAX] {
        assert_eq!(
            call(&mut guest, "copied", U32(input)),
            array([input, input.wrapping_add(5), input])
        );
        assert_eq!(
            word(&mut guest, "self_value", input),
            input.wrapping_add(14)
        );
    }
    let floats = floats(call(&mut guest, "floats", F32(1.25)));
    assert_eq!(floats[0], 1.25);
    assert_eq!(floats[1].to_bits(), (-0.0_f32).to_bits());
    assert_eq!(floats[2].to_bits(), 0x7fc01234);
    assert_eq!(call(&mut guest, "booleans", Bool(true)), Bool(false));
    assert_eq!(call(&mut guest, "booleans", Bool(false)), Bool(true));
    guest.call_expect_trap("rhs_trap", U32(0));
    assert_eq!(call(&mut guest, "read", Unit), U32(9));
    let trap = guest.call_expect_trap("destination_first", U32(1));
    assert!(trap.message.contains("unreachable"), "{trap:?}");
    assert_eq!(call(&mut guest, "read", Unit), U32(9));
    assert_eq!(word(&mut guest, "rhs_trap", 2), 21);
    assert_eq!(call(&mut guest, "read", Unit), U32(9));
}
