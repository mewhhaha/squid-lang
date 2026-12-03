use std::sync::{Arc, Mutex};
use std::time::Duration;

use super::helpers::as_words;
use squid_cli::project_client::{BuildOptions, ProjectClient};
use squid_cli::test_harness::{
    AbiValue::{F32, U32},
    GuestInstance, TempProject, squidc_bin,
};

fn source(bump: u32) -> String {
    let fields = (0..64)
        .map(|i| format!("f{i}: U32"))
        .collect::<Vec<_>>()
        .join(", ");
    let values = (0..64)
        .map(|i| format!("f{i}: {i}"))
        .collect::<Vec<_>>()
        .join(", ");
    r###"type Box a is data = $Box {fixed: {FIELD_TYPES}, value: a}
const fixed = {FIELD_VALUES}
const record = func (fixed: {FIELD_TYPES}) -> payload => return {fixed, payload}
const boxed = func fixed -> value => return $Box {value, fixed}
const visit = func callback -> value => return callback value
io const integers = func (input: U32) => return do:
  let marker: Array U32 = #[input]
  let plain = record fixed marker[0]
  let nominal = boxed plain.fixed (@u32.add plain.payload BUMP)
  let result = visit (func (value: U32) => return @u32.add value nominal.fixed.f63) nominal.value
  return #[plain.fixed.f0, plain.fixed.f31, nominal.fixed.f63, plain.payload, nominal.value, result]
io const floating = func (input: F32) => return do:
  let plain = record fixed input
  let nominal = boxed plain.fixed (@f32.add plain.payload 1.5)
  return #[plain.payload, nominal.value, @u32.to_f32 nominal.fixed.f63, visit (func value => return value) plain.payload]
io const host = func (callback: U32 -> U32 ! {Foreign}): U32 ! {Foreign} => return do:
  let plain = record fixed 7
  let nominal = boxed plain.fixed plain.payload
  return visit callback nominal.value
"###
        .replace("FIELD_TYPES", &fields)
        .replace("FIELD_VALUES", &values)
        .replace("BUMP", &bump.to_string())
}

#[test]
fn generic_substitution_preserves_fixed_structure_and_effects() {
    let project = TempProject::new().unwrap();
    let options = BuildOptions {
        prelude: None,
        ..BuildOptions::default()
    };
    let mut client = ProjectClient::open_with_timeout(
        squidc_bin(),
        project.path().join("main.sq"),
        options,
        Duration::from_secs(5),
    )
    .unwrap();
    let mut original = None;
    for bump in [1, 9, 1] {
        client.update("main.sq", source(bump));
        let built = client.build().unwrap();
        if bump == 1 {
            match &original {
                None => original = Some(built.wasm().to_vec()),
                Some(original) => assert_eq!(built.wasm(), original),
            }
        }
        let mut guest = GuestInstance::new(built.wasm()).unwrap();
        for input in [0u32, 1, 41, 0xfffffffd, 3, 0] {
            assert_eq!(
                as_words(guest.call("integers", U32(input)).unwrap()),
                [
                    0,
                    31,
                    63,
                    input,
                    input.wrapping_add(bump),
                    input.wrapping_add(bump + 63)
                ]
            );
        }
        for input in [-0.0, 1.25, -10.5, -0.0] {
            assert_eq!(
                as_words(guest.call("floating", F32(input)).unwrap()),
                [input, input + 1.5, 63.0, input].map(f32::to_bits)
            );
        }
        let calls = Arc::new(Mutex::new(Vec::new()));
        for _ in 0..3 {
            let calls = Arc::clone(&calls);
            let result = guest
                .call_with_callback("host", move |arg| {
                    let U32(value) = arg else {
                        panic!("expected U32, got {arg:?}")
                    };
                    calls.lock().unwrap().push(value);
                    Ok(U32(value + 5))
                })
                .unwrap();
            assert_eq!(result, U32(12));
        }
        assert_eq!(*calls.lock().unwrap(), [7; 3]);
    }
}
