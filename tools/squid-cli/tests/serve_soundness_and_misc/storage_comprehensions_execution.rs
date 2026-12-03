use super::helpers::*;

#[test]
fn owned_comprehensions_preserve_order_and_fixed_payloads() {
    let mut guest = overlay_guest(
        r####"import * as array from "std/array"
const flatten = func (rows: Array {x: F32, y: F32}): Array F32 => return #[value | row <- rows, value <- #[row.x, row.y]]
const checked_keep = func (value: U32): U32 => return @u32.add value (@u32.div 0 (@u32.sub value 2))
const guarded_flatten = func (rows: Array {x: F32, y: F32}): Array F32 => return
  #[@u32.to_f32 (@u32.add (@f32.to_u32 value) (@u32.div 0 (@u32.sub (@f32.to_u32 row.x) 3))) | row <- rows, @f32.to_u32 row.x != 3, value <- #[row.x, row.y]]
type Row is data = $Row {x: F32, count: U32}
io const ordered = func () => return do:
  let input: Array U32 = #[1, 2, 3]
  return #[checked_keep x | x <- input, x != 2]
io const selected = func (limit: U32) => return do:
  let input: Array U32 = #[1, 2, 3, 4]
  return #[@u32.mul x 10 | x <- input, @u32.lt x limit]
io const nested = func () => return do:
  let left: Array U32 = #[1, 2]
  let right: Array U32 = #[3, 4]
  return #[@u32.add (@u32.mul x 10) y | x <- left, y <- right, @u32.lt y 4]
io const closure_guard = func () => return do:
  let input: Array U32 = #[1, 2, 3]
  let selected: Array U32 = #[1, 3]
  return #[x | x <- input, array.any (func wanted => return @u32.eq x wanted and @u32.lt 0 (@array.length selected)) selected]
io const aggregate = func () => return do:
  let input: Array F32 = #[1.25, 2.5]
  let output = #[$Row {x, count: 1} | x <- input]
  return @f32.add (output.at 0).x (output.at 1).x
io const generic = func () => return do:
  let rows: Array {x: F32, y: F32} = #[{x: 1.0, y: 2.0}, {x: 3.0, y: 4.0}]
  return flatten rows
io const generic_ordered = func (count: U32) => return do:
  let rows = array.generate count (func index => return {x: @u32.to_f32 (@u32.add (@u32.mul index 2) 1), y: @u32.to_f32 (@u32.add (@u32.mul index 2) 2)})
  return guarded_flatten rows
"####,
        &Default::default(),
        30,
    );
    for (name, arg, expected) in [
        ("ordered", Unit, array([1, 3])),
        ("selected", U32(0), array([])),
        ("selected", U32(4), array([10, 20, 30])),
        ("nested", Unit, array([13, 23])),
        ("closure_guard", Unit, array([1, 3])),
        ("aggregate", Unit, F32(3.75)),
        ("generic", Unit, float_array([1.0, 2.0, 3.0, 4.0])),
        ("generic_ordered", U32(0), float_array([])),
        ("generic_ordered", U32(3), float_array([1.0, 2.0, 5.0, 6.0])),
    ] {
        assert_eq!(call(&mut guest, name, arg), expected, "{name}");
    }
}

#[test]
#[ignore = "Originally ignored for staging support. The staged comprehension still requires an index proof."]
fn owned_comprehensions_run_during_staging() {
    let mut guest = overlay_guest(
        r####"const table = #run (@array.get (#[@u32.mul x 2 | x <- #[1, 2, 3], @u32.lt x 3]) 1)
io const staged = func () => return do:
  let owner: Array U32 = #[0]
  return @u32.add table owner[0]
"####,
        &Default::default(),
        30,
    );
    assert_eq!(call(&mut guest, "staged", Unit), U32(4));
}
