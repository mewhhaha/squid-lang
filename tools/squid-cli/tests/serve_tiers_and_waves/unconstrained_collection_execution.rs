use super::helpers::{build, guest, open, scalar};
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{TempProject, compile_and_run, compile_expected_failure};

const COUNT: &str = r###"const count = func xs => return do:
  let n = 0
  for x in xs:
    n := self + 1
  break n
"###;

#[test]
fn empty_elements_and_unused_data_parameters() {
    compile_and_run(
        &format!("{COUNT}io const create = func () => return count #[]\n"),
        &BuildOptions::default(),
        |guest, _| assert_eq!(scalar(guest, "create", ()), 0),
    );
    compile_and_run(
        &[
            COUNT,
            r###"type Box [a, b] is data = $A a | $B b
io const create = func () => return count #[] + count #[$A 1, $A 2] * 10
io const mixed = func () => return count #[$A 1, $B true]
"###,
        ]
        .concat(),
        &BuildOptions::default(),
        |guest, _| {
            assert_eq!(scalar(guest, "create", ()), 20);
            assert_eq!(scalar(guest, "mixed", ()), 2);
        },
    );
}

#[test]
#[ignore = "direct backend leaves unused callback type variables unresolved"]
fn staged_builders_reconcile_nested_callback_shapes() {
    compile_and_run(
        r###"type System [start, event, update, render] is data = $Start start | $Event event | $Update update | $Render render
type Builder system is data = $Builder (Array system)
const add = func stage => return func action => return func builder => return do:
  let $Builder systems = builder
  break $Builder #[...systems, stage action]
const build = func builder => return do:
  let $Builder systems = builder
  let n = 0
  for system in systems:
    case system of
      $Start run => run ()
      $Update run => run 1.0
      $Render run => do:
        let ignored = run () 1.0
        break ()
      _ => ()
    n := self + 1
  break n
io const create = func () => return do:
  let builder = $Builder #[]
  builder := add $Event (func (event: U32) => return ()) self
  builder := add $Start (func () => return ()) self
  break build builder
"###,
        &BuildOptions::default(),
        |guest, _| assert_eq!(scalar(guest, "create", ()), 2),
    );
}

#[test]
fn partial_collection_shapes_preserve_generic_reuse() {
    compile_and_run(
        &[
            COUNT,
            r###"const empty = #[]
const nothing = $Nothing
const result = func candidate => return Result.unwrap_or 0 candidate
io const create = func () => return count #[...empty, 1] + count #[...empty, 2.0] * 10
io const maybe = func () => return Maybe.unwrap_or 40 nothing + Maybe.unwrap_or 2 ($Some 2)
io const ok = func () => return result ($Ok 42)
io const error = func () => return result ($Err false)
"###,
        ]
        .concat(),
        &BuildOptions::default(),
        |guest, _| {
            for (name, expected) in [("create", 11), ("maybe", 42), ("ok", 42), ("error", 0)] {
                assert_eq!(scalar(guest, name, ()), expected, "{name}");
            }
        },
    );
}

#[test]
#[ignore = "direct backend reports entry_type before unresolved_type at this export"]
fn unresolved_dispatch_diagnostic() {
    compile_expected_failure(
        "io const answer = func () => return from 1\n",
        "unresolved_type",
    );
}

#[test]
fn partial_collection_shapes_survive_retained_concrete_edits() {
    let project = TempProject::new().unwrap();
    let mut retained = open(&project, BuildOptions::default());
    for (elements, expected) in [("", 0), ("1, 2", 2), ("1.0", 1), ("", 0)] {
        let source = format!("{COUNT}io const create = func () => return count #[{elements}]\n");
        retained.update("main.sq", &source);
        let result = build(&mut retained);
        let mut fresh = open(&project, BuildOptions::default());
        fresh.update("main.sq", source);
        assert_eq!(result.wasm(), build(&mut fresh).wasm());
        assert_eq!(scalar(&mut guest(&result), "create", ()), expected);
    }
}
