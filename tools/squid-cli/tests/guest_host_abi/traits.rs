use crate::helpers::{no_prelude, session_guest, u32s};
use squid_cli::test_harness::{
    AbiValue::*, CompilerMode, GuestInstance, TempProject, compile_source_with,
};
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};

#[test]
fn associated_outputs_execute_nested_records_arrays_and_foreign_rows() {
    let mut guest = session_guest(
        r#"
type Identity a { item } is trait = { id: a -> item }
const U32.Identity: Identity U32 { item: U32 } = { id: func value => return value }
type RecordBox a = { value: Identity.item a, items: #[Identity.item a] }
const keep: a -> a.item where { Identity a } = func value => return Identity.id value
const relay: (Unit -> a ! {Foreign}) -> (Unit -> a ! {Foreign}) = func value => return value
io const count: U32 -> U32 = func (value: U32) => return do:
  let record: RecordBox U32 = { value: keep value, items: #[value] }
  break @u32.add record.value (@array.length record.items)
io const run = func (callback: Unit -> U32 ! {Foreign}) => return do:
  let selected = relay callback
  use value <- selected ()
  break keep value
"#,
    );
    assert_eq!(guest.call("count", U32(41)).unwrap(), U32(42));
    let calls = Arc::new(AtomicUsize::new(0));
    let count = calls.clone();
    assert_eq!(
        guest
            .call_with_callback("run", move |value| {
                assert_eq!(value, Unit);
                count.fetch_add(1, Ordering::Relaxed);
                Ok(U32(42))
            })
            .unwrap(),
        U32(42)
    );
    assert_eq!(calls.load(Ordering::Relaxed), 1);
}

#[test]
fn invalid_associated_type_edit_preserves_last_good_revision() {
    let project = TempProject::new().unwrap();
    let producer = "type Identity a { item } is trait = { id: a -> item }\nconst U32.Identity: Identity U32 { item: U32 } = { id: func value => return value }\nconst make: a -> a.item where { Identity a } = func value => return Identity.id value\n";
    project.write("main.sq", "import { Identity, make } from \"./library\"\nio const answer: Unit -> (Identity.item U32) = func () => return make 42\n").unwrap();
    project.write("library.sq", producer).unwrap();
    let mut client = project.open("main.sq", no_prelude()).unwrap();
    let first = client.build().unwrap();
    first.assert_ok();
    let revision = client.revision();
    client.update(
        "library.sq",
        producer.replace("{ item: U32 }", "{ item: Identity.item U32 }"),
    );
    let broken = client.build().unwrap();
    assert!(!broken.ok);
    assert_eq!(client.revision(), revision);
    assert!(
        broken.diagnostics.iter().any(|issue| matches!(
            issue.code.as_str(),
            "recursive_associated_type" | "invalid_constraint"
        )),
        "{:?}",
        broken.diagnostics
    );
    client.revert("library.sq");
    let restored = client.build().unwrap();
    assert_eq!(restored.assert_ok().wasm(), first.wasm());
    let mut guest = GuestInstance::new(restored.wasm()).unwrap();
    assert_eq!(guest.call("answer", Unit).unwrap(), U32(42));
    client.close().unwrap();
}

const SOURCE: &str = r#"
type Source s { item } is trait = { first: s -> item }
const Array.Source: Source #[a] { item: a } = { first: func values => return if @u32.lt 0 (@array.length values) then @copy (@array.get values 0) else @panic "empty" }
"#;

#[test]
fn trait_method_dispatch_for_scalar_generic_reference_and_callback() {
    for (body, input) in [
        (
            "io const answer = func (value: U32) => return Source.first #[value]",
            U32(42),
        ),
        (
            "const read: s -> s.item where { Source s } = func values => return Source.first values\nio const answer = func (value: U32) => return read #[value]",
            U32(42),
        ),
        (
            "io const answer = func (value: #[U32]) => return Source.first #[value]",
            u32s([20, 22]),
        ),
        (
            "io const answer = func (value: U32) => return do:\n  let selected: #[U32] -> U32 = func values => return Source.first values\n  break selected #[value]",
            U32(42),
        ),
    ] {
        let mut guest = session_guest(&format!("{SOURCE}{body}\n"));
        assert_eq!(guest.call("answer", &input).unwrap(), input);
    }
}

#[test]
fn overlapping_and_missing_trait_witnesses_are_rejected() {
    for (body, code) in [
        (
            r#"const Other.Source: Source #[a] { item: a } = { first: func values => return if @u32.lt 0 (@array.length values) then @array.get values 0 else @panic "empty" }
io const answer = func () => return 42"#,
            "overlapping_implementation",
        ),
        (
            "io const answer = func () => return Source.first 42",
            "missing_implementation",
        ),
    ] {
        let result = compile_source_with(
            &format!("{SOURCE}{body}\n"),
            &no_prelude(),
            CompilerMode::Session,
        )
        .unwrap();
        result.assert_fails_with_code(code);
    }
}

#[test]
fn trait_methods_preserve_captures_and_curried_order() {
    let mut guest = session_guest(
        r#"const seed = 40
type Source s { item } is trait = { at: s -> U32 -> item }
const Array.Source: Source #[a] { item: a } = { at: func values => return func index => return if @u32.lt index (@array.length values) then @array.get values index else @panic "oob" }
io const answer = func (value: U32) => return Source.at #[seed, value] 1
"#,
    );
    assert_eq!(guest.call("answer", U32(42)).unwrap(), U32(42));
}

#[test]
fn trait_prerequisites_normalize_nested_arrays() {
    let mut guest = session_guest(
        r#"type Source s is trait = { first: s -> U32 }
const U32.Source: Source U32 = { first: func value => return value }
const Array.Source: Source #[a] where { Source a } = { first: func values => return if @u32.lt 0 (@array.length values) then Source.first (@array.get values 0) else 0 }
io const answer = func (value: U32) => return Source.first #[#[value]]
"#,
    );
    assert_eq!(guest.call("answer", U32(42)).unwrap(), U32(42));
}
