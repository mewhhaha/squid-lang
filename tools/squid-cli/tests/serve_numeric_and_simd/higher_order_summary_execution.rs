use super::helpers::*;
use std::fmt::Write as _;

const DEPTH: u32 = 6;
const REPETITIONS: u32 = 1 << DEPTH;

fn library() -> String {
    let mut lib = "type Count is data = $Count U32\ntype Other is data = $Other U32\n".to_owned();
    for (kind, invocation) in [
        ("apply", "callback value"),
        ("reduce", "callback value value"),
        ("returned", "callback () value"),
    ] {
        writeln!(lib, "const {kind}_0 = func callback => return func value => return do:\n  use result <- {invocation}\n  break result").unwrap();
        for i in 1..=DEPTH {
            let prev = i - 1;
            writeln!(lib, "const {kind}_{i} = func callback => return func value => return do:\n  use first <- {kind}_{prev} callback value\n  use second <- {kind}_{prev} callback first\n  break second").unwrap();
        }
        writeln!(lib, "const {kind}_factory = do:\n  break {kind}_{DEPTH}").unwrap();
    }
    lib + "const unused = func callback => return func value => return value\n"
}

#[derive(Clone, Copy, PartialEq)]
enum Edit {
    Valid,
    Row,
    Result,
    Body,
}

fn program(provider: u32, edit: Edit) -> String {
    let addend = if edit == Edit::Body { "true" } else { "extra" };
    let effect = if edit == Edit::Row { "Other" } else { "Tick" };
    let result = if edit == Edit::Result {
        "true"
    } else {
        "current"
    };
    format!(
        r#"import * as library from "./library"
type Tick is effect = Unit -> U32
type Other is effect = Unit -> U32
const tick: U32 -> U32 ! {{Tick}} = func value => return do:
  use extra <- Tick ()
  break @u32.add value {addend}
io const pure = func (delta: U32) => return 
  library.apply_factory (func current => return @u32.add current delta) 7
io const reducer = func (delta: U32) => return 
  library.reduce_factory (func current => return func ignored => return @u32.add current delta) 7
io const returned = func (delta: U32) => return 
  library.returned_factory (func () => return func current => return @u32.add current delta) 7
io const handled: U32 -> U32 ! {{}} = func value => return do (@effect.provider {effect} (func () => return {provider})):
  use result <- library.apply_factory tick value
  break result
io const unused: U32 -> U32 ! {{}} = func value => return library.unused tick value
io const incompatible: U32 -> U32 = func value => return library.apply_factory (func current => return {result}) value
"#
    )
}

#[test]
fn higher_order_summaries_preserve_captures_rows_and_returned_stages() {
    use Edit::*;
    let (project, mut producer) = open_project(
        [("main.sq", &program(1, Valid)), ("library.sq", &library())],
        no_prelude(),
    );
    let bundle = project.path().join("library.sqdep");
    dependency_bundle(producer.entry(), &bundle, &["--prelude", "none"]);
    let initial = producer.build().unwrap();
    let mut retained = project
        .open(
            "main.sq",
            BuildOptions {
                dependencies: Some(bundle),
                ..no_prelude()
            },
        )
        .unwrap();
    assert_eq!(retained.build().unwrap().wasm(), initial.wasm());
    for (provider, edit) in [
        (2, Valid),
        (2, Row),
        (2, Valid),
        (2, Result),
        (2, Valid),
        (2, Body),
        (1, Valid),
    ] {
        let main = program(provider, edit);
        let files = [("main.sq", main.as_str())];
        let current = overlay(&mut retained, &files);
        let mut fresh = project.open("main.sq", no_prelude()).unwrap();
        assert_same_build(&current, &overlay(&mut fresh, &files));
        assert_eq!(current.ok, edit == Valid, "{:?}", current.diagnostics);
        if current.ok {
            let mut guest = guest(&current);
            for delta in [0, 1, 3] {
                for name in ["pure", "reducer", "returned"] {
                    assert_eq!(
                        call(&mut guest, name, U32(delta)),
                        U32(7 + REPETITIONS * delta)
                    );
                }
            }
            assert_eq!(
                call(&mut guest, "handled", U32(7)),
                U32(7 + REPETITIONS * provider)
            );
            for name in ["unused", "incompatible"] {
                assert_eq!(call(&mut guest, name, U32(7)), U32(7));
            }
        } else if edit == Row {
            current.assert_fails_with_code("effect_mismatch");
        }
    }
}

fn predicate_library(invalid: bool) -> String {
    let predicate = if invalid { "missing" } else { "add" };
    let mut source = format!(
        r#"type Count is data = $Count U32
const Count.add: Count -> Count -> Count = func left => return func right => return case left, right of
  $Count a, $Count b => $Count (@u32.add a b)
const callback: a -> a where {{ associated "{predicate}" a Count a }} = func value => return @type.call "add" value ($Count 1)
const invoke_0 = func callback => return func value => return do:
  use next <- callback value
  break @type.call "add" next ($Count 1)
"#
    );
    for i in 1..=6 {
        let prev = i - 1;
        writeln!(source, "const invoke_{i} = func callback => return func value => return invoke_{prev} callback (invoke_{prev} callback value)").unwrap();
    }
    source
        + "const factory = do:\n  break invoke_6\nconst unused = func callback => return func value => return value\n"
}

fn predicate_program(unused: bool) -> String {
    let factory = if unused { "unused" } else { "factory" };
    format!(
        r#"import {{ Count, callback, factory, unused }} from "./library"
io const answer = func (value: U32) => return do:
  let checked: Count -> Count = callback
  let $Count result = {factory} checked ($Count value)
  break result
"#
    )
}

#[test]
fn predicates_remain_mandatory_for_invoked_and_unused_callbacks() {
    let (project, mut retained) = open_project(
        [
            ("main.sq", &predicate_program(false)),
            ("library.sq", &predicate_library(false)),
        ],
        no_prelude(),
    );
    for (invalid, unused) in [
        (false, false),
        (true, false),
        (false, true),
        (true, true),
        (false, false),
    ] {
        let main = predicate_program(unused);
        let library = predicate_library(invalid);
        let files = [("main.sq", main.as_str()), ("library.sq", library.as_str())];
        let current = overlay(&mut retained, &files);
        let mut fresh = project.open("main.sq", no_prelude()).unwrap();
        assert_same_build(&current, &overlay(&mut fresh, &files));
        assert_eq!(current.ok, !invalid);
        if invalid {
            current.assert_fails_with_code("missing_predicate");
        } else {
            assert_eq!(
                call(&mut guest(&current), "answer", U32(7)),
                U32(if unused { 7 } else { 135 })
            );
        }
    }
}
