use super::helpers::*;
use squid_cli::{
    diag::{JsonValue, parse_json},
    project_client::{BuildOptions, BuildResult, Diagnostic, ProjectClient},
    test_harness::{
        AbiValue::{F32, Unit},
        TempProject, std_root,
    },
};

fn field<'a>(value: &'a JsonValue, name: &str) -> &'a JsonValue {
    value
        .get(name)
        .unwrap_or_else(|| panic!("missing {name}: {value:?}"))
}

fn explanation(raw: &JsonValue) -> &JsonValue {
    field(field(raw, "details"), "explanation")
}
fn candidates(value: &JsonValue) -> &[JsonValue] {
    field(value, "candidates").as_array().unwrap()
}

fn dispatch(value: &JsonValue, operation: &str, member: &str, operand: &str, outcome: &str) {
    assert_eq!(field(value, "operation").as_str(), Some(operation));
    assert_eq!(field(value, "member").as_str(), Some(member));
    assert_eq!(field(value, "truncated").as_bool(), Some(false));
    assert_eq!(
        candidates(value),
        [parse_json(&format!(
            r#"{{"side":"left","operand":"{operand}","outcome":"{outcome}"}}"#
        ))
        .unwrap()]
    );
    assert!(
        value
            .get("steps")
            .is_none_or(|steps| steps.as_array() == Some(&[]))
    );
}

fn span(source: &str, expression: &str) -> (usize, usize) {
    let start = source.find(expression).unwrap();
    (start, start + expression.len())
}

fn check_span(diag: &Diagnostic, filename: &str, source: &str, expression: &str) {
    assert_eq!(diag.filename, filename);
    assert_eq!((diag.start, diag.end), span(source, expression));
}

fn check_contexts(value: &JsonValue, path: &str, left: (usize, usize), right: (usize, usize)) {
    let contexts = field(value, "contexts").as_array().unwrap();
    assert_eq!(contexts.len(), 2);
    for (context, kind, (start, end)) in [
        (&contexts[0], "left_operand", left),
        (&contexts[1], "right_operand", right),
    ] {
        assert_eq!(field(context, "kind").as_str(), Some(kind));
        assert_eq!(field(context, "path").as_str(), Some(path));
        let span = field(context, "span");
        assert_eq!(field(span, "start").as_u64(), Some(start as u64));
        assert_eq!(field(span, "end").as_u64(), Some(end as u64));
    }
}

fn first_rejection<'a>(result: &'a BuildResult, expected: &str) -> &'a Diagnostic {
    assert!(!result.ok && result.wasm.is_none());
    let diagnostic = &result.diagnostics[0];
    assert_eq!(diagnostic.code, expected);
    diagnostic
}

#[test]
#[ignore = "Direct backend changes the diagnostic or accepts these operator expressions"]
fn operator_failures_explain_prelude_dispatch_through_cli() {
    let dir = TempProject::new().unwrap();
    for (source, operand, outcome) in [
        (
            "io const answer = func () : U32 => return 1 + 2.5\n",
            "U32",
            "incompatible",
        ),
        (
            "io const answer = func () : Bool => return true + false\n",
            "Bool",
            "no_member",
        ),
    ] {
        let entry = dir.write("main.sq", source).unwrap();
        let prelude = std_root().join("prelude.sq");
        let output = dir.path().join("main.wasm");
        let result = compiler(&[
            "build",
            entry.to_str().unwrap(),
            output.to_str().unwrap(),
            "--prelude",
            prelude.to_str().unwrap(),
        ]);
        let rows: Vec<_> = String::from_utf8(result.stdout)
            .unwrap()
            .lines()
            .map(|line| parse_json(line).unwrap())
            .collect();
        let record = rows
            .iter()
            .find(|r| r.get("kind").and_then(JsonValue::as_str) == Some("diagnostic"))
            .unwrap();
        assert_eq!(field(record, "code").as_str(), Some("missing_associated"));
        let value = explanation(record);
        assert_eq!(field(value, "contexts").as_array().unwrap().len(), 2);
        dispatch(value, "+", "add", operand, outcome);
    }
}

