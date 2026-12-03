use super::helpers::*;
use std::fmt::Write as _;

fn state_diamond(parametric: bool) {
    let mut source = "type Cell a is data = $Cell a\n".to_owned();
    source.push_str(if parametric {
        "const f_0 = func (witness: Cell a) : Cell a => return @state.get witness\n"
    } else {
        "const f_0 = func ignored => return @state.get ($Cell 0)\n"
    });
    for i in 1..=12 {
        let prev = i - 1;
        writeln!(source, "const f_{i} = func witness => return do:\n  use ignored <- f_{prev} witness\n  break f_{prev} witness").unwrap();
    }
    source.push_str("const factory = do:\n  break f_12\nio const integer = func (value: U32) : U32 => return do:\n");
    let (integer, floating, result_ty, state) = if parametric {
        ("($Cell 0)", "($Cell 0.0)", "F32", "value")
    } else {
        ("value", "value", "U32", "42")
    };
    writeln!(source, "  let (_, $Cell result) = @state.run ($Cell value) (func () => return factory {integer})\n  break result\nio const floating = func (value: F32) : {result_ty} => return do:\n  let (_, $Cell result) = @state.run ($Cell {state}) (func () => return factory {floating})\n  break result").unwrap();
    compile_and_run(&source, &BuildOptions::default(), |guest, _| {
        for value in [0, 37, u32::MAX] {
            assert_eq!(call(guest, "integer", U32(value)), U32(value));
        }
        for value in [0.0, 1.25, -2.5] {
            assert_eq!(
                call(guest, "floating", F32(value)),
                if parametric { F32(value) } else { U32(42) }
            );
        }
    });
}

#[test]
fn closed_state_witness_diamond() {
    state_diamond(false);
}

#[test]
fn parametric_state_witness_heads() {
    state_diamond(true);
}

#[test]
fn inferred_graph_preserves_result_witnesses_through_diamonds_imports_and_failed_edits() {
    let source = |double, invalid| {
        let body = if invalid {
            "value + true"
        } else if double {
            r#"@type.call "add" value value"#
        } else {
            "value"
        };
        let mut source = format!("const f_0 = func value => return {body}");
        for i in 1..=4 {
            let prev = i - 1;
            write!(
                source,
                "\nconst f_{i} = func value => return f_{prev} (f_{prev} value)"
            )
            .unwrap();
        }
        source
            + r#"
const first = func value => return value.first
type Box a is data = $Box a
const factory = do:
  break f_4
const Box.from = func value => return $Box (factory value)
"#
    };
    let options = BuildOptions::default();
    let (project, mut retained) = open_project(
        [
            (
                "main.sq",
                r#"
import * as library from "./library"
const from = func value => return @type.result "from" value
io const integer = func (value: U32) => return do:
  let $library.Box result: library.Box U32 = from (library.first ({first: value}))
  break result
io const floating = func (value: F32) => return do:
  let $library.Box result: library.Box F32 = from (library.first ({first: value}))
  break result
"#,
            ),
            ("library.sq", &source(true, false)),
        ],
        options.clone(),
    );
    for (double, invalid) in [(true, false), (false, false), (true, true), (true, false)] {
        let edited = source(double, invalid);
        let files = [("library.sq", edited.as_str())];
        let current = overlay(&mut retained, &files);
        let mut fresh = project.open("main.sq", options.clone()).unwrap();
        let reference = overlay(&mut fresh, &files);
        assert_same_build(&current, &reference);
        assert_eq!(current.ok, !invalid, "{:?}", current.diagnostics);
        if current.ok {
            let mut guest = guest(&current);
            let factor = if double { 65536 } else { 1 };
            assert_eq!(call(&mut guest, "integer", U32(37)), U32(37 * factor));
            assert_eq!(
                call(&mut guest, "floating", F32(1.5)),
                F32(1.5 * factor as f32)
            );
        }
    }
}

#[test]
fn summary_jobs_execute_deep_chains_and_shared_diamonds() {
    for (depth, parameter, result, diamond, increment) in [
        (1000, "(x: U32)", " : U32", false, 1001),
        (300, "x", "", false, 301),
        (16, "x", "", true, 65536),
    ] {
        let mut source = format!("const f_0 = func {parameter}{result} => return x + 1\n");
        for i in 1..=depth {
            let prev = i - 1;
            let body = if diamond {
                format!("f_{prev} (f_{prev} x)")
            } else {
                format!("f_{prev} x + 1")
            };
            writeln!(
                source,
                "const f_{i} = func {parameter}{result} => return {body}"
            )
            .unwrap();
        }
        writeln!(
            source,
            "io const main = func (x: U32) : U32 => return f_{depth} x"
        )
        .unwrap();
        compile_and_run(&source, &BuildOptions::default(), |guest, _| {
            assert_eq!(call(guest, "main", U32(7)), U32(7 + increment));
            assert_eq!(call(guest, "main", U32(u32::MAX)), U32(increment - 1));
        });
    }
}

