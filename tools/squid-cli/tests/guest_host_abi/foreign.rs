use crate::helpers::{f32s, guest, session_guest, u32s};
use squid_cli::test_harness::{
    AbiValue::{self, *},
    GuestInstance,
};
use squid_cli::wasm_abi::GuestError;
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicUsize, Ordering},
};
#[test]
fn named_captured_higher_order_and_provider_callbacks() {
    let mut guest = guest(
        r#"
effect Advance: U32 -> U32
const invoke = func action => return func value => return action value
const retain = func action => return func value => return invoke action value
io const direct = func (host: U32 -> U32 ! {Foreign}) => return host 41
io const named = func (host: U32 -> U32 ! {Foreign}) => return invoke host 41
io const captured = func (host: U32 -> U32 ! {Foreign}) => return do:
  let callback = retain host
  use next <- callback 41
  break next
io const provided = func (host: U32 -> U32 ! {Foreign}) => return do (@effect.provider Advance host):
  use next <- Advance 41
  break next
io const ignored = func (host: U32 -> U32 ! {Foreign}) => return 42
io const pure = func () => return 7
"#,
    );
    assert_import(&guest, "call_u32_u32");
    assert!(
        !guest
            .guest
            .module()
            .exports()
            .iter()
            .any(|entry| entry.0 == "squid:reset")
    );
    let calls = Arc::new(AtomicUsize::new(0));
    for _ in 0..100 {
        for name in ["direct", "named", "captured", "provided", "ignored"] {
            let count = calls.clone();
            assert_eq!(
                guest
                    .call_with_callback(name, move |value| {
                        count.fetch_add(1, Ordering::Relaxed);
                        assert_eq!(value, U32(41));
                        Ok(U32(42))
                    })
                    .unwrap(),
                U32(42)
            );
        }
    }
    assert_eq!(calls.load(Ordering::Relaxed), 400);
    assert_eq!(guest.call("pure", Unit).unwrap(), U32(7));
    assert!(guest.call("direct", Unit).is_err());
    assert!(
        guest
            .call_with_callback("direct", |_| Ok(F32(42.0)))
            .is_err()
    );
    assert_eq!(
        guest.call_with_callback("direct", increment).unwrap(),
        U32(42)
    );
}
#[test]
fn scalar_callbacks_recover_from_host_errors_invalid_results_and_panics() {
    let mut guest = guest(
        r#"
io const main = func (host: U32 -> U32 ! {Foreign}) => return do:
  use next <- host 41
  if @u32.eq next 0:
    break @panic "host requested panic"
  break next
io const pure = func () => return 7
"#,
    );
    for _ in 0..100 {
        assert_host_error(&mut guest, "main", "host failed");
        assert!(guest.call_with_callback("main", |_| Ok(I32(-1))).is_err());
        let trap = guest.call_with_callback("main", |_| Ok(U32(0)));
        assert!(
            matches!(trap, Err(GuestError::Trap { ref message, .. }) if message.contains("host requested panic")),
            "{trap:?}"
        );
        assert_eq!(guest.call("pure", Unit).unwrap(), U32(7));
        assert_eq!(
            guest.call_with_callback("main", increment).unwrap(),
            U32(42)
        );
    }
}
#[test]
fn foreign_trampolines_preserve_mixed_scalar_signatures() {
    let mut guest = guest(
        r#"
io const floating = func (host: F32 -> F32 ! {Foreign}) => return host 1.25
io const mixed = func (host: U32 -> F32 ! {Foreign}) => return host 41
io const boolean = func (host: Bool -> Bool ! {Foreign}) => return host true
io const unit = func (host: Unit -> Unit ! {Foreign}) => return host ()
"#,
    );
    for _ in 0..100 {
        for (name, input, output) in [
            ("floating", F32(1.25), F32(4.75)),
            ("mixed", U32(41), F32(4.75)),
            ("boolean", Bool(true), Bool(false)),
            ("unit", Unit, Unit),
        ] {
            let expected = output.clone();
            assert_eq!(
                guest
                    .call_with_callback(name, move |value| {
                        assert_eq!(value, input);
                        Ok(output.clone())
                    })
                    .unwrap(),
                expected
            );
        }
    }
}
#[test]
fn numeric_array_callbacks_preserve_retained_packets_and_recover() {
    let mut guest = guest(
        r#"
const invoke = func action => return func value => return action value
io const main = func (host: Array F32 -> Array F32 ! {Foreign}) => return do:
  let retained = @array.fill 70000 9.5
  use first <- invoke host #[1.5, 2.5]
  use second <- invoke host first
  break #[retained.at 69999, first.at 0, second.at 69999]
"#,
    );
    assert_import(&guest, "call_array_f32_array_f32");
    let packets = Arc::new(Mutex::new(Vec::new()));
    let response = Arc::new(f32s(vec![6.25; 70_000]));
    let call = || {
        let packets = packets.clone();
        let response = response.clone();
        move |mut value: AbiValue| {
            let mut packets = packets.lock().unwrap();
            if packets.len() % 2 == 0 {
                assert_eq!(value, f32s([1.5, 2.5]));
            } else {
                assert_eq!(value, *response);
            }
            let Array(values) = &mut value else {
                panic!("expected array")
            };
            values[0] = F32(99.0);
            packets.push(value);
            Ok((*response).clone())
        }
    };
    for _ in 0..10 {
        let mut output = guest.call_with_callback("main", call()).unwrap();
        assert_eq!(output, f32s([9.5, 6.25, 6.25]));
        let Array(values) = &mut output else {
            panic!("expected array")
        };
        values[0] = F32(100.0);
    }
    assert_eq!(packets.lock().unwrap().len(), 20);
    assert_eq!(packets.lock().unwrap()[0], f32s([99.0, 2.5]));
    for _ in 0..10 {
        assert_host_error(&mut guest, "main", "array host failed");
        assert_eq!(
            guest.call_with_callback("main", call()).unwrap(),
            f32s([9.5, 6.25, 6.25])
        );
    }
    assert_eq!(*response, f32s(vec![6.25; 70_000]));
}
const SEQUENTIAL: &str = r#"
io const main = func (host: U32 -> U32 ! {Foreign}) => return do:
  use first <- host 40
  use second <- host first
  break @u32.add first second
