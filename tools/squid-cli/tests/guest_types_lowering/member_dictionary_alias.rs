use super::helpers::{no_prelude, run_with};
use squid_cli::test_harness::AbiValue::{U32, Unit};
use std::sync::{
    Arc,
    atomic::{AtomicU32, Ordering::Relaxed},
};

#[test]
fn operation_aliases_execute_only_on_invocation() {
    run_with(
        r##"effect Read: Unit -> U32
const alias = Read
io const answer = func (host: Unit -> U32 ! {Foreign}) => return do:
  let provider = @effect.provider Read host
  break do provider:
    break @u32.add (alias ()) (alias ())
"##,
        &no_prelude(),
        |guest| {
            let calls = Arc::new(AtomicU32::new(0));
            let counter = calls.clone();
            let result = guest
                .call_with_callback("answer", move |arg| {
                    assert_eq!(arg, Unit);
                    Ok(U32(counter.fetch_add(1, Relaxed) + 1))
                })
                .unwrap();
            assert_eq!(result, U32(3));
            assert_eq!(calls.load(Relaxed), 2);
        },
    );
}