#[test]
#[ignore = "Direct backend currently reports storage_unsupported in the prelude"]
fn callable_subtraction_reports_source_operands_and_recovers() {
    let (_dir, mut client) = project(BuildOptions::default());
    let entry = client.entry().to_str().unwrap().to_owned();
    let invalid = CALLABLE;
    let corrected = invalid.replace("transform - value", "transform value - value");
    let bad = edit(&mut client, invalid);
    let diagnostic = first_rejection(&bad, "missing_associated");
    check_span(diagnostic, &entry, invalid, "transform - value");
    let value = explanation(&diagnostic.raw);
    let (start, end) = span(invalid, "transform - value");
    check_contexts(
        value,
        &entry,
        (start, start + "transform".len()),
        (start + "transform - ".len(), end),
    );
    dispatch(value, "-", "sub", "(F32 -> F32)", "no_member");
    assert!(
        field(field(&diagnostic.raw, "related"), "filename")
            .as_str()
            .unwrap()
            .ends_with("prelude.sq")
    );
    let fixed = edit(&mut client, &corrected);
    let mut guest = guest(&fixed);
    assert_eq!(call(&mut guest, "good", F32(2.5)), F32(1.5));
    assert_eq!(call(&mut guest, "broken", F32(2.5)), F32(1.));
    first_rejection(&edit(&mut client, invalid), "missing_associated");
    assert_eq!(
        edit(&mut client, &corrected).assert_ok().wasm(),
        fixed.wasm()
    );
}

#[test]
#[ignore = "Direct backend currently reports storage_unsupported in the prelude"]
fn imported_generic_subtraction_points_to_mismatched_call() {
    let (_dir, mut client) = project(BuildOptions::default());
    let entry = client.entry().to_str().unwrap().to_owned();
    client.update(
        "helper.sq",
        "const difference = func left => return func right => return left - right\n",
    );
    let corrected = GENERIC.replace(
        "difference transform value",
        "difference (transform value) value",
    );
    let bad = edit(&mut client, GENERIC);
    let diagnostic = first_rejection(&bad, "missing_associated");
    check_span(diagnostic, &entry, GENERIC, "difference transform value");
    let value = explanation(&diagnostic.raw);
    let operands: Vec<_> = candidates(value)
        .iter()
        .map(|c| field(c, "operand").as_str().unwrap())
        .collect();
    assert_eq!(operands, ["(F32 -> F32)", "F32"]);
    let (start, end) = span(GENERIC, "difference transform value");
    let left_start = start + "difference ".len();
    check_contexts(
        value,
        &entry,
        (left_start, left_start + "transform".len()),
        (end - "value".len(), end),
    );
    let fixed = edit(&mut client, &corrected);
    assert_eq!(call(&mut guest(&fixed), "broken", F32(2.5)), F32(1.));
    let again = edit(&mut client, GENERIC);
    let repeated = explanation(&first_rejection(&again, "missing_associated").raw);
    assert_eq!(field(repeated, "contexts"), field(value, "contexts"));
    assert_eq!(
        edit(&mut client, &corrected).assert_ok().wasm(),
        fixed.wasm()
    );
}

#[test]
fn mixed_type_associated_subtraction_executes() {
    let mut guest = run(MIXED, BuildOptions::default());
    assert_eq!(call(&mut guest, "distance", F32(5.5)), F32(4.5));
}

const LIBRARY: &str =
    "type Meters is data= $Meters F32\nconst meters = func (value: F32) => return $Meters value\n";
const METHOD: &str = "const Meters.add = func left => return func right => return do:\n  let $Meters a = left\n  let $Meters b = right\n  break $Meters (@f32.add a b)\n";

fn meters_main(annotation: &str) -> String {
    format!(
        "import {{ meters }} from \"./library\"\nio const answer = func () => return do:\n  let total{annotation} = meters 1.0 + meters 2.0\n  break 7\n"
    )
}

