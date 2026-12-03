use super::helpers::*;

#[test]
fn active_arms_lists_static_values_and_snapshots() {
    let mut guest = overlay_guest(
        r####"type Choice is data = $Empty | $One U32 | $Pair {x: U32, y: U32}
const make = func (i: U32) : Choice => return if i % 3 == 0 then $Empty else if i % 3 == 1 then $One i else $Pair {x: i, y: i + 10}
const read = func (v: Choice) : U32 => return case v of
  $Empty => 0
  $One n => n
  $Pair (x, y) => x + y
io const mixed = func (count: U32) => return do:
  let values = @array.generate count make
  let sum = 0
  for value in values:
    sum := self + read value
  break sum
io const saved = func (index: U32) => return do:
  let values = @array.generate 513 make
  let old = values.copy
  if index < values.length and index < old.length:
    values[index] := $Pair {x: 100, y: 200}
    break read old[index] + read values[index]
  break 0
io const static_values = func (index: U32) => return do:
  let values = #[$Empty, $One 7, $Pair {x: 2, y: 3}]
  if index < values.length:
    break read values[index]
  break 0
io const conversions = func (index: U32) => return do:
  let values = @array.generate 700 make
  let middle = @array.slice values 17 600
  let copied = @array.slice middle 63 513
  if index < copied.length:
    break read copied[index]
  break 0
io const callback = func (index: U32) => return do:
  let values = @array.generate 513 make
  if index < values.length:
    let selected = values[index]
    let callbacks = #[func (ignored: U32) => return read selected]
    break callbacks[0] 0
  break 0
type Nested is data = $Wrapped Choice | $Scalar U32
type FloatChoice is data = $NoFloat | $Float F32
io const absent_escape = func (count: U32) => return do:
  let values = @array.generate count (func (i: U32) : Choice => return $Empty)
  let saved = values
  let copy = @array.generate count (func i => return if i < saved.length then saved[i] else $Empty)
  break copy.length
io const anonymous = func (seed: U32) => return do:
  let values = @array.generate 2000 (func (i: U32) : Choice => return if i % 2 == 0 then $One seed else $Empty)
  let sum = 0
  for value in values:
    sum := self + read value
  break sum
io const nested = func (count: U32) => return do:
  let values = @array.generate count (func (i: U32) : Nested => return if i % 2 == 0 then $Wrapped (if i % 4 == 0 then $Empty else $One i) else $Scalar i)
  let sum = 0
  for value in values:
    sum := self + case value of
      $Wrapped ($Empty) => 0
      $Wrapped ($One n) => n
      $Wrapped ($Pair (x, y)) => x + y
      $Scalar n => n
  break sum
io const floating = func (seed: F32) => return do:
  let values = @array.generate 3 (func (i: U32) : FloatChoice => return if i == 1 then $NoFloat else $Float seed)
  let result = @array.fill 3 1.0
  for i in 0..3:
    if i < result.length and i < values.length:
      result[i] := case values[i] of
        $NoFloat => 0.0
        $Float n => n
  break result
"####,
        &Default::default(),
        30,
    );
    let read = |i| match i % 3 {
        0 => 0,
        1 => i,
        _ => i * 2 + 10,
    };
    for count in [0, 1, 2, 3, 80, 81, 82, 243, 244, 245, 513, 2000] {
        assert_eq!(word(&mut guest, "mixed", count), (0..count).map(read).sum());
    }
    for i in [0, 1, 2, 80, 81, 82, 243, 244, 245, 512] {
        assert_eq!(word(&mut guest, "saved", i), read(i) + 300);
        assert_eq!(word(&mut guest, "conversions", i), read(i + 80));
        assert_eq!(word(&mut guest, "callback", i), read(i));
    }
    for seed in [0, 1, 73] {
        assert_eq!(word(&mut guest, "anonymous", seed), seed * 1000);
    }
    assert_eq!(word(&mut guest, "absent_escape", 2000), 2000);
    for count in [0, 1, 2, 3, 32, 513] {
        assert_eq!(
            word(&mut guest, "nested", count),
            (0..count).filter(|i| i % 4 != 0).sum()
        );
    }
    for seed in [-0.0, 0.0, 1.5, f32::INFINITY, f32::NEG_INFINITY, f32::NAN] {
        let actual = floats(call(&mut guest, "floating", F32(seed)));
        assert_eq!(
            actual.iter().map(|x| x.to_bits()).collect::<Vec<_>>(),
            [seed, 0.0, seed].map(f32::to_bits)
        );
    }
    for (i, expected) in [(0, 0), (1, 7), (2, 5)] {
        assert_eq!(word(&mut guest, "static_values", i), expected);
    }
}
