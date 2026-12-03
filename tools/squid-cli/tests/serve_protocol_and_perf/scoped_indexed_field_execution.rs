use super::helpers::words;
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{AbiValue::U32, GuestInstance, TempProject};

const SOURCE: &str = r###"
type Mode is data = $Play | $Edit
type Editor is data = $Editor {mode: Mode, counter: U32, nested: {mode: Mode}}
const set_mode_rows = func (own xs) => return do:
  if 0 < @array.length xs:
    xs[0].mode := $Edit
  return xs
const set_mode = func (own access) => return do:
  access.editor := set_mode_rows self
  return access
const toggle_rows = func (own xs) => return do:
  if 0 < @array.length xs:
    xs[0].mode := case self of
      $Play => $Edit
      $Edit => $Play
  return xs
const toggle = func (own access) => return do:
  access.editor := toggle_rows self
  return access
const increment_rows = func (own xs) => return do:
  if 0 < @array.length xs:
    xs[0].counter := self + 1
  return xs
const increment = func (own access) => return do:
  access.editor := increment_rows self
  return access
const nested_rows = func (own xs) => return do:
  if 0 < @array.length xs:
    xs[0].nested.mode := $Edit
  return xs
const nested = func (own access) => return do:
  access.inner.editor := nested_rows self
  return access
const number = func (mode: Mode): U32 => return case mode of
  $Play => 0
  $Edit => 1
io const run = func (count: U32): Array U32 => return do:
  let state = {editor: #[$Editor {mode: $Play, counter: 0, nested: {mode: $Play}}]}
  state := set_mode state
  for index in 0 .. count:
    state := toggle state
    state := increment state
  let done = nested {inner: state}
  let ed = done.inner.editor
  if 0 < @array.length ed:
    return #[number ed[0].mode, ed[0].counter, number ed[0].nested.mode, ed[0].counter]
  return #[]
"###;

#[test]
fn indexed_fields_keep_element_types_and_source_proofs() {
    let project = TempProject::new().unwrap();
    project.write("main.sq", SOURCE).unwrap();
    project
        .write(
            "tokens.sq",
            include_str!("../../../../compiler-goose/tests/fixtures/scoped-opaque/tokens.sq"),
        )
        .unwrap();
    let mut client = project.open("main.sq", BuildOptions::default()).unwrap();
    let first = client.build().unwrap();
    let mut guest = GuestInstance::new(first.wasm()).unwrap();
    for n in [0, 1, 2, 7, 32, 129] {
        assert_eq!(
            guest.call("run", U32(n)).unwrap(),
            words([1 - n % 2, n, 1, n])
        );
    }
    for (imports, body, code) in [
        (
            "",
            r###"const invalid = func access => return do:
  access.editor[0].mode := 7
io const rejected = func (): U32 => return do:
  let editor: Array Editor = #[$Editor {mode: $Play, counter: 0, nested: {mode: $Play}}]
  invalid {editor}
  return 0
"###,
            "type_mismatch",
        ),
        (
            "",
            r###"const invalid = func access => return do:
  access.editor[0].counter := true
io const rejected = func (): U32 => return do:
  let editor: Array Editor = #[$Editor {mode: $Play, counter: 0, nested: {mode: $Play}}]
  invalid {editor}
  return 0
"###,
            "type_mismatch",
        ),
        (
            r###"import * as token from "./tokens"
"###,
            r###"const invalid = func access => return do:
  access.tokens[0].region := 99
io const rejected = func (): U32 => return do:
  let tokens = #[token.make () 1 2 3 4]
  invalid {tokens}
  return 0
"###,
            "private_access",
        ),
    ] {
        client.update("main.sq", format!("{imports}{SOURCE}{body}"));
        let rejected = client.build().unwrap();
        assert!(!rejected.ok);
        assert_eq!(rejected.diagnostics[0].code, code);
        assert!(rejected.wasm.is_none());
    }
    client.revert("main.sq");
    assert_eq!(client.build().unwrap().wasm(), first.wasm());
}