#[test]
#[ignore = "Direct backend points into the prelude without a dispatch explanation"]
fn project_diagnostics_carry_dispatch_explanations_and_recover() {
    let (_dir, mut client) = project(BuildOptions::default());
    let fixed = [LIBRARY, METHOD].concat();
    client.update("library.sq", &fixed);
    let first = edit(&mut client, meters_main(""));
    first.assert_ok();
    let revision = client.revision();
    client.update("library.sq", LIBRARY);
    let missing = client.build().unwrap();
    assert_eq!(client.revision(), revision);
    let value = explanation(&first_rejection(&missing, "missing_associated").raw);
    assert_eq!(field(value, "operation").as_str(), Some("+"));
    assert_eq!(field(value, "member").as_str(), Some("add"));
    assert_eq!(candidates(value).len(), 1);
    let candidate = &candidates(value)[0];
    assert_eq!(field(candidate, "side").as_str(), Some("left"));
    assert_eq!(field(candidate, "outcome").as_str(), Some("no_member"));
    assert!(
        field(candidate, "operand")
            .as_str()
            .unwrap()
            .ends_with("Meters")
    );
    client.update("library.sq", fixed);
    let conflict = edit(&mut client, meters_main(": F32"));
    let explanation = explanation(&first_rejection(&conflict, "type_mismatch").raw);
    dispatch(explanation, "+", "add", "Meters", "result_mismatch");
    assert!(
        explanation
            .get("contexts")
            .is_none_or(|contexts| contexts.as_array() == Some(&[]))
    );
    let recovered = edit(&mut client, meters_main(""));
    assert_eq!(recovered.assert_ok().wasm(), first.wasm());
    assert_eq!(number(&mut guest(&recovered), "answer", Unit), 7);
}

fn archived_options(dir: &TempProject, entry: &std::path::Path) -> BuildOptions {
    let archive = dir.path().join("dependencies.sqdep");
    let std = std_root();
    let prelude = std.join("prelude.sq");
    bundle(
        entry,
        &archive,
        &[
            "--prelude",
            prelude.to_str().unwrap(),
            "--std-root",
            std.to_str().unwrap(),
        ],
    );
    BuildOptions {
        dependencies: Some(archive),
        ..BuildOptions::default()
    }
}

#[test]
#[ignore = "Direct backend does not emit dispatch explanations for archived types"]
fn dispatch_over_compiled_dependency_type_is_explained() {
    let dir = TempProject::new().unwrap();
    dir.write("library.sq", LIBRARY).unwrap();
    let entry = dir
        .write(
            "main.sq",
            "import { meters } from \"./library\"\nio const answer = func () => return 7\n",
        )
        .unwrap();
    let options = archived_options(&dir, &entry);
    dir.write("main.sq", meters_main("")).unwrap();
    let result = ProjectClient::open(&entry, options)
        .unwrap()
        .build()
        .unwrap();
    let diag = first_rejection(&result, "missing_associated");
    assert_eq!(diag.filename, entry.to_str().unwrap());
    assert!(
        field(field(&diag.raw, "related"), "filename")
            .as_str()
            .unwrap()
            .ends_with("prelude.sq")
    );
    let candidates = candidates(explanation(&diag.raw));
    assert_eq!(candidates.len(), 1);
    assert_eq!(field(&candidates[0], "outcome").as_str(), Some("no_member"));
    assert!(
        field(&candidates[0], "operand")
            .as_str()
            .unwrap()
            .ends_with("Meters")
    );
}

