use super::helpers::*;

#[test]
fn trait_methods_select_caller_evidence_and_private_defining_implementation() {
    let (_project, mut client) = open_project(
        [
            (
                "convert.sq",
                r#"
type Read a is trait = { read: a -> U32 }
private const U32.Read: Read U32 = {
  read: func (value: U32) => return value + 1,
}
func generic (value: a): U32 where { Read a } => return Read.read value
func closed (value: U32): U32 => return Read.read value
"#,
            ),
            (
                "main.sq",
                r#"
import * as convert from "./convert"
type Wrapped is data = $Wrapped U32
func doubled (value: Wrapped): U32 => return case value of
  $Wrapped number => number * 2
const Wrapped.Read: convert.Read Wrapped = {
  read: func value => return doubled value,
}
func invoke (callback: Wrapped -> U32) -> (value: Wrapped): U32 => return callback value
io run (value: U32): U32 => return convert.generic ($Wrapped value) + convert.closed value
io as_value (value: U32): U32 => return invoke convert.Read.read ($Wrapped value)
"#,
            ),
        ],
        BuildOptions::default(),
    );
    let mut guest = guest(&client.build().unwrap());
    assert_eq!(call(&mut guest, "run", U32(42)), U32(127));
    assert_eq!(call(&mut guest, "as_value", U32(42)), U32(84));
}

#[test]
fn imported_and_qualified_traits_survive_retained_edits_errors_and_bundles() {
    let source = r#"
type Read a is trait = { read: a -> U32 }
type Action a = Unit -> a ! {| e}
const read: a -> U32 where { Read a } = func box => return Read.read box
const invoke = func (action: Action a) => return action ()
"#;
    let (project, mut client) = open_project(
        [
            ("contracts.sq", source),
            (
                "main.sq",
                r#"
import { Read, Action, invoke } from "./contracts"
import * as contracts from "./contracts"
type Box is data = $Box { value: U32 }
const Box.Read: Read Box = { read: func box => return box.value }
const local: a -> U32 where { Read a } = func box => return Read.read box
const qualified: a -> U32 where { contracts.Read a } = func box => return contracts.Read.read box
const call = func (action: Action U32) => return invoke action
io const answer = func () => return call (func () => return qualified ($Box { value: local ($Box { value: 42 }) }))
io const effectful = func (send: U32 -> U32 ! {Foreign}) => return call (func () => return send 41)
"#,
            ),
        ],
        no_prelude(),
    );
    let first = client.build().unwrap();
    first.assert_ok();
    let revision = client.revision();
    client.update(
        "contracts.sq",
        source.replace("read: a -> U32", "missing: a -> U32"),
    );
    assert!(!client.build().unwrap().ok);
    assert_eq!(client.revision(), revision);
    client.revert("contracts.sq");
    let restored = client.build().unwrap();
    assert_eq!(restored.wasm(), first.wasm());

    let bundle = project.path().join("dependencies.sqdep");
    dependency_bundle(client.entry(), &bundle, &["--prelude", "none"]);
    let mut bundled = project
        .open(
            "main.sq",
            BuildOptions {
                dependencies: Some(bundle),
                ..no_prelude()
            },
        )
        .unwrap();
    let built = bundled.build().unwrap();
    assert!(stat(&built, "cachedModules") > 0);
    assert_eq!(built.wasm(), restored.wasm());
    let mut guest = guest(&built);
    assert_eq!(call(&mut guest, "answer", Unit), U32(42));
    assert_eq!(
        guest
            .call_with_callback("effectful", |value| {
                let U32(value) = value else {
                    panic!("expected U32")
                };
                Ok(U32(value + 1))
            })
            .unwrap(),
        U32(42)
    );
}
