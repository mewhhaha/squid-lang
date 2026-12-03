use super::helpers::*;
use std::sync::{Arc, Mutex};
#[test]
fn bulk_scalar_loops_preserve_ranges_aliases_bits_and_prefix_traps() {
    let mut guest = overlay_guest(
        r####"const copy = func (dst: own Array U32) -> (src: Array U32) -> (first: U32) -> (end: U32): Array U32 => return do:
  if first < end and end <= dst.length and end <= src.length:
    for index in first .. end:
      dst[index] := src[index]
  return dst
const fill = func (dst: own Array U32) -> (first: U32) -> (end: U32): Array U32 => return do:
  if first < end and end <= dst.length:
    for index in first .. end:
      dst[index] := 305419896
  return dst
const zero = func (dst: own Array U32) -> (end: U32): Array U32 => return do:
  if end <= dst.length:
    for index in 0 .. end:
      dst[index] := 0
  return dst
const fcopy = func (dst: own Array F32) -> (src: Array F32) -> (end: U32): Array F32 => return do:
  if end <= dst.length and end <= src.length:
    for index in 0 .. end:
      dst[index] := src[index]
  return dst
const ffill = func (dst: own Array F32) -> (end: U32): Array F32 => return do:
  if end <= dst.length:
    for index in 0 .. end:
      dst[index] := 1.5
  return dst
io const copied = func (bounds: Array U32): Array U32 => return do:
  let dst: Array U32 = @array.fill 48 9
  let src: Array U32 = @array.generate 48 (func index => return @u32.add index 100)
  return copy dst src (bounds.at 0) (bounds.at 1)
io const filled = func (bounds: Array U32): Array U32 => return do:
  let dst: Array U32 = @array.fill 48 9
  return fill dst (bounds.at 0) (bounds.at 1)
io const zeroed = func (end: U32): Array U32 => return do:
  let dst: Array U32 = @array.fill 48 9
  return zero dst end
io const alias = func (end: U32): Array U32 => return do:
  let rows: Array U32 = @array.generate 48 (func index => return index)
  return copy rows rows.copy 0 end
io const floating = func (end: U32): Array F32 => return do:
  let dst: Array F32 = @array.fill 48 9.0
  let (negative_zero, nan, _, _) = @simd.u32x4.from_bits (0x80000000, 0x7fc01234, 0, 0)
  let src: Array F32 = @array.generate 48 (func index => return if @u32.eq index 0 then negative_zero else if @u32.eq index 1 then nan else 1.25)
  return fcopy dst src end
io const float_fill = func (end: U32): Array F32 => return do:
  let dst: Array F32 = @array.fill 48 9.0
  return ffill dst end
io const bool_fill = func (end: U32): Bool => return do:
  let dst: Array Bool = @array.fill 48 false
  if end <= dst.length:
    for index in 0 .. end:
      dst[index] := true
  return dst[0] and dst[47]
io const shifted = func (end: U32): Array U32 => return do:
  let rows: Array U32 = @array.generate 48 (func index => return index)
  if end <= rows.length:
    for index in 1 .. end:
      rows[index] := rows[index - 1]
  return rows
const short: Array U32 = @array.fill 24 7
const long: Array U32 = @array.fill 48 7
const push_range = func (emit: U32 -> U32 ! {Foreign}) -> (src: Array U32) -> (end: U32): Unit ! {Foreign} => return do:
  for index in 0 .. end:
    use _ <- emit (src.at index)
  return ()
io const trap_source = func (emit: U32 -> U32 ! {Foreign}): Unit ! {Foreign} => return push_range emit short 48
io const trap_target = func (emit: U32 -> U32 ! {Foreign}): Unit ! {Foreign} => return push_range emit long 64
io const ordered_trap = func (emit: U32 -> U32 ! {Foreign}): Array U32 ! {Foreign} => return do:
  let dst: Array U32 = @array.fill 48 9
  for index in 0 .. 49:
    dst := dst.replace index (if @u32.eq index 48 then @u32.div 1 0 else index)
    use _ <- emit 1
  return dst
const fill_then_read = func (rows: own Array U32) -> (first: U32) -> (end: U32) -> (read_index: U32): U32 => return do:
  if first < end and end <= rows.length:
    for index in first .. end:
      rows[index] := 7
  let selected = rows.at read_index
  return @u32.add selected (rows.at 0)
io const reads_after_fill = func (bounds: Array U32): U32 => return do:
  let rows: Array U32 = @array.fill 48 9
  return fill_then_read rows (bounds.at 0) (bounds.at 1) (bounds.at 2)
const conditional_read = func (rows: Array U32) -> (flag: U32) -> (first: U32) -> (second: U32): U32 => return do:
  let selected = 0
  if @u32.lt 0 flag:
    selected := rows.at first
  return @u32.add selected (rows.at second)
io const conditional_reads = func (inputs: Array U32): U32 => return do:
  let rows: Array U32 = @array.generate 48 (func index => return @u32.add index 100)
  return conditional_read rows (inputs.at 0) (inputs.at 1) (inputs.at 2)
const loop_read = func (rows: Array U32) -> (first: U32) -> (end: U32) -> (read_index: U32): U32 => return do:
  let selected = 0
  if first < end and end <= rows.length:
    for index in first .. end:
      selected := @u32.add selected rows[index]
  return @u32.add selected (rows.at read_index)
io const reads_after_loop = func (bounds: Array U32): U32 => return do:
  let rows: Array U32 = @array.generate 48 (func index => return @u32.add index 100)
  return loop_read rows (bounds.at 0) (bounds.at 1) (bounds.at 2)
"####,
        &Default::default(),
        30,
    );
    for (first, end) in [
        (0, 0),
        (48, 0),
        (u32::MAX, 0),
        (0, 1),
        (2, 17),
        (2, 18),
        (0, 48),
        (7, 48),
    ] {
        let range = first..end;
        assert_eq!(
            call(&mut guest, "copied", array([first, end])),
            array((0..48).map(|i| if range.contains(&i) { i + 100 } else { 9 }))
        );
        assert_eq!(
            call(&mut guest, "filled", array([first, end])),
            array((0..48).map(|i| if range.contains(&i) { 0x12345678 } else { 9 }))
        );
    }
    assert_eq!(call(&mut guest, "zeroed", U32(48)), array([0; 48]));
    assert_eq!(call(&mut guest, "alias", U32(48)), array(0..48));
    let floats = floats(call(&mut guest, "floating", U32(48)));
    assert_eq!(floats[0].to_bits(), (-0.0_f32).to_bits());
    assert_eq!(floats[1].to_bits(), 0x7fc01234);
    assert_eq!(floats[2..], [1.25; 46]);
    assert_eq!(
        call(&mut guest, "float_fill", U32(48)),
        float_array([1.5; 48])
    );
    assert_eq!(call(&mut guest, "bool_fill", U32(48)), Bool(true));
    assert_eq!(call(&mut guest, "shifted", U32(48)), array([0; 48]));
    for (name, count) in [
        ("trap_source", 24),
        ("trap_target", 48),
        ("ordered_trap", 48),
    ] {
        let emitted = Arc::new(Mutex::new(Vec::new()));
        let captured = Arc::clone(&emitted);
        callback_trap(guest.call_with_callback(name, move |value| {
            captured.lock().unwrap().push(as_word(value.clone()));
            Ok(value)
        }));
        let emitted = emitted.lock().unwrap();
        assert_eq!(emitted.len(), count, "{name}");
        if name != "ordered_trap" {
            assert_eq!(*emitted, vec![7; count], "{name}");
        }
    }
    for (first, end, read_index, expected) in [
        (0, 48, 47, 14),
        (0, 0, 47, 18),
        (2, 3, 2, 16),
        (48, 0, 47, 18),
    ] {
        assert_eq!(
            call(
                &mut guest,
                "reads_after_fill",
                array([first, end, read_index])
            ),
            U32(expected)
        );
    }
    assert_eq!(
        call(&mut guest, "conditional_reads", array([0, u32::MAX, 3])),
        U32(103)
    );
    assert_eq!(
        call(&mut guest, "conditional_reads", array([1, 2, 3])),
        U32(205)
    );
    guest.call_expect_trap("conditional_reads", array([1, u32::MAX, 3]));
    for (first, end, expected) in [
        (49, 49, 103),
        (u32::MAX, u32::MAX, 103),
        (u32::MAX, 0, 103),
        (0, 1, 203),
        (0, 48, 6031),
    ] {
        assert_eq!(
            call(&mut guest, "reads_after_loop", array([first, end, 3])),
            U32(expected)
        );
    }
}
