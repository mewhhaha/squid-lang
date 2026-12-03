use super::helpers::*;
use squid_cli::test_harness::{
    CompilerMode, GuestInstance, compile_expected_failure_with, validate_wasm,
};

const LIBRARY: &str = r####"type State a is effect = { get: Unit -> a, set: a -> Unit }
const read: Unit -> a ! {State.get a} = func () => return State.get ()
const apply = func (callback: Unit -> a ! {State.get a | e}) => return callback ()
const capture = func (callback: Unit -> a ! {State.get a}) => return func () => return callback ()
"####;

fn assert_specialization(guest: &mut GuestInstance, integer: u32) {
    assert_eq!(call(guest, "integer", Unit), U32(integer));
    assert_eq!(call(guest, "floating", Unit), F32(1.5));
}

#[test]
fn symbolic_rows_specialize_callbacks_and_aliases() {
    let source = [LIBRARY, r####"io const integer = func () => return @product.get (@effect.run State.get State.set 42 (func () => return apply (capture read))) 1
io const floating = func () => return @product.get (@effect.run State.get State.set 1.5 (func () => return read ())) 1
"####].concat();
    let built = build(&source, &no_prelude(), CompilerMode::Cli);
    built.assert_ok().assert_no_memory_leak();
    validate_wasm(built.wasm()).unwrap();
    assert_specialization(&mut guest(&built), 42);
}

#[test]
fn symbolic_rows_cannot_be_reflected_as_closed_descriptors() {
    let source = [
        LIBRARY,
        "io const answer = @effect.count (@effect.of read)\n",
    ]
    .concat();
    let rejected = compile_expected_failure_with(&source, "open_effect_descriptor", &no_prelude());
    assert_eq!(rejected.diagnostics[0].code, "open_effect_descriptor");
    assert_eq!(
        rejected.raw_response.get("success").unwrap().as_bool(),
        Some(false)
    );
    rejected.assert_no_memory_leak();
}

#[test]
fn symbolic_rows_survive_dependencies_and_retained_edits() {
    let main = r####"import { State, read, apply, capture } from "./state"
io const integer = func () => return @product.get (@effect.run State.get State.set 42 (func () => return apply (capture read))) 1
io const floating = func () => return @product.get (@effect.run State.get State.set 1.5 (func () => return read ())) 1
"####;
    with_source_and_archive(main, "state.sq", LIBRARY, |retained| {
        for expected in [Some(42), Some(43), None, Some(42)] {
            if let Some(expected) = expected {
                let built = update(
                    retained,
                    &main.replace("set 42", &format!("set {expected}")),
                );
                assert_specialization(&mut guest(&built), expected);
            } else {
                let rejected = update(retained, &main.replace("capture read", "capture missing"));
                assert!(!rejected.ok);
                assert_eq!(rejected.diagnostics[0].code, "unknown_value");
            }
        }
        retained.close().unwrap();
    });
}

#[test]
fn abstract_operation_contracts_preserve_symbolic_aliases() {
    let declarations = r####"
type Number = U32
type Identity a = a
type Signal a is effect = { get: Unit -> a }
const read: Unit -> a ! {Signal.get a} = func () => return Signal.get a ()
const number: Unit -> Number ! {Signal.get Number} = func () => return Signal.get Number ()
"####;
    let main = r####"
import {Number, Identity, Signal, read, number} from "./read"
io const answer = func () : U32 => return do (@effect.provider (Signal.get (Identity Number)) (func () => return 21)):
  break @u32.add (read ()) (number ())
io const fraction = func () : F32 => return do (@effect.provider (Signal.get (Identity F32)) (func () => return 1.5)):
  break read ()
"####;
    with_source_and_archive(main, "read.sq", declarations, |retained| {
        for value in [21, 22, 21] {
            let built = update(
                retained,
                &main.replace(
                    "func () => return 21",
                    &format!("func () => return {value}"),
                ),
            );
            let mut guest = guest(&built);
            assert_eq!(call(&mut guest, "answer", Unit), U32(value * 2));
            assert_eq!(call(&mut guest, "fraction", Unit), F32(1.5));
        }
    });
}
