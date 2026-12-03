use super::helpers::*;

fn source_for(scalar: &str, computed: &str, update: &str, length: &str) -> String {
    r####"const calculate = func (counter: own Array U32) -> (input: ${scalar}): (Array U32, ${scalar}) => return do:
  counter := @storage.push self 1
  return (counter, ${computed})
const consume = func (destination: own Array ${scalar}) -> (read: Unit -> ${scalar} ! {|e}): Array ${scalar} => return do:
  let total = read ()
${updates}  destination := @storage.push self total
  return destination
const exercise = func (value: ${scalar}) -> (destination: own Array ${scalar}): Array ${scalar} => return do:
  for index in 0 .. 3:
    destination := consume self (func () => return value)
  return destination
io const answer = func (input: ${scalar}) => return do:
  let counter: Array U32 = #[]
  let destination: Array ${scalar} = #[]
  let (counter, computed) = calculate counter input
  destination := exercise computed self
  return #[${length}, destination.at 0, destination.at 1, destination.at 2]
"####
        .replace("${scalar}", scalar)
        .replace("${computed}", computed)
        .replace("${updates}", &update.repeat(2000))
        .replace("${length}", length)
}

#[test]
fn reusable_helpers_retain_captured_words() {
    let source = source_for(
        "U32",
        "@u32.add input 7",
        "  total := @u32.add total 1\n",
        "@storage.length counter",
    );
    let mut guest = session(&source, &BuildOptions::default());
    for input in [0u32, 9, 100, u32::MAX] {
        let expected = input.wrapping_add(2007);
        check(
            &mut guest,
            "answer",
            input,
            words([1, expected, expected, expected]),
        );
    }
}

#[test]
fn reusable_helpers_retain_captured_floats() {
    let source = source_for(
        "F32",
        "input",
        "  total := @f32.neg total\n",
        "@u32.to_f32 (@storage.length counter)",
    );
    let mut guest = session(&source, &BuildOptions::default());
    for input in [-0.0f32, 1.25, -5.5, f32::INFINITY, f32::NAN] {
        check_floats(&mut guest, "answer", input, [1.0, input, input, input]);
    }
}
