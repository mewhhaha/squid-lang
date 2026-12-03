use super::helpers::{build, no_prelude, reject_with};
use squid_cli::test_harness::{
    AbiValue::{F32, Unit},
    GuestInstance,
};
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};

fn composes_with_handled_effects(source: &str) {
    let result = build(source, &no_prelude());
    let mut guest = GuestInstance::new(result.wasm()).unwrap();
    let invoked = Arc::new(AtomicUsize::new(0));
    // The JSPI variant repeated the same calls with an async host callback.
    for _ in 0..100 {
        let count = Arc::clone(&invoked);
        let answer = guest.call_with_callback("answer", move |value| {
            assert_eq!(value, Unit);
            count.fetch_add(1, Ordering::Relaxed);
            Ok(F32(41.5))
        });
        assert_eq!(answer.unwrap(), F32(42.5));
    }
    assert_eq!(invoked.load(Ordering::Relaxed), 100);
}

#[test]
fn parameter_callback_use_composes_with_handled_effects() {
    composes_with_handled_effects(include_str!(
        "../../../../compiler-goose/tests/fixtures/callback-fixtures/parameter.sq"
    ));
}

#[test]
fn record_callback_use_composes_with_handled_effects() {
    composes_with_handled_effects(include_str!(
        "../../../../compiler-goose/tests/fixtures/callback-fixtures/record.sq"
    ));
}

#[test]
fn capture_callback_use_composes_with_handled_effects() {
    composes_with_handled_effects(include_str!(
        "../../../../compiler-goose/tests/fixtures/callback-fixtures/capture.sq"
    ));
}

#[test]
fn opening_callback_rows_preserves_closed_pure_requirements() {
    let entry = "io const answer = func (host:Unit -> F32 ! {Foreign}) => return ";
    for source in [
        format!(
            "{}{entry}invoke host\n",
            r#"const invoke: (Unit -> F32) -> F32 = func callback=> return callback ()
"#
        ),
        format!(
            "{}{entry}alias host\n",
            r#"const invoke: (Unit -> F32) -> F32 = func callback=> return callback ()
const alias=invoke
"#
        ),
        format!(
            "{}{entry}invoke.run host\n",
            r#"type Invoke is data = $Invoke {run:(Unit -> F32) -> F32}
const invoke= $Invoke {run:func callback=> return callback ()}
"#
        ),
        r#"io const answer: (Unit -> F32 ! {Foreign}) -> (Unit -> F32) = func host=> return host
"#
        .to_owned(),
        format!("{entry}do:\n  let pure:Unit -> F32=host\n  break pure ()\n"),
    ] {
        reject_with(&source, "effect_mismatch", &no_prelude());
    }
}
