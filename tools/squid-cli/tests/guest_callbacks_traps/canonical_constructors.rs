use std::sync::{
    Arc, Mutex,
    atomic::{AtomicUsize, Ordering},
};

use squid_cli::test_harness::AbiValue::{F32, U32, Unit};
use squid_cli::wasm_abi::{GuestError, ParamType, ScalarType, ValueType};

use super::helpers::{call, record_u32, reject, run};

const CONSTRUCTORS: &str = r#"
type Box a is data = $Box { value:a }
type Pair is data = $Pair { x:U32,y:F32 }
type Wrapped is data = $Wrapped { value:(U32,F32) }
type Action is data = $Action { action:U32 -> F32 }
const box = $Box
const pair = $Pair
const unbox = func value => return case value of
  $Box payload => payload
const total = func value => return case value of
  $Pair (x,y) => @f32.add (@u32.to_f32 x) y
const invoke = func constructor => return func value => return unbox (constructor value)
const ready = invoke $Box
const retain = func () => return do:
  let constructor = $Box
  break func value => return unbox (constructor value)
io const unsigned = func (value:U32) => return ready value
io const floating = func (value:F32) => return unbox (box value)
io const captured = func (value:F32) => return (retain ()) value
io const local = func (value:F32) => return do:
  let constructor = $Box
  break unbox (constructor value)
io const mixed = func (value:U32) => return total (pair (value,2.5))
io const wrapped = func (value:F32) => return case $Wrapped (40,value) of
  $Wrapped payload => @f32.add (@u32.to_f32 (@product.get payload 0)) (@product.get payload 1)
io const function_field = func (value:U32) => return case $Action (func item=> return @u32.to_f32 item) of
  $Action action => action value
io const old_version = func (value:U32) => return do:
  let original = (value,2.5)
  let selected = pair original
  selected.x := 99
  break @f32.add (@u32.to_f32 (@product.get original 0)) selected.y
io const folded = total ($Pair (40,2.5))
"#;
const ORDERED: &str = r#"
type Pair is data = $Pair { x:U32,y:F32 }
type Callback is data = $Callback { action:Unit -> F32 ! {Foreign} }
const pair = $Pair
const callback = $Callback
const total = func value => return case value of
  $Pair (x,y) => @f32.add (@u32.to_f32 x) y
const first = func host => return do:
  use host 0
  break 40
const second = func host => return do:
  use host 1
  break 2.5
io const ordered = func (host:U32 -> U32 ! {Foreign}) => return do:
  use selected <- pair (first host,second host)
  break total selected
io const boxed = func (host:Unit -> F32 ! {Foreign}) => return case callback host of
  $Callback action => action ()
io const pure = func () => return 7
"#;
const STATE: &str = r#"
type Cell a is data = $Cell { value:a }
const cell = $Cell
const unsigned_witness = func () : Cell U32 => return @panic "type witness executed"
const floating_witness = func () : Cell F32 => return @panic "type witness executed"
io const unsigned_state = func (value:U32) => return do:
  let ($Cell final,selected) = @state.run (cell value) (func () => return do:
    use @state.set (cell (@u32.add value 1))
    use box <- @state.get unsigned_witness
    let $Cell result = box
    break result
  )
  break @u32.add final selected
io const floating_state = func (value:F32) => return do:
  let ($Cell final,selected) = @state.run (cell value) (func () => return do:
    use @state.set (cell (@f32.add value 1.0))
    use box <- @state.get floating_witness
    let $Cell result = box
    break result
  )
  break @f32.add final selected
io const folded_state = @f32.add (@u32.to_f32 (unsigned_state 20)) (floating_state 20.25)
"#;

#[test]
fn callable_constructors_preserve_arrows_and_owned_storage() {
    let mut guest = run(CONSTRUCTORS);
    assert_eq!(guest.read_constant("folded").unwrap(), F32(42.5));
    for _ in 0..100 {
        for value in [0, 7, 40, 0x8000_0000, u32::MAX] {
            call(&mut guest, "unsigned", U32(value), U32(value));
            call(&mut guest, "function_field", U32(value), F32(value as f32));
            for name in ["mixed", "old_version"] {
                call(&mut guest, name, U32(value), F32(value as f32 + 2.5));
            }
        }
        for value in [0.0, -0.0, 2.5, 42.5, f32::INFINITY, f32::NAN] {
            for name in ["floating", "captured", "local"] {
                call(&mut guest, name, F32(value), F32(value));
            }
            call(&mut guest, "wrapped", F32(value), F32(value + 40.0));
        }
    }
}

