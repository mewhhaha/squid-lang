use super::helpers::*;

#[test]
fn closed_generic_layout_witnesses_survive_mixed_caller_contexts() {
    let mut guest = guest(&session(
        r#"type Box a is data = $Box {value: a}
type Pair [a, b] is data = $Pair (a, b)
type Envelope a is data = $Envelope {box: Maybe (Box a), pair: Maybe (Pair [U32, a])}
const Box.item = func ($Box {value}) => return value
const read = func (pool: Array (Envelope a)) => return pool.at 0
const unbox = func fallback -> maybe => return case maybe of
  $Just box => box.item
  $Nothing => fallback
const pair_or = func fallback -> maybe => return case maybe of
  $Just value => value
  $Nothing => fallback
const read_first = func (fallback: F32) -> (pool: Array (Envelope F32)): (F32, U32, F32) => return do:
  let first = read pool
  let box_val = unbox fallback first.box
  let $Pair (id, amount) = pair_or ($Pair (0, 0.0)) first.pair
  return (box_val, id, amount)
io const answer = func (input: F32) => return do:
  let floats: Array (Envelope F32) = #[$Envelope {box: $Just ($Box {value: input}), pair: $Just ($Pair (7, input + 1.0))}]
  let integers: Array (Envelope U32) = #[$Envelope {box: $Just ($Box {value: 13}), pair: $Nothing}]
  let (first_box, first_id, first_amount) = read_first (-1.0) floats
  let second = read integers
  floats[0] := $Envelope {box: $Nothing, pair: $Just ($Pair (8, input + 10.0))}
  let (third_box, third_id, third_amount) = read_first (-5.0) floats
  return #[first_box, U32.to_f32 (unbox 0 second.box), third_box,
    U32.to_f32 first_id, first_amount, U32.to_f32 third_id, third_amount]
"#,
        &BuildOptions::default(),
    ));
    for input in [-0.0, 1.25, -10.5, 99.0] {
        let expected = [input, 13.0, -5.0, 7.0, input + 1.0, 8.0, input + 10.0];
        assert_eq!(
            float_bits(call(&mut guest, "answer", F32(input))),
            expected.map(f32::to_bits)
        );
    }
}
