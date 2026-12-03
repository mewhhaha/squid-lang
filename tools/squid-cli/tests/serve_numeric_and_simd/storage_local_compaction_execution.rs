use super::helpers::*;
use std::sync::Mutex;

#[test]
fn scoped_temporary_locals_execute_large_ordered_foreign_bodies() {
    let calls = 101;
    let increments = "  total := @u32.add total 1\n".repeat(250);
    let relays: String = (0..calls)
        .map(|i| {
            format!("  use reply_{i} <- relay host {i}\n  total := @u32.add total reply_{i}\n")
        })
        .collect();
    let source = format!(
        r#"const relay = func (host: Array U32 -> Array U32 ! {{Foreign}}) -> (input: U32) => return do:
  let total = input
{increments}  use reply <- host #[total, input]
  return reply.at 0
io const answer = func (host: Array U32 -> Array U32 ! {{Foreign}}): U32 ! {{Foreign}} => return do:
  let marker: Array U32 = #[0]
  let total: U32 = 0
{relays}  return @u32.add total marker[0]
"#
    );
    let mut guest = guest(&session(
        &source,
        &BuildOptions {
            inference_budget: Some(20_000_000),
            ..BuildOptions::default()
        },
    ));
    let observed = std::sync::Arc::new(Mutex::new(Vec::new()));
    let callback_log = observed.clone();
    let actual = guest
        .call_with_callback("answer", move |value| {
            let Array(values) = &value else {
                panic!("expected U32 lanes")
            };
            assert_eq!(values.len(), 2);
            let U32(index) = values[1] else {
                panic!("expected U32 index")
            };
            callback_log.lock().unwrap().push(index);
            Ok(value)
        })
        .unwrap();
    assert_eq!(actual, U32(calls * 250 + calls * (calls - 1) / 2));
    assert_eq!(*observed.lock().unwrap(), (0..calls).collect::<Vec<_>>());
}