#[test]
fn parametric_callbacks_retain_captures_and_effects() {
    compile_and_run(
        r#"
effect Read: Unit -> U32
const apply = func callback => return func value => return callback value
const compose = func outer => return func inner => return func value => return outer (inner value)
const plus = func amount => return func value => return @u32.add amount value
const reading = func () => return apply (func () => return Read ()) ()
io const integer = func (value: U32) => return apply (compose (plus 2) (plus 3)) value
io const floating = func (value: F32) => return apply (func item => return @f32.add item 0.5) value
io const answer = func (value: U32) => return do @effect.provider Read (func () => return value):
  use result <- reading ()
  break @u32.add result 5
"#,
        &no_prelude(),
        |guest, _| {
            for value in [0, 37, u32::MAX] {
                for name in ["integer", "answer"] {
                    assert_eq!(call(guest, name, U32(value)), U32(value.wrapping_add(5)));
                }
            }
            assert_eq!(call(guest, "floating", F32(1.5)), F32(2.0));
        },
    );
}

fn chain(leaf: &str, depth: u32) -> String {
    let mut source = format!("{leaf}\n");
    for i in 1..=depth {
        writeln!(
            source,
            "const f_{i} = func value => return f_{} value",
            i - 1
        )
        .unwrap();
    }
    source
}

