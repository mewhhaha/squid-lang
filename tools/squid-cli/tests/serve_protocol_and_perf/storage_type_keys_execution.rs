use super::helpers::build;
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{
    AbiValue::{U32, Unit},
    GuestInstance,
};

fn check(source: &str) {
    let built = build(
        source,
        &BuildOptions {
            prelude: None,
            ..BuildOptions::default()
        },
    );
    assert_eq!(
        GuestInstance::new(built.wasm())
            .unwrap()
            .call("answer", Unit)
            .unwrap(),
        U32(42)
    );
}

#[test]
fn wide_policy_uses_owned_selected_type_keys() {
    let fields = (0..166)
        .map(|i| format!("f{i}: Array U32"))
        .collect::<Vec<_>>()
        .join(",");
    let parameters = (0..13)
        .map(|i| format!("callback_{i}"))
        .collect::<Vec<_>>()
        .join(" -> ");
    let callbacks = ["inspect"; 13].join(" ");
    check(&format!(
        r###"type Wide = {{{fields}}}
const inspect = func (value: Wide): U32 ! {{}} => return 0
const policy = func {parameters} -> (value: U32): U32 => return @u32.add value 1
io const answer = func () => return do:
  let kept: Array U32 = #[41]
  return policy {callbacks} kept[0]
"###
    ));
}

#[test]
fn captured_types_use_owned_selected_type_keys() {
    check(
        r###"const capture = func value => return func (ignored: Unit) => return value
const invoke = func callback => return callback ()
io const answer = func () => return do:
  let kept: Array U32 = #[0]
  let whole = invoke (capture 40)
  let fraction = invoke (capture 1.25)
  return @u32.add (@u32.add whole (@f32.to_u32 fraction)) (@storage.length kept)
"###,
    );
}
