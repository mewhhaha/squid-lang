use super::helpers::{assert_call, assert_read, no_prelude, reject_with, run_with};
use squid_cli::test_harness::AbiValue::{U32, Unit};
use squid_cli::wasm_abi::GuestError;
use std::sync::{
    Arc,
    atomic::{AtomicU32, Ordering::Relaxed},
};

#[test]
fn generic_and_captured_product_projections_preserve_types() {
    run_with(
        r##"const first=func(value:(a,b))=> return @product.get value 0
const capture=func(value:(U32,Bool))=> return func()=> return @product.get value 0
io const answer=func()=> return @u32.add (first (20,true)) ((capture (22,false)) ())
io const folded=answer ()
"##,
        &no_prelude(),
        |guest| {
            assert_read(guest, "folded", U32(42));
            for _ in 0..100 {
                assert_call(guest, "answer", Unit, U32(42));
            }
        },
    );
}

#[test]
fn product_arity_shape_and_literal_index_errors_are_distinct() {
    for (expression, code) in [
        ("@product.get (42,true) 2", "product_index"),
        ("@product.get (42,true) 4294967295", "product_index"),
        ("@product.get (42,true) (0)", "product_index_literal"),
        ("@product.get (42,true) 0.0", "product_index_literal"),
        ("@product.get (42,true) false", "product_index_literal"),
        ("@product.get () 0", "type_mismatch"),
        (
            "(func value=> return @product.get value 0) (42,true)",
            "unknown_product_shape",
        ),
    ] {
        let source = format!("io const answer=func()=> return {expression}\n");
        reject_with(&source, code, &no_prelude());
    }
}

#[test]
fn projecting_never_preserves_prior_callback_effects_and_traps() {
    run_with(
        r##"io const answer: (Unit -> Unit ! {Foreign}) -> U32 ! {Foreign} = func before => return do:
  before ()
  break @product.get (@panic "projected") 0
"##,
        &no_prelude(),
        |guest| {
            let calls = Arc::new(AtomicU32::new(0));
            for count in 1..=20 {
                let counter = calls.clone();
                let result = guest.call_with_callback("answer", move |arg| {
                    assert_eq!(arg, Unit);
                    counter.fetch_add(1, Relaxed);
                    Ok(Unit)
                });
                assert!(
                    matches!(result, Err(GuestError::Trap { ref message, .. }) if message.contains("projected")),
                    "{result:?}"
                );
                assert_eq!(calls.load(Relaxed), count);
            }
        },
    );
}
