use super::helpers::*;

#[test]
fn stack_expressions_preserve_repeated_reads_writes_and_f32() {
    let mut guest = session(
        r####"io const ordered = func (input: U32): Array U32 => return do:
  let marker: Array U32 = #[input]
  let before = marker[0]
  let reused = @u32.sub input 7
  marker[0] := @u32.add self 5
  let after = marker[0]
  let mixed = @u32.sub (@u32.mul reused 3) (@u32.bit_xor after 12345)
  let chosen = if @u32.eq input 0 then reused else mixed
  let current = input
  let saved = @u32.add current 9
  current := @u32.add self 1
  return #[before, after, reused, @u32.add reused mixed, chosen, saved, current]
io const floating = func (input: F32): F32 => return do:
  let marker: Array U32 = #[0]
  marker[0] := 1
  let value = @f32.mul input 1.0
  return @f32.div value 1.0
"####,
        &without_prelude(),
    );
    for input in [0u32, 1, 17, u32::MAX, 0] {
        let reused = input.wrapping_sub(7);
        let after = input.wrapping_add(5);
        let mixed = reused.wrapping_mul(3).wrapping_sub(after ^ 12345);
        let chosen = if input == 0 { reused } else { mixed };
        check(
            &mut guest,
            "ordered",
            input,
            words([
                input,
                after,
                reused,
                reused.wrapping_add(mixed),
                chosen,
                input.wrapping_add(9),
                input.wrapping_add(1),
            ]),
        );
    }
    for input in [
        -0.0f32,
        0.0,
        1.25,
        -7.5,
        f32::NAN,
        f32::INFINITY,
        f32::NEG_INFINITY,
    ] {
        let AbiValue::F32(actual) = call(&mut guest, "floating", input) else {
            panic!("expected F32")
        };
        assert_float(actual, input, "floating");
    }
}