#[test]
fn constructor_callbacks_run_once_in_source_order_and_recover() {
    let mut guest = run(ORDERED);
    assert_eq!(guest.abi().unwrap().version, 8);
    assert_eq!(
        guest.guest.function("boxed").unwrap().parameter,
        ParamType::Callback {
            parameter: ValueType::Scalar(ScalarType::Unit),
            result: ValueType::Scalar(ScalarType::F32),
        }
    );
    let order = Arc::new(Mutex::new(Vec::new()));
    let calls = Arc::new(AtomicUsize::new(0));
    for _ in 0..100 {
        assert_eq!(
            record_u32(&mut guest, "ordered", &order).unwrap(),
            F32(42.5)
        );
        let calls = Arc::clone(&calls);
        let result = guest.call_with_callback("boxed", move |value| {
            assert_eq!(value, Unit);
            calls.fetch_add(1, Ordering::Relaxed);
            Ok(F32(42.5))
        });
        assert_eq!(result.unwrap(), F32(42.5));
    }
    assert_eq!(
        *order.lock().unwrap(),
        (0..200).map(|i| i % 2).collect::<Vec<_>>()
    );
    assert_eq!(calls.load(Ordering::Relaxed), 100);

    let wrong = guest
        .call_with_callback("boxed", |value| {
            assert_eq!(value, Unit);
            Ok(U32(42))
        })
        .unwrap_err();
    assert!(
        wrong.to_string().contains("expected F32, got U32(42)"),
        "{wrong}"
    );

    let failed = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&failed);
    let error = guest
        .call_with_callback("ordered", move |arg| {
            counter.fetch_add(1, Ordering::Relaxed);
            assert_eq!(arg, U32(0));
            Err(GuestError::Runtime("first argument failed".into()))
        })
        .unwrap_err();
    assert!(
        error.to_string().contains("first argument failed"),
        "{error}"
    );
    assert_eq!(failed.load(Ordering::Relaxed), 1);
    call(&mut guest, "pure", Unit, U32(7));
    assert_eq!(
        record_u32(&mut guest, "ordered", &order).unwrap(),
        F32(42.5)
    );
    assert_eq!(&order.lock().unwrap()[200..], &[0, 1]);
}

#[test]
fn constructors_reject_incompatible_shapes_and_latent_rows() {
    for (source, code) in [
        (
            "type Pair is data= $Pair {x:U32,y:F32}\nio const answer= $Pair 42\n",
            "type_mismatch",
        ),
        (
            "type Box is data= $Box {value:F32}\nio const answer= $Box 42\n",
            "type_mismatch",
        ),
        (
            "type Read is effect={read:Unit -> U32}\ntype Box is data= $Box {action:Unit -> U32}\nio const answer= $Box (func()=> return Read.read ())\n",
            "effect_mismatch",
        ),
    ] {
        reject(source, code);
    }
}

#[test]
fn generic_constructors_preserve_independent_state_identities() {
    let mut guest = run(STATE);
    assert_eq!(guest.read_constant("folded_state").unwrap(), F32(84.5));
    for _ in 0..100 {
        for value in [0, 20, 0x8000_0000, u32::MAX] {
            call(
                &mut guest,
                "unsigned_state",
                U32(value),
                U32(value.wrapping_add(1).wrapping_mul(2)),
            );
        }
        for value in [0.0, -0.0, 20.25, f32::INFINITY, f32::NAN] {
            call(
                &mut guest,
                "floating_state",
                F32(value),
                F32(2.0 * (value + 1.0)),
            );
        }
    }
}

#[test]
fn typed_state_results_retain_final_nominal_children() {
    let mut guest = run(STATE);
    for value in 0..1024 {
        call(
            &mut guest,
            "unsigned_state",
            U32(value),
            U32(2 * (value + 1)),
        );
        call(
            &mut guest,
            "floating_state",
            F32(value as f32 + 0.25),
            F32(2.0 * (value as f32 + 1.25)),
        );
    }
}
