use std::sync::{Arc, Mutex};

use squid_cli::test_harness::{
    AbiValue::{U32, Unit},
    BuildOptions, TempProject,
};

use super::helpers::{call, instantiate, record_u32, run};

const DECLARATIONS: &str = r#"
type Pack [unused, selected] is data = $Pack { unused: unused, selected: selected }
const identity = func value => return value
const packed = $Pack { unused: identity, selected: func (value: U32) => return value + 1 }
const invoke = func callback => return callback 1
const sum = func packed => return func (left: U32) => return func (right: U32) => return do:
  let $Pack { selected } = packed
  break selected (left + right)
const run = func packed => return func (value: U32) => return do:
  let $Pack { selected } = packed
  break selected value
const capture = func packed => return func (value: U32) => return invoke (func extra => return do:
  let $Pack { selected } = packed
  break selected (value + extra))
"#;

#[test]
fn constant_records_keep_unused_generic_fields_and_captures() {
    let mut guest = run(&format!(
        "{DECLARATIONS}{}",
        r#"
io const answer = func (value: U32) => return run packed value
io const captured = func (value: U32) => return capture packed value
io const partial = func (value: U32) => return invoke (run packed)
io const partial_pair = func (value: U32) => return invoke (sum packed value)
io const partial_chain = func (value: U32) => return do:
  let callback = sum packed
  break invoke (callback value)
io const effectful = func (host: U32 -> U32 ! {Foreign}) => return capture packed (host 40)
"#
    ));
    for _ in 0..100 {
        for (name, value, expected) in [
            ("answer", 41, 42),
            ("captured", 40, 42),
            ("partial", 0, 2),
            ("partial_pair", 40, 42),
            ("partial_chain", 40, 42),
        ] {
            call(&mut guest, name, U32(value), U32(expected));
        }
    }
    let calls = Arc::new(Mutex::new(Vec::new()));
    assert_eq!(
        record_u32(&mut guest, "effectful", &calls).unwrap(),
        U32(42)
    );
    assert_eq!(*calls.lock().unwrap(), [40]);
}

#[test]
fn stored_curried_callbacks_use_callers_provider() {
    let mut guest = run(r#"
type Clock is effect = { tick: Unit -> U32 }
type Pack callback is data = $Pack { callback: callback, marker: U32 }
const prepare = func (amount: U32) => return func (value: U32) => return do:
  use current <- Clock.tick ()
  break current + value + amount
const packed = $Pack { callback: prepare, marker: 42 }
const read = func pack => return do:
  let $Pack { marker } = pack
  break marker
const invoke = func pack => return do:
  let $Pack { callback } = pack
  break callback 1 2
io const marker = func () => return read packed
io const answer = func (value: U32) => return do:
  let clock = @effect.provider Clock.tick (func () => return value)
  break do clock:
    break invoke packed
"#);
    call(&mut guest, "marker", Unit, U32(42));
    call(&mut guest, "answer", U32(39), U32(42));
    call(&mut guest, "answer", U32(7), U32(10));
}

#[test]
fn constant_collections_keep_uncalled_variant_callbacks() {
    let mut guest = run(r#"
type Action value is data = $Ignored (value -> Unit) | $Chosen (Unit -> U32)
const unused = func (value: F32): Unit => return do:
  let next = value * 0.25
  break ()
const actions = #[$Ignored unused, $Chosen (func () => return 42)]
io const answer = func () => return do:
  let total = 0
  for action in actions:
    total := total + (case action of
      $Ignored _ => 0
      $Chosen run => run ())
  break total
"#);
    call(&mut guest, "answer", Unit, U32(42));
}

#[test]
fn retained_generic_records_invalidate_edits_and_recover() {
    let project = TempProject::new().unwrap();
    project
        .write(
            "main.sq",
            r#"import * as lib from "./lib"
io const answer = func (value: U32) => return lib.capture lib.packed value
"#,
        )
        .unwrap();
    project.write("lib.sq", DECLARATIONS).unwrap();
    let mut session = project.open("main.sq", BuildOptions::default()).unwrap();
    let mut original = None;
    for (source, expected) in [
        (DECLARATIONS.to_owned(), Some(42)),
        (DECLARATIONS.replace("value + 1", "value + 2"), Some(43)),
        (DECLARATIONS.replace("callback 1", "callback 3"), Some(44)),
        (DECLARATIONS.replace("value + 1", "missing"), None),
        (DECLARATIONS.to_owned(), Some(42)),
    ] {
        session.update("lib.sq", &source);
        let result = session.build().unwrap();
        let Some(expected) = expected else {
            assert!(!result.ok && result.wasm.is_none());
            continue;
        };
        call(&mut instantiate(&result), "answer", U32(40), U32(expected));
        if source == DECLARATIONS {
            if let Some(original) = &original {
                assert_eq!(result.wasm(), original);
            } else {
                original = Some(result.wasm().to_vec());
            }
        }
        let mut fresh = project.open("main.sq", BuildOptions::default()).unwrap();
        fresh.update("lib.sq", source);
        assert_eq!(result.wasm(), fresh.build().unwrap().wasm());
        fresh.close().unwrap();
    }
    session.close().unwrap();
}
