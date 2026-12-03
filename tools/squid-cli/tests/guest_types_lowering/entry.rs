use super::helpers::{assert_call, assert_read, reject, run};
use squid_cli::test_harness::{AbiValue::*, repo_root};

#[test]
fn exported_signatures_compose_through_generic_closures() {
    run(
        r##"
io const increment = func (value: U32): U32 => return value + 1
io const doubled = func (value: U32): U32 => return value * 2
const compose = func (outer: b -> c) -> (inner: a -> b) -> (value: a): c => return outer (inner value)
io const composed: U32 -> U32 = compose doubled increment
io const factorial = func (value: U32): U32 => return do:
  if value <= 1:
    break 1
  break value * factorial (value - 1)
io const floating = func (value: F32): F32 => return value + 1.5
"##,
        |guest| {
            for value in [0u32, 1, 20, 41, u32::MAX] {
                let increment = value.wrapping_add(1);
                assert_call(guest, "increment", U32(value), U32(increment));
                assert_call(guest, "doubled", U32(value), U32(value.wrapping_mul(2)));
                assert_call(
                    guest,
                    "composed",
                    U32(value),
                    U32(increment.wrapping_mul(2)),
                );
            }
            for (value, result) in [(0, 1), (1, 1), (2, 2), (5, 120), (8, 40320)] {
                assert_call(guest, "factorial", U32(value), U32(result));
            }
            for value in [0.0, 1.25, -2.5] {
                assert_call(guest, "floating", F32(value), F32(value + 1.5));
            }
        },
    );
}

#[test]
fn entry_inference_rejects_unhandled_effects_and_unresolved_parameters() {
    for source in [
        r##"
effect Read: Unit -> U32
io const invalid = func value => return do:
  use ignored <- Read ()
  break value + 1
"##,
        r##"io const identity = func value => return value
"##,
        r##"
effect Read: Unit -> U32
io const invalid = func (callback: Unit -> U32 ! {Read}) => return callback ()
"##,
    ] {
        reject(source, "entry_type");
    }
}

#[test]
fn repository_prelude_and_syntax_examples_execute() {
    let examples = repo_root().join("examples");
    run(
        &std::fs::read_to_string(examples.join("prelude.sq")).unwrap(),
        |guest| {
            for (name, value) in [
                ("increment", 41),
                ("doubled", 21),
                ("add_two", 40),
                ("transform", 20),
            ] {
                assert_call(guest, name, U32(value), U32(42));
            }
            assert_read(guest, "const_answer", U32(42));
            for name in ["answer", "generic_identity", "named_operator"] {
                assert_call(guest, name, Unit, U32(42));
            }
            for name in ["inspect", "recover"] {
                assert_call(guest, name, Bool(true), U32(42));
                assert_call(guest, name, Bool(false), U32(0));
            }
        },
    );
    run(
        &std::fs::read_to_string(examples.join("syntax.sq")).unwrap(),
        |guest| {
            assert_call(guest, "short_circuit", Unit, Bool(false));
            assert_call(guest, "lazy_fallback", Unit, U32(42));
            assert_call(guest, "factorial", U32(5), U32(120));
            assert_read(guest, "operator_example", U32(7));
            assert_call(guest, "recursive_example", U32(8), U32(40320));
            for name in ["matching_example", "event_example", "provider_example"] {
                assert_call(guest, name, Unit, U32(42));
            }
            assert_call(guest, "vector_example", Unit, F32(50.0));
            assert_call(guest, "array_snapshot", Unit, U32(22));
            assert_call(guest, "array_update", Unit, U32(24));
        },
    );
}