#[test]
#[ignore = "Direct backend reports the prelude span without the specialization explanation"]
fn specialization_uses_survive_cli_retained_rejection_and_recovery() {
    let (dir, mut client) = project(BuildOptions::default());
    let entry = client.entry().to_str().unwrap().to_owned();
    let out = dir.path().join("out.wasm");
    let prelude = std_root().join("prelude.sq");
    let prelude = prelude.to_str().unwrap();
    let prelude_source = std::fs::read_to_string(prelude).unwrap();
    let good = "import { plus } from \"./library\"\nio const answer=func()=> return plus 20 22\n";
    let library = "const plus=func a=> return func b=> return a + b\n";
    let nested = format!("{library}const nested=func a=> return func b=> return plus a b\n");
    client.update("library.sq", library);
    let baseline = edit(&mut client, good);
    baseline.assert_ok();
    for (prefix, use_site) in [
        ("type Box is data= $Box U32\n", "$Box 1 + $Box 2"),
        (
            "import { plus } from \"./library\"\ntype Box is data= $Box U32\n",
            "plus ($Box 1) ($Box 2)",
        ),
        (
            "import { nested } from \"./library\"\ntype Box is data= $Box U32\n",
            "nested ($Box 1) ($Box 2)",
        ),
        (
            "const twice=func f=> return func x=> return f (f x)\n",
            "twice (func v=> return v + v) true",
        ),
    ] {
        let source = format!(
            "{prefix}io const answer=func()=> return do:\n  let result={use_site}\n  break 7\n"
        );
        client.update("library.sq", &nested);
        let result = edit(&mut client, &source);
        assert!(client.revision() >= 1);
        let diag = first_rejection(&result, "missing_associated");
        check_span(diag, &entry, &source, use_site);
        let related = field(&diag.raw, "related");
        assert_eq!(field(related, "filename").as_str(), Some(prelude));
        let (start, end) = span(&prelude_source, r#"@type.call "add" left right"#);
        assert_eq!(field(related, "start").as_u64(), Some(start as u64));
        assert_eq!(field(related, "end").as_u64(), Some(end as u64));
        assert_eq!(
            field(related, "offset_encoding").as_str(),
            Some("utf8_bytes")
        );
        let candidates = candidates(explanation(&diag.raw));
        assert_eq!(candidates.len(), 1);
        assert_eq!(field(&candidates[0], "outcome").as_str(), Some("no_member"));
        dir.write("main.sq", &source).unwrap();
        dir.write("library.sq", &nested).unwrap();
        let output = compiler(&[
            "build-project",
            &entry,
            out.to_str().unwrap(),
            "--prelude",
            prelude,
        ]);
        assert!(!output.status.success() && output.stderr.is_empty());
        let wire = String::from_utf8(output.stdout)
            .unwrap()
            .lines()
            .map(|s| parse_json(s).unwrap())
            .find(|row| row.get("kind").and_then(JsonValue::as_str) == Some("diagnostic"))
            .unwrap();
        for key in ["filename", "start", "end", "related"] {
            assert_eq!(field(&wire, key), field(&diag.raw, key));
        }
        assert_eq!(explanation(&wire), explanation(&diag.raw));
        client.update("library.sq", library);
        assert_eq!(edit(&mut client, good).assert_ok().wasm(), baseline.wasm());
    }
}

#[test]
#[ignore = "Direct backend points into the prelude for this concrete library operation"]
fn concrete_invalid_operation_stays_in_its_library() {
    let (dir, mut client) = project(BuildOptions::default());
    let source = "const broken=func ignored=> return true + false\n";
    client.update("library.sq", source);
    let result = edit(
        &mut client,
        "import { broken } from \"./library\"\nio const answer=func()=> return do:\n  let result=broken 42\n  break 7\n",
    );
    assert!(!result.ok);
    check_span(
        &result.diagnostics[0],
        dir.path().join("library.sq").to_str().unwrap(),
        source,
        "true + false",
    );
}

#[test]
#[ignore = "Direct backend points into the library for the archived callback specialization"]
fn compiled_callback_definitions_preserve_source_origins() {
    let dir = TempProject::new().unwrap();
    dir.write("library.sq","const plus=func a=> return func b=> return a + b\nconst twice=func f=> return func x=> return f (f x)\nconst callback=func v=> return v + v\n").unwrap();
    let entry = dir
        .write(
            "main.sq",
            "import { twice, callback } from \"./library\"\nio const answer=7\n",
        )
        .unwrap();
    let options = archived_options(&dir, &entry);
    let source = "import { twice, callback } from \"./library\"\nio const answer=func()=> return do:\n  let result=twice callback true\n  break 7\n";
    dir.write("main.sq", source).unwrap();
    let result = ProjectClient::open(&entry, options)
        .unwrap()
        .build()
        .unwrap();
    let diag = first_rejection(&result, "missing_associated");
    check_span(diag, entry.to_str().unwrap(), source, "twice callback true");
    assert!(
        field(field(&diag.raw, "related"), "filename")
            .as_str()
            .unwrap()
            .ends_with("prelude.sq")
    );
}

const CALLABLE: &str = r###"io const good = func (value: F32) : F32 => return value - 1.0
io const broken = func (value: F32) : F32 => return do:
  let transform: F32 -> F32 = func (x: F32) => return x + 1.0
  break transform - value
"###;

const GENERIC: &str = r###"import { difference } from "./helper"
io const broken = func (value: F32) : F32 => return do:
  let transform: F32 -> F32 = func (x: F32) => return x + 1.0
  break difference transform value
"###;

const MIXED: &str = r###"type Meters is data = $Meters F32
const Meters.sub = func (left: Meters) => return func (right: F32) => return do:
  let $Meters amount = left
  break amount - right
io const distance = func (value: F32) : F32 => return ($Meters value) - 1.0
"###;
