use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};

use squid_cli::test_harness::{
    AbiValue,
    AbiValue::{Bool, F32, U32, Unit},
    GuestInstance,
};
use squid_cli::wasm_abi::GuestError;

use super::helpers::{assert_callback_panic, assert_float_array, call, no_prelude, run, run_with};

const BOTTOM: &str = include_str!("../../../../compiler-goose/tests/fixtures/bottom_bindings.sq");
const FALLBACKS: &str = include_str!("../../../../compiler-goose/tests/fixtures/fallbacks.sq");

fn observed(
    guest: &mut GuestInstance,
    calls: &Arc<AtomicUsize>,
    value: u32,
) -> Result<AbiValue, GuestError> {
    let calls = Arc::clone(calls);
    guest.call_with_callback("observed", move |arg| {
        assert_eq!(arg, Unit);
        calls.fetch_add(1, Ordering::Relaxed);
        Ok(U32(value))
    })
}

#[test]
fn diverging_binding_initializers() {
    let mut guest = run_with(BOTTOM, &no_prelude());
    assert_eq!(guest.abi().unwrap().version, 8);
    assert_eq!(guest.read_constant("folded").unwrap(), U32(42));
    let calls = Arc::new(AtomicUsize::new(0));
    for i in 0..100 {
        for name in ["guard_bound", "guard_wild", "guard_tuple", "partial_value"] {
            call(&mut guest, name, Bool(true), U32(42));
            guest.call_expect_trap(name, Bool(false));
        }
        call(&mut guest, "guard_float", Bool(true), F32(42.5));
        guest.call_expect_trap("guard_float", Bool(false));
        for name in ["tuple_panic", "tuple_float"] {
            guest.call_expect_trap(name, Unit);
        }
        assert_callback_panic(observed(&mut guest, &calls, 0), "after host");
        assert_eq!(calls.load(Ordering::Relaxed), 3 * i + 2);
        assert_eq!(observed(&mut guest, &calls, 1).unwrap(), U32(42));
        assert_eq!(calls.load(Ordering::Relaxed), 3 * i + 3);
    }
}

#[test]
fn diverging_pattern_fallbacks() {
    let mut guest = run_with(FALLBACKS, &no_prelude());
    assert_eq!(guest.read_constant("folded").unwrap(), U32(42));
    let calls = Arc::new(AtomicUsize::new(0));
    for i in 0..100 {
        call(&mut guest, "matching", Unit, U32(42));
        for name in ["choose", "branches", "nested"] {
            call(&mut guest, name, Bool(true), U32(42));
            guest.call_expect_trap(name, Bool(false));
        }
        call(&mut guest, "floating", Bool(true), F32(42.5));
        guest.call_expect_trap("floating", Bool(false));
        call(&mut guest, "merged", Bool(false), U32(42));
        guest.call_expect_trap("merged", Bool(true));
        assert_callback_panic(observed(&mut guest, &calls, 0), "after callback");
        assert_eq!(calls.load(Ordering::Relaxed), 3 * i + 2);
        assert_eq!(observed(&mut guest, &calls, 1).unwrap(), U32(42));
        assert_eq!(calls.load(Ordering::Relaxed), 3 * i + 3);
    }
}

#[test]
fn nested_maybe_returns_preserve_fused_slot() {
    let mut guest = run(r#"
func inner (x: F32): Maybe F32 =>
  if x == 0.0:
    return $Nothing
  return $Just (x * 2.0 + 1.0)

func outer (flag: U32) -> (x: F32): Maybe F32 =>
  if flag == 1:
    return inner (x + 10.0)
  return inner x

io probe (mode: U32): #[F32] =>
  let a = 0.0
  let ok_a = 0.0
  let $Just v1 = outer 1 3.0 else:
    return #[99.0]
  a := v1
  ok_a := 1.0
  let b = 0.0
  let ok_b = 0.0
  if mode == 0:
    let $Just v2 = outer 0 4.0 else:
      return #[a, ok_a, 0.0, 0.0]
    b := v2
    ok_b := 1.0
  else:
    let $Just v2 = outer 0 0.0 else:
      return #[a, ok_a, -1.0, 0.0]
    b := v2
    ok_b := 1.0
  return #[a, ok_a, b, ok_b]
"#);
    assert_float_array(guest.call("probe", U32(0)).unwrap(), &[27.0, 1.0, 9.0, 1.0]);
    assert_float_array(
        guest.call("probe", U32(1)).unwrap(),
        &[27.0, 1.0, -1.0, 0.0],
    );
}
