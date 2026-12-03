use super::helpers::*;
use squid_cli::test_harness::BuildOptions;
use std::sync::{Arc, Mutex};

#[test]
fn large_owned_emission_preserves_foreign_packets_and_order() {
    const CALLS: u32 = 51;
    const ROWS: usize = 20;
    const FIELDS: usize = 100;
    let record = format!(
        "{{{}}}",
        (0..FIELDS)
            .map(|i| format!("f{i}: input"))
            .collect::<Vec<_>>()
            .join(", ")
    );
    let rows = vec![record; ROWS].join(",\n    ");
    let mut source = format!(
        r#"
const relay = func (host: Array U32 -> Array U32 ! {{Foreign}}) -> (input: U32) => return do:
  let values = #[{rows}]
  use reply <- host #[values[0].f0, values[{}].f{}]
  return @u32.add (reply.at 0) (reply.at 1)
io const answer = func (host: Array U32 -> Array U32 ! {{Foreign}}): U32 ! {{Foreign}} => return do:
  let marker: Array U32 = #[0]
  let total: U32 = 0
"#,
        ROWS - 1,
        FIELDS - 1
    );
    for i in 0..CALLS {
        source.push_str(&format!(
            "  use reply_{i} <- relay host {i}\n  total := @u32.add total reply_{i}\n"
        ));
    }
    source.push_str("  return @u32.add total marker[0]\n");
    let mut guest = overlay_guest(
        &source,
        &BuildOptions {
            inference_budget: Some(20_000_000),
            ..Default::default()
        },
        30,
    );
    let observed = Arc::new(Mutex::new(Vec::new()));
    let captured = Arc::clone(&observed);
    let actual = guest
        .call_with_callback("answer", move |packet| {
            let AbiValue::Array(values) = packet else {
                panic!("expected word array")
            };
            let first = as_word(values[0].clone());
            let second = as_word(values[1].clone());
            captured.lock().unwrap().push(first);
            Ok(array([first, second]))
        })
        .unwrap();
    assert_eq!(actual, U32(CALLS * (CALLS - 1)));
    assert_eq!(*observed.lock().unwrap(), (0..CALLS).collect::<Vec<_>>());
}