fn failed_summary(operator: bool) {
    let (leaf, argument, result_ty) = if operator {
        (
            "const f_0 = func value => return value + value",
            "true",
            "Bool",
        )
    } else {
        (
            "const f_0 = func value => return @u32.add value true",
            "0",
            "U32",
        )
    };
    let project = TempProject::new().unwrap();
    let mut diagnostics = Vec::new();
    for depth in [0, 300] {
        let invocation = format!("f_{depth} {argument}");
        let mut source = chain(leaf, depth);
        writeln!(
            source,
            "io const answer = func () : {result_ty} => return {invocation}"
        )
        .unwrap();
        let entry = project.write("main.sq", &source).unwrap();
        let output = std::process::Command::new(squidc_bin())
            .arg("build")
            .arg(entry)
            .arg(project.path().join("main.wasm"))
            .arg("--prelude")
            .arg(std_root().join("prelude.sq"))
            .output()
            .unwrap();
        assert!(!output.status.success());
        let stdout = std::str::from_utf8(&output.stdout).unwrap();
        let records: Vec<_> = stdout
            .lines()
            .map(|line| parse_json(line).unwrap())
            .collect();
        let mut errors: Vec<_> = records
            .iter()
            .filter(|r| r.get("kind").and_then(JsonValue::as_str) == Some("diagnostic"))
            .cloned()
            .collect();
        assert!(
            !errors.is_empty(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        assert!(
            errors
                .iter()
                .all(|r| field(r, "code").as_str() != Some("constant_fuel"))
        );
        let compilation = records
            .iter()
            .find(|r| r.get("kind").and_then(JsonValue::as_str) == Some("compilation"))
            .unwrap();
        let memory = field(compilation, "memory");
        let expected = if field(memory, "coverage").as_str() == Some("unavailable") {
            JsonValue::Null
        } else {
            0u64.into()
        };
        assert_eq!(field(memory, "live_bytes"), &expected);
        if operator {
            assert_eq!(errors.len(), 1);
            let start = source.rfind(&invocation).unwrap();
            let error = &mut errors[0];
            assert_eq!(field(error, "code").as_str(), Some("missing_associated"));
            assert_eq!(field(error, "start").as_u64(), Some(start as u64));
            assert_eq!(
                field(error, "end").as_u64(),
                Some((start + invocation.len()) as u64)
            );
            assert_eq!(
                field(field(error, "related"), "filename").as_str(),
                std_root().join("prelude.sq").to_str()
            );
            let JsonValue::Object(fields) = error else {
                unreachable!()
            };
            for key in ["start", "end"] {
                fields.insert(key.into(), 0u64.into());
            }
        }
        diagnostics.push(errors);
    }
    assert_eq!(diagnostics[0], diagnostics[1]);
}

#[test]
#[ignore = "The original direct-backend case lacks the related prelude location"]
fn failed_operator_summary_retains_leaf_diagnostic() {
    failed_summary(true);
}

#[test]
fn failed_intrinsic_summary_retains_leaf_diagnostic() {
    failed_summary(false);
}

#[test]
fn summary_jobs_survive_dependency_edits_and_failed_revision_recovery() {
    let source = |value| {
        chain(
            &format!("const f_0 = func value => return @u32.add value {value}"),
            300,
        ) + "const apply = func callback => return func value => return callback value\nconst callback = func value => return apply f_300 value\n"
    };
    let main = "import { callback } from \"./library\"\nio const answer = func (value: U32) => return callback value\n";
    let (project, mut producer) = open_project(
        [("main.sq", main), ("library.sq", &source("1"))],
        no_prelude(),
    );
    let bundle = project.path().join("library.sqdep");
    dependency_bundle(producer.entry(), &bundle, &["--prelude", "none"]);
    let expected = producer.build().unwrap();
    let mut retained = project
        .open(
            "main.sq",
            BuildOptions {
                dependencies: Some(bundle),
                ..no_prelude()
            },
        )
        .unwrap();
    assert_eq!(retained.build().unwrap().wasm(), expected.wasm());
    for (value, answer) in [("2", Some(42)), ("true", None), ("1", Some(41))] {
        let edited = source(value);
        let files = [("library.sq", edited.as_str())];
        let current = overlay(&mut retained, &files);
        let mut fresh = project.open("main.sq", no_prelude()).unwrap();
        assert_same_build(&current, &overlay(&mut fresh, &files));
        if let Some(answer) = answer {
            assert_eq!(call(&mut guest(&current), "answer", U32(40)), U32(answer));
        }
    }
}

#[test]
#[ignore = "The original written predicate case is pending the traits redesign"]
fn written_predicate_summaries_preserve_witnesses_through_imports_and_recovery() {
    let source = |double| {
        let body = if double {
            r#"@type.call "add" value value"#
        } else {
            "value"
        };
        chain(
            &format!(
                r#"const f_0: a -> a where {{ associated "add" a a a }} = func value => return {body}"#
            ),
            128,
        ) + "const first: a -> b where { field \"first\" a b } = func value => return value.first\n"
            + r#"type Box a is data = $Box a
const Box.read: Box a -> b where { field "first" a b } = func box => return case box of
  $Box value => first value
const Box.twice: Box a -> Box a where { associated "add" a a a } = func box => return case box of
  $Box value => $Box (f_128 value)
const Box.add: Box a -> Box a -> Box a where { associated "add" a a a } = func left => return func right => return case left, right of
  $Box value, $Box other => $Box (f_128 value)
const Box.from: a -> Box a where { associated "add" a a a } = func value => return $Box (f_128 value)
const integer_factory: U32 -> U32 = do:
  break f_128
const floating_factory: F32 -> F32 = do:
  break f_128
"#
    };
    let program = |invalid| {
        let argument = if invalid { "true" } else { "{first: value}" };
        let integer = format!(
            "io const integer = func (value: U32) => return case ($library.Box (($library.Box ({argument})).read)).twice of\n  $library.Box result => result\n"
        );
        "import * as library from \"./library\"\nconst add = func left => return func right => return @type.call \"add\" left right\nconst from = func value => return @type.result \"from\" value\n".to_owned() + &integer + r#"io const floating = func (value: F32) => return case ($library.Box (($library.Box ({first: value})).read)).twice of
  $library.Box result => result
io const associated = func (value: U32) => return case add ($library.Box value) ($library.Box value) of
  $library.Box result => result
io const constructed = func (value: F32) => return do:
  let $library.Box result: library.Box F32 = from value
  break result
io const integer_factory = func (value: U32) => return library.integer_factory value
io const floating_factory = func (value: F32) => return library.floating_factory value
"#
    };
    let options = BuildOptions {
        std_root: None,
        ..BuildOptions::default()
    };
    let (project, mut producer) = open_project(
        [("main.sq", &program(false)), ("library.sq", &source(true))],
        options.clone(),
    );
    let bundle = project.path().join("library.sqdep");
    dependency_bundle(
        producer.entry(),
        &bundle,
        &["--prelude", std_root().join("prelude.sq").to_str().unwrap()],
    );
    let initial = producer.build().unwrap();
    let mut retained = project
        .open(
            "main.sq",
            BuildOptions {
                dependencies: Some(bundle),
                ..options.clone()
            },
        )
        .unwrap();
    assert_eq!(retained.build().unwrap().wasm(), initial.wasm());
    for (double, invalid) in [(false, false), (true, true), (true, false)] {
        let library = source(double);
        let main = program(invalid);
        let files = [("library.sq", library.as_str()), ("main.sq", main.as_str())];
        let current = overlay(&mut retained, &files);
        let mut fresh = project.open("main.sq", options.clone()).unwrap();
        assert_same_build(&current, &overlay(&mut fresh, &files));
        assert_eq!(current.ok, !invalid);
        if current.ok {
            let mut guest = guest(&current);
            let factor = if double { 2 } else { 1 };
            assert_eq!(
                call(&mut guest, "integer", U32(u32::MAX)),
                U32(u32::MAX.wrapping_mul(factor))
            );
            for name in ["floating", "constructed", "floating_factory"] {
                assert_eq!(call(&mut guest, name, F32(1.25)), F32(1.25 * factor as f32));
            }
            for name in ["associated", "integer_factory"] {
                assert_eq!(call(&mut guest, name, U32(21)), U32(21 * factor));
            }
        }
    }
}
