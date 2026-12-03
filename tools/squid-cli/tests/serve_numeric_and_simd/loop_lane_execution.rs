use super::helpers::*;

#[test]
fn flat_loop_lanes_preserve_zero_iterations_swaps_and_all_exits() {
    let mut guest = guest(&session(
        r#"io const lanes = func (input: U32): Array U32 => return do:
  let marker: Array U32 = #[input]
  let row = {first: input, second: @u32.add input 1, steady: @u32.add input 9}
  for index in 0 .. 4:
    row.first := @u32.add self 1
    if @u32.eq index 1:
      continue
    row.second := @u32.add self 2
    if @u32.eq index 2:
      break
  return #[row.first, row.second, row.steady, marker[0]]
io const changed = func (input: U32): Array U32 => return do:
  let marker: Array U32 = #[input]
  let row = {first: input, second: @u32.add input 1, steady: @u32.add input 9}
  for index in 0 .. 4:
    row.first := @u32.add self 1
    if @u32.eq index 1:
      row.steady := @u32.add self 7
      continue
  return #[row.first, row.second, row.steady, marker[0]]
io const zero = func (input: U32): Array U32 => return do:
  let marker: Array U32 = #[input]
  let row = {first: input, second: @u32.add input 1, steady: @u32.add input 9}
  for index in 0 .. 0:
    row.first := @u32.add self 1
  return #[row.first, row.second, row.steady, marker[0]]
io const swaps = func (input: U32): Array U32 => return do:
  let marker: Array U32 = #[input]
  let row = {first: input, second: @u32.add input 1, steady: @u32.add input 9}
  for index in 0 .. 3:
    row := {first: self.second, second: self.first, steady: self.steady}
    if @u32.eq index 1:
      continue
  return #[row.first, row.second, row.steady, marker[0]]
io const nested = func (input: U32): Array U32 => return do:
  let marker: Array U32 = #[input]
  let row = {first: input, second: @u32.add input 1, steady: @u32.add input 9}
  for index in 0 .. 3:
    for inner in 0 .. 3:
      row.first := @u32.add self 1
      if @u32.eq inner 1:
        break
  return #[row.first, row.second, row.steady, marker[0]]
io const breakchange = func (input: U32): Array U32 => return do:
  let marker: Array U32 = #[input]
  let row = {first: input, second: @u32.add input 1, steady: @u32.add input 9}
  for index in 0 .. 4:
    row.first := @u32.add self 1
    if @u32.eq index 1:
      row.steady := @u32.add self 7
      break
  return #[row.first, row.second, row.steady, marker[0]]
"#,
        &no_prelude(),
    ));
    for input in [0u32, 1, 17, u32::MAX, 0] {
        for (name, offsets) in [
            ("lanes", [3, 5, 9]),
            ("changed", [4, 1, 16]),
            ("zero", [0, 1, 9]),
            ("swaps", [1, 0, 9]),
            ("nested", [6, 1, 9]),
            ("breakchange", [2, 1, 16]),
        ] {
            let expected = offsets.map(|offset| input.wrapping_add(offset));
            assert_eq!(
                call(&mut guest, name, U32(input)),
                words(expected.into_iter().chain([input])),
                "{name} input {input}"
            );
        }
    }
}