io const pure = func () => return 7
"#;
#[test]
fn consecutive_callbacks_preserve_locals_in_both_compiler_modes() {
    for mut guest in [guest(SEQUENTIAL), session_guest(SEQUENTIAL)] {
        let calls = Arc::new(AtomicUsize::new(0));
        let count = calls.clone();
        assert_eq!(
            guest
                .call_with_callback("main", move |value| {
                    let i = count.fetch_add(1, Ordering::Relaxed);
                    assert_eq!(value, U32(40 + i as u32));
                    increment(value)
                })
                .unwrap(),
            U32(83)
        );
        assert_eq!(calls.load(Ordering::Relaxed), 2);
        assert_eq!(guest.call("pure", Unit).unwrap(), U32(7));
        assert_host_error(&mut guest, "main", "host stopped");
        assert_eq!(guest.call("pure", Unit).unwrap(), U32(7));
        assert_eq!(
            guest.call_with_callback("main", increment).unwrap(),
            U32(83)
        );
    }
}
#[test]
fn guarded_array_foreign_results_survive_growth_and_bad_types() {
    let mut guest = session_guest(
        r#"
io const main = func (host: Array F32 -> Array F32 ! {Foreign}) => return do:
  let retained = @array.fill 70000 9.5
  use first <- host #[1.5, 2.5]
  use second <- host first
  let a = if @u32.lt 0 (@array.length first) then @array.get first 0 else 0.0
  let b = if @u32.lt 69999 (@array.length second) then @array.get second 69999 else 0.0
  break #[@array.get retained 69999, a, b]
"#,
    );
    assert_import(&guest, "call_array_f32_array_f32");
    let calls = Arc::new(AtomicUsize::new(0));
    let count = calls.clone();
    let response = Arc::new(f32s(vec![6.25; 70_000]));
    let reply = response.clone();
    assert_eq!(
        guest
            .call_with_callback("main", move |mut packet| {
                if count.fetch_add(1, Ordering::Relaxed) == 0 {
                    assert_eq!(packet, f32s([1.5, 2.5]));
                } else {
                    assert_eq!(packet, *reply);
                    let Array(values) = &mut packet else {
                        panic!("expected array")
                    };
                    values[0] = F32(99.0);
                }
                Ok((*reply).clone())
            })
            .unwrap(),
        f32s([9.5, 6.25, 6.25])
    );
    assert_eq!(calls.load(Ordering::Relaxed), 2);
    assert_eq!(*response, f32s(vec![6.25; 70_000]));
    assert!(guest.call_with_callback("main", |_| Ok(u32s([0]))).is_err());
}
#[test]
fn unsigned_foreign_arrays_and_scalar_combinations() {
    let mut guest = session_guest(
        r#"
io const arrays = func (host: Array U32 -> Array U32 ! {Foreign}) => return do:
  use result <- host #[4_294_967_295]
  break result
io const input = func (host: Array U32 -> U32 ! {Foreign}) => return do:
  use result <- host #[4_294_967_295]
  break result
io const output = func (host: U32 -> Array U32 ! {Foreign}) => return do:
  use result <- host 4_294_967_295
  break result
"#,
    );
    for (name, input, output) in [
        ("arrays", u32s([u32::MAX]), u32s([u32::MAX])),
        ("input", u32s([u32::MAX]), U32(u32::MAX)),
        ("output", U32(u32::MAX), u32s([u32::MAX])),
    ] {
        let expected = output.clone();
        assert_eq!(
            guest
                .call_with_callback(name, move |value| {
                    assert_eq!(value, input);
                    Ok(output.clone())
                })
                .unwrap(),
            expected
        );
    }
}

pub(crate) fn assert_import(guest: &GuestInstance, expected: &str) {
    let imports = guest.guest.module().function_imports();
    assert_eq!(
        imports
            .iter()
            .map(|(module, name, ..)| (*module, *name))
            .collect::<Vec<_>>(),
        [("squid:host/1", expected)]
    );
}

pub(crate) fn assert_host_error(guest: &mut GuestInstance, name: &str, message: &'static str) {
    let result = guest.call_with_callback(name, move |_| Err(GuestError::Runtime(message.into())));
    assert!(
        matches!(result, Err(GuestError::Runtime(ref error)) if error.contains(message)),
        "{result:?}"
    );
}

pub(crate) fn increment(value: AbiValue) -> Result<AbiValue, GuestError> {
    let U32(value) = value else {
        panic!("expected U32")
    };
    Ok(U32(value + 1))
}
