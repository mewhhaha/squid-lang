use super::helpers::{Trace, as_u32, build, reclaimed_owners, run};
use squid_cli::test_harness::{AbiValue::U32, GuestInstance, HostImports};
use squid_cli::wasm_abi::GuestError;
use std::sync::{Arc, Mutex};
use wtime_runtime::{Config, Error, ErrorKind, RunOutcome, Value};

const SOURCE: &str = r#"
io run (host: U32 -> U32 ! {Foreign}) : U32 ! {Foreign} => return do:
  let values: Array U32 = #[7, 11]
  use at <- host values[0]
  if at >= values.length:
    return @panic "outside the invocation"
  use result <- host values[at]
  return values[at] + result
"#;

#[test]
fn scalar_invocations_release_scoped_owners_on_return_trap_and_host_error() {
    let wasm = build(SOURCE, &Default::default());
    // Invoke the raw ABI to observe the count that automatic cleanup consumes.
    let calls = Trace::default();
    let trace = calls.clone();
    let response = Arc::new(Mutex::new(1));
    let first = Arc::clone(&response);
    let mut imports = HostImports::default();
    imports.define("squid:host/1", "call_u32_u32", move |_, args| {
        let [Value::Ref(_), Value::I32(value)] = args else {
            panic!("unexpected callback args: {args:?}")
        };
        trace.push(*value as u32);
        let mode = *first.lock().unwrap();
        match (*value, mode) {
            (7, 2) => Ok(vec![Value::I32(2)]),
            (7, _) => Ok(vec![Value::I32(1)]),
            (11, 3) => Err(Error::new(ErrorKind::Host, "callback rejected")),
            (11, _) => Ok(vec![Value::I32(13)]),
            _ => panic!("unexpected callback input {value}"),
        }
    });
    let mut guest = GuestInstance::with_imports(wasm.wasm(), Config::default(), &imports).unwrap();
    assert_eq!(guest.abi().unwrap().version, 8);
    assert_eq!(
        guest.custom_sections("squid:invocation").unwrap(),
        [&[1][..]]
    );
    assert!(
        guest
            .guest
            .module()
            .exports()
            .iter()
            .all(|(name, _, _)| *name != "squid:reset")
    );
    let reference = guest.runtime.store.create_extern_ref(1).unwrap();
    for mode in [1, 2, 3, 1] {
        *response.lock().unwrap() = mode;
        let result = guest.runtime.invoke_raw("run", &[reference]);
        match mode {
            1 => {
                assert!(
                    matches!(result, Ok(RunOutcome::Returned(ref values)) if values.as_slice() == [Value::I32(24)])
                );
                assert_eq!(reclaimed_owners(&mut guest.runtime), 0);
            }
            2 => {
                assert!(
                    matches!(result, Err(GuestError::Runtime(message)) if message.contains("unreachable"))
                );
                assert!(reclaimed_owners(&mut guest.runtime) > 0);
            }
            3 => {
                assert!(
                    matches!(result, Err(GuestError::Runtime(message)) if message.contains("callback rejected"))
                );
                assert!(reclaimed_owners(&mut guest.runtime) > 0);
            }
            _ => unreachable!(),
        }
        let expected: &[u32] = if mode == 2 { &[7] } else { &[7, 11] };
        assert_eq!(calls.take(), expected);
        assert_eq!(reclaimed_owners(&mut guest.runtime), 0);
    }
    guest.runtime.store.release_published(&[reference]);
}

// Synchronous Foreign calls cover cleanup and retry. The in-flight Promise
// state and JS reentrant call guard belonged to the retired JSPI test.
#[test]
fn native_host_runs_cleanup_after_return_trap_and_callback_error() {
    let mut guest = run(SOURCE);
    let calls = Trace::default();
    for mode in [1, 2, 3, 1] {
        let trace = calls.clone();
        let result = guest.call_with_callback("run", move |value| {
            let value = as_u32(value);
            trace.push(value);
            match (value, mode) {
                (7, 2) => Ok(U32(2)),
                (7, _) => Ok(U32(1)),
                (11, 3) => Err(GuestError::Runtime("callback rejected".into())),
                (11, _) => Ok(U32(13)),
                _ => panic!("unexpected callback input {value}"),
            }
        });
        match mode {
            1 => assert_eq!(result.unwrap(), U32(24)),
            2 => assert!(matches!(result, Err(GuestError::Trap { .. }))),
            3 => assert!(
                matches!(result, Err(GuestError::Runtime(message)) if message.contains("callback rejected"))
            ),
            _ => unreachable!(),
        }
        let expected: &[u32] = if mode == 2 { &[7] } else { &[7, 11] };
        assert_eq!(calls.take(), expected);
        assert_eq!(reclaimed_owners(&mut guest.runtime), 0);
    }
}
