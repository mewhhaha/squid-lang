use super::helpers::*;

#[test]
fn generic_readers_retain_nominal_payloads_and_captured_instantiations() {
    let source = r####"import * as array from "std/array"
const keeper: Array U32 = #[123]
const implicit_pool: Array U32 = #[5]
const implicit_writer = func (destination: own Array U32): Array U32 => return do:
  destination := @storage.push self (implicit_pool.at (@u32.sub (@storage.length implicit_pool) 1))
  return destination
const explicit_writer = func (destination: own Array U32) -> (pool: Array U32): Array U32 => return do:
  destination := @storage.push self (pool.at (@u32.sub (@storage.length pool) 1))
  return destination
io const global_writer = func (input: U32) => return do:
  let pool = @storage.copy implicit_pool
  pool := @storage.push self (@u32.add input 7)
  let destination: Array U32 = #[input]
  destination := implicit_writer self
  destination := explicit_writer self pool
  return #[destination.at 0, destination.at 1, destination.at 2]
const region_writer = func (destination: own Array U32) -> (input: U32): Array U32 => return do:
  let first: Array U32 = #[input]
  let second: Array U32 = #[@u32.add input 1]
  destination := @storage.push self first[0]
  destination := @storage.push self second[0]
  return destination
io const region_reuse = func (input: U32) => return do:
  let destination: Array U32 = #[input]
  destination := region_writer self input
  destination := do:
    let busy: Array U32 = #[77]
    let next = region_writer self (@u32.add input 10)
    busy := @storage.push self 78
    if busy.at 0 != 77 or busy.at 1 != 78:
      @panic "writer changed a live caller region"
    break region_writer next (@u32.add input 20)
  destination := region_writer self (@u32.add input 30)
  destination := do:
    let busy = do:
      let temporary: Array U32 = #[0]
      let kept: Array U32 = #[77]
      break kept
    let next = region_writer self (@u32.add input 40)
    busy := @storage.push self 78
    if busy.at 0 != 77 or busy.at 1 != 78:
      @panic "writer changed its second scratch region"
    break next
  destination := region_writer self (@u32.add input 50)
  if keeper.at 0 != 123:
    @panic "writer changed a persistent pool"
  return array.generate destination.length (func index => return destination.at index)
type Magnitude is data = $Magnitude F32
const Magnitude.abs = func (value: Magnitude) => return case value of
  $Magnitude number => number.abs + 10.0
const Magnitude.plus = func (value: Magnitude) -> (extra: F32) => return case value of
  $Magnitude number => number + extra
io const primitive_getters = func (input: F32) => return do:
  let rows: Array F32 = #[input]
  let value = rows[0]
  let magnitude = $Magnitude value
  let add = magnitude.plus
  return #[value.abs, abs value, magnitude.abs, add 2.0]
io const nested_readers = func (input: U32) => return do:
  let values: Array U32 = if input == 0 then #[] else if input == 1 then #[1, 99] else #[2]
  let needles: Array U32 = #[1]
  return array.any (func outer => return do:
    if outer == 99:
      @panic "unvisited suffix"
    return array.any (func inner => return inner == outer) needles) values
type Shifted is data = $Shifted {rows: Array U32}
const Shifted.length = func (value: Shifted) => return @u32.add (@storage.length value.rows) 100
const Shifted.at = func (value: Shifted) -> (index: U32) => return @u32.add (value.rows.at index) 200
const add_three = func first -> second -> third => return first + second + third
const compute_three = func (first: U32) -> (second: U32) -> (extra: U32) => return @u32.add first (@u32.add second extra)
io const staged_effect = func (input: U32) => return do:
  let rows: Array U32 = #[]
  let first = compute_three input
  let second = first 1
  let before = rows.length
  rows := @storage.push self (second 0)
  return #[before, rows.length, rows.at 0]
io const partial_integer = func (input: U32) => return do:
  let first = add_three input
  let second = first 2
  return second 3
io const partial_floating = func (input: F32) => return do:
  let first = add_three input
  let second = first 2.25
  return second 3.5
io const getters = func (input: U32) => return do:
  let first: Array U32 = #[input]
  let second: Array U32 = #[10]
  first[0] := @u32.add input 2
  first := @storage.push self 99
  let read = first.at
  let shifted = $Shifted {rows: second}
  return #[first.length, read 0, shifted.length, shifted.at 0]
const encoded_writer = func (destination: own Array U32) -> (input: U32): Array U32 => return do:
  let encode = func (value: U32): Array U32 => return #[value, @u32.add value 1]
  let encoded = encode input
  let scratch: Array U32 = #[]
  scratch := @storage.push self (encoded.at 0)
  for value in encoded:
    destination := @storage.push self value
  destination := @storage.push self (scratch.at 0)
  return destination
io const scratch_writer = func (input: U32) => return do:
  let destination: Array U32 = #[]
  for index in 0 .. 100:
    destination := encoded_writer self (@u32.add (@u32.add input ((keeper.at 0) - 123)) index)
  return #[destination.length, destination.at 0, destination.at 1, destination.at 2, destination.at 297, destination.at 298, destination.at 299]
type LargeState = {LONG_FIELD: Array U32}
const write_large = func (state: own LargeState) -> (amount: U32): LargeState => return do:
  state.LONG_FIELD := do:
    let rows = self
    if 0 < rows.length:
      rows[0] := @u32.add rows[0] amount
    break rows
  return state
const read_large = func (state: LargeState) => return state.LONG_FIELD.at 0
io const large_key = func (input: U32) => return do:
  let rows: Array U32 = #[10]
  let state = {LONG_FIELD: rows}
  state := write_large state input
  let before = read_large state
  state := write_large state 1
  return #[before, read_large state, state.LONG_FIELD.at 0]
type Research rows is data = $Research {rows: rows, add: U32}
type Box value is data = $Box value
const read = func (research: Research (&[U32])): U32 => return @u32.add (research.rows.at 0) research.add
const read_research = func (rows: Array U32) -> (add: U32): U32 => return read ($Research {rows: &rows[0..1], add})
const unwrap = func (box: Box value) => return case box of
  $Box value => value
const present = func (maybe: Maybe value) => return case maybe of
  $Some value => value
  $Nothing => @panic "missing"
const factory = func base => return func extra => return $Box (base + extra)
io const answer = func (input: U32) => return do:
  let first: Array U32 = #[input]
  let second: Array U32 = #[@u32.add input 10]
  let before = read_research first 1
  first[0] := @u32.add input 100
  let after = read_research first 2
  let other = read_research second 3
  return #[before, after, other]
io const integer = func () => return do:
  let rows: Array U32 = #[1]
  let wrap = factory rows[0]
  return unwrap (present ($Some (wrap 2)))
io const floating = func () => return do:
  let rows: Array F32 = #[1.25]
  let wrap = factory rows[0]
  return unwrap (present ($Some (wrap 2.5)))
"####.replace("LONG_FIELD", &"x".repeat(7000));
    let mut guest = overlay_guest(&source, &Default::default(), 30);
    for input in [-100.0_f32, -1.25, -0.0, 0.0, 1.25] {
        let actual = floats(call(&mut guest, "primitive_getters", F32(input)));
        assert_eq!(
            actual.iter().map(|x| x.to_bits()).collect::<Vec<_>>(),
            [input.abs(), input.abs(), input.abs() + 10.0, input + 2.0].map(f32::to_bits)
        );
    }
    for input in [0, 1, 100] {
        for (name, expected) in [
            ("global_writer", vec![input, 5, input + 7]),
            (
                "region_reuse",
                vec![
                    input,
                    input,
                    input + 1,
                    input + 10,
                    input + 11,
                    input + 20,
                    input + 21,
                    input + 30,
                    input + 31,
                    input + 40,
                    input + 41,
                    input + 50,
                    input + 51,
                ],
            ),
            ("answer", vec![input + 1, input + 102, input + 13]),
            ("staged_effect", vec![0, 1, input + 1]),
            ("getters", vec![2, input + 2, 101, 210]),
            ("large_key", vec![input + 10, input + 11, input + 11]),
            (
                "scratch_writer",
                vec![
                    300,
                    input,
                    input + 1,
                    input,
                    input + 99,
                    input + 100,
                    input + 99,
                ],
            ),
        ] {
            assert_eq!(
                call(&mut guest, name, U32(input)),
                array(expected),
                "{name}"
            );
        }
        assert_eq!(
            call(&mut guest, "nested_readers", U32(input)),
            Bool(input == 1)
        );
        assert_eq!(call(&mut guest, "integer", Unit), U32(3));
        assert_eq!(call(&mut guest, "floating", Unit), F32(3.75));
        assert_eq!(word(&mut guest, "partial_integer", input), input + 5);
        assert_eq!(
            call(&mut guest, "partial_floating", F32(input as f32)),
            F32(input as f32 + 5.75)
        );
    }
}
