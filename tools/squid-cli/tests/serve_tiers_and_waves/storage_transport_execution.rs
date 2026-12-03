use super::helpers::{call, guest, lanes, no_prelude};
use squid_cli::project_client::ProjectClient;
use squid_cli::test_harness::{AbiValue, TempProject, squidc_bin};
use std::time::Duration;

#[test]
fn scoped_transport_preserves_nested_swaps_and_float_bits() {
    let project = TempProject::new().unwrap();
    let entry = project
        .write(
            "main.sq",
            r###"io const transport = func (input: U32): Array U32 => return do:
  let rows: Array U32 = #[input]
  let first = input
  let second = @u32.add input 10
  for index in 0 .. 4:
    let prior = first
    first := second
    second := prior
    if @u32.eq index 1:
      continue
    for inner in 0 .. 2:
      rows[0] := @u32.add self first
      if @u32.eq inner 0:
        break
  return #[rows[0], first, second, @u32.add 19 (@u32.add first second)]
io const typed = func (input: F32): F32 => return do:
  let marker: Array U32 = #[0]
  let first = input
  let second = -0.0
  for index in 0 .. 2:
    let prior = first
    first := second
    second := prior
  marker[0] := 1
  return first
"###,
        )
        .unwrap();
    let mut client =
        ProjectClient::open_with_timeout(squidc_bin(), entry, no_prelude(), Duration::from_secs(5))
            .unwrap();
    let mut guest = guest(&client.build().unwrap());
    for input in [0u32, 1, 17, u32::MAX, 0] {
        assert_eq!(
            lanes(&mut guest, "transport", input),
            [
                input.wrapping_mul(4).wrapping_add(20),
                input,
                input.wrapping_add(10),
                input.wrapping_mul(2).wrapping_add(29),
            ]
        );
    }
    for input in [-0.0f32, 0.0, 1.25, -7.5, -0.0] {
        let AbiValue::F32(actual) = call(&mut guest, "typed", input) else {
            panic!("expected F32")
        };
        assert_eq!(actual.to_bits(), input.to_bits());
    }
}
