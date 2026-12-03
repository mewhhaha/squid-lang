use super::helpers::{floats, guest};
use squid_cli::test_harness::{AbiValue::F32, compile_expected_failure};

#[test]
fn generated_scratch_appends_into_owned_destination() {
    let mut guest = guest(
        r###"const write = func (destination: own Array F32) -> (input: F32): Array F32 => return do:
  let seed = @array.fill 3 input
  for index in 0 .. 3:
    destination := @storage.push self (input + U32.to_f32 index)
  let generated = @array.generate 3 (func (index: U32) => return (seed.at index) * 2.0 + U32.to_f32 index)
  for value in generated:
    destination := @storage.push self value
  return destination
io const answer = func (input: F32) => return do:
  let destination: Array F32 = #[]
  destination := write self input
  destination := write self (input + 10.0)
  return destination
"###,
    );
    for input in [0.0, 3.0, 100.0] {
        let expected = floats(
            [input, input + 10.0]
                .into_iter()
                .flat_map(|x| [x, x + 1.0, x + 2.0, x * 2.0, x * 2.0 + 1.0, x * 2.0 + 2.0]),
        );
        assert_eq!(guest.call("answer", F32(input)).unwrap(), expected);
    }
}

#[test]
fn generated_scratch_rejects_mutation_of_captures_or_module_global() {
    let rejected = compile_expected_failure(
        r###"const write = func (destination: own Array F32) -> (input: F32): Array F32 => return do:
  let _ = @array.generate 3 (func (index: U32) => return do:
    destination := @storage.push self (input + U32.to_f32 index)
    return input)
  return destination
io const answer = func (input: F32) => return write #[] input
"###,
        "aliased_update",
    );
    assert_eq!(rejected.diagnostics[0].code, "aliased_update");
    rejected.assert_no_memory_leak();
    let rejected = compile_expected_failure(
        r###"const pool: Array U32 = #[0]
io const answer = func (input: U32) => return do:
  let _ = @storage.push pool input
  return pool[0]
"###,
        "aliased_update",
    );

    assert_eq!(rejected.diagnostics[0].code, "aliased_update");
    rejected.assert_no_memory_leak();
}
