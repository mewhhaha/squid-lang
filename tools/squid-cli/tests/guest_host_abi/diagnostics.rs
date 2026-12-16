use crate::helpers::{array, field, number, string};
use squid_cli::diag::{
    DIAGNOSTIC_CATALOG, JsonValue, byte_to_line_col, canonical_code, diagnostic_topic,
};
use squid_cli::test_harness::{CliOutput, TempProject, repo_root, run_squid};
use std::collections::BTreeSet;
use std::fs;

fn cli(args: &[&str]) -> CliOutput {
    run_squid(args).unwrap()
}

fn records(run: &CliOutput) -> Vec<JsonValue> {
    run.json_lines()
        .unwrap_or_else(|error| panic!("{error}: {run:?}"))
}

fn record<'a>(records: &'a [JsonValue], kind: &str) -> &'a JsonValue {
    records
        .iter()
        .find(|r| r.get("kind").and_then(JsonValue::as_str) == Some(kind))
        .unwrap_or_else(|| panic!("missing {kind} in {records:?}"))
}

fn heading_code(line: &str) -> Option<&str> {
    line.strip_prefix("## ").filter(|code| {
        !code.is_empty()
            && code
                .bytes()
                .all(|c| c.is_ascii_uppercase() || c.is_ascii_digit() || c == b'_')
    })
}

#[test]
fn cli_explain_catalog_matches_handbook_and_compiler_diagnostic_families() {
    let root = repo_root();
    let handbook = fs::read_to_string(root.join("skills/squid-diagnostics/SKILL.md")).unwrap();
    let headings: Vec<_> = handbook.lines().filter_map(heading_code).collect();
    let codes: BTreeSet<_> = headings.iter().copied().collect();
    assert_eq!(codes.len(), headings.len());
    assert_eq!(DIAGNOSTIC_CATALOG.len(), codes.len());
    assert_eq!(
        DIAGNOSTIC_CATALOG
            .iter()
            .map(|(code, _)| *code)
            .collect::<BTreeSet<_>>(),
        codes
    );
    let list = cli(&["explain", "--list"]);
    let listed: BTreeSet<_> = list
        .assert_ok()
        .stdout
        .lines()
        .skip(1)
        .map(|line| line.split_whitespace().next().unwrap())
        .collect();
    assert_eq!(listed, codes);
    for code in codes {
        let explain = cli(&["explain", code]);
        let text = &explain.assert_ok().stdout;
        assert_eq!(text.lines().next(), Some(format!("## {code}").as_str()));
        assert!(text.contains("**Cause:**"), "{code}: {text}");
    }

    let mut missing = Vec::new();
    for path in [
        "check/check.goose",
        "check/core.goose",
        "check/diagnostic_code.goose",
        "reuse/project.goose",
        "reuse/project_check.goose",
    ] {
        let source = fs::read_to_string(root.join("compiler-goose/src").join(path)).unwrap();
        let (_, definition) = source.split_once("enum Code").unwrap();
        let (_, variants) = definition.split_once('{').unwrap();
        let (variants, _) = variants.split_once('}').unwrap();
        for code in variants.split(',').map(str::trim).filter(|s| !s.is_empty()) {
            if diagnostic_topic(code).is_none_or(|topic| !listed.contains(topic)) {
                missing.push(format!("{path}: {code}"));
            }
        }
    }
    for raw in [
        "asset_import",
        "Io",
        "GPU_FRONTEND_SYNTAX_ERROR",
        "GPU_FRONTEND_MALFORMED_DELIMITER",
        "GPU_FRONTEND_LEXICAL_ERROR",
    ] {
        assert!(diagnostic_topic(raw).is_some(), "{raw}");
    }
    assert!(missing.is_empty(), "{missing:?}");

    for (raw, expected) in [
        ("unexpected_token", "SYNTAX_ERROR"),
        ("unmatched_delimiter", "UNMATCHED_DELIMITER"),
        ("spent_value", "SPENT_VALUE"),
        ("used_after_move", "SPENT_VALUE"),
        ("unknown_value", "UNKNOWN_VALUE"),
        ("unbound_identifier", "UNKNOWN_VALUE"),
        ("borrowed_mutation", "ALIASED_UPDATE"),
        ("missing_record_field", "UNKNOWN_RECORD_FIELD"),
    ] {
        assert_eq!(canonical_code(raw), expected);
    }
    assert!(
        cli(&["explain", "spent_value"])
            .assert_ok()
            .stdout
            .contains("a.copy")
    );
    let unknown = cli(&["explain", "DOES_NOT_EXIST"]);
    assert_eq!(unknown.code, Some(1));
    assert!(
        unknown
            .stderr
            .contains("Unknown diagnostic code: DOES_NOT_EXIST")
    );
}

#[test]
fn cli_guide_flags_topics_and_unknown_topics() {
    let cheatsheet = cli(&["guide", "--cheatsheet"]);
    assert!(
        cheatsheet
            .assert_ok()
            .stdout
            .contains("# Squid vNext Cheatsheet")
    );
    assert!(cheatsheet.stdout.contains("#[1, 2, 3]"));
    assert_eq!(
        cli(&["guide", "cheatsheet"]).assert_ok().stdout,
        cheatsheet.stdout
    );
    let idioms = cli(&["guide", "--idioms"]);
    assert!(idioms.assert_ok().stdout.contains("# Squid Idioms"));
    assert!(idioms.stdout.contains("Choosing the Right Collection"));
    assert_eq!(cli(&["guide", "idioms"]).assert_ok().stdout, idioms.stdout);
    let list = cli(&["guide", "--list"]);
    for item in [
        "--cheatsheet",
        "--idioms",
        "collections",
        "ownership",
        "operators",
    ] {
        assert!(list.assert_ok().stdout.contains(item));
    }
    assert_eq!(cli(&["guide", "--help"]).assert_ok().stdout, list.stdout);
    let ownership = cli(&["guide", "ownership"]);
    assert!(ownership.assert_ok().stdout.contains("Zero-Copy Ownership"));
    assert!(!ownership.stdout.contains("## 3. "));
    assert!(
        cli(&["guide", "OPERATORS"])
            .assert_ok()
            .stdout
            .contains("Backtick Infix")
    );
    let unknown = cli(&["guide", "does_not_exist"]);
    assert_eq!(unknown.code, Some(1));
    assert!(
        unknown
            .stderr
            .contains("Unknown guide topic: does_not_exist")
    );
}

#[test]
fn cli_diagnostic_columns_and_carets_use_unicode_scalars() {
    let project = TempProject::new().unwrap();
    let source = "io main (): U32 =>\n  // café ✓\n  return bad_name\n";
    let path = project.write("unicode.sq", source).unwrap();
    let args = ["check", path.to_str().unwrap()];
    let run = cli(&args);
    assert_eq!(run.code, Some(1));
    assert!(run.stderr.contains("[UNKNOWN_VALUE]"), "{run:?}");
    assert!(run.stderr.contains("unicode.sq:3:10"), "{run:?}");
    assert!(run.stderr.contains("3 |   return bad_name"), "{run:?}");
    assert!(
        run.stderr.contains("doc: squid explain UNKNOWN_VALUE"),
        "{run:?}"
    );
    let run = cli(&[args[0], args[1], "--json"]);
    let records = records(&run);
    let diagnostic = record(&records, "diagnostic");
    assert_eq!(
        number(diagnostic, "start") as usize,
        source.find("bad_name").unwrap()
    );
    assert_eq!(
        byte_to_line_col("雪 café\tbad", "雪 café\t".len()),
        (1, 8, 0, "雪 café\tbad".len())
    );
    assert_eq!(
        byte_to_line_col(source, number(diagnostic, "start") as usize).0,
        3
    );
}

fn invoke(project: &TempProject, file: &str, build: bool, json: bool) -> CliOutput {
    let source = project.path().join(file);
    let output = source.with_extension("wasm");
    let mut args = vec![
        if build { "build" } else { "check" },
        source.to_str().unwrap(),
    ];
    if build {
        args.extend(["-o", output.to_str().unwrap()]);
    }
    if json {
        args.push("--json");
    }
    cli(&args)
}

#[test]
fn cli_reports_compiler_codes_spans_and_ownership_origins() {
    let project = TempProject::new().unwrap();
    for (file, build, source, code, span, location, message) in [
        (
            "fn_keyword.sq",
            false,
            "fn add (a: U32) -> (b: U32): U32 => return a + b\n",
            "GPU_FRONTEND_SYNTAX_ERROR",
            "fn",
            (1, 1),
            "Unexpected an identifier",
        ),
        (
            "bare_list.sq",
            false,
            "io main (): #[U32] => return [1, 2, 3]\n",
            "unsupported_expression",
            "[1, 2, 3]",
            (1, 30),
            "array literals use",
        ),
        (
            "missing_dollar.sq",
            false,
            "type Opt is data = $Just U32 | $Nothing\nio main (): Opt => return Just 1\n",
            "unknown_name",
            "Just",
            (2, 27),
            "`$Just`",
        ),
        (
            "typo_name.sq",
            false,
            "func compute_total (x: U32): U32 => return x + 1\nio main (): U32 => return compute_totla 5\n",
            "unknown_value",
            "",
            (2, 27),
            "did you mean `compute_total`?",
        ),
        (
            "missing_field.sq",
            false,
            "type Pt = { x: U32, y: U32 }\nio main (): U32 =>\n  let p: Pt = { x: 1, y: 2 }\n  return p.z\n",
            "missing_member",
            "p.z",
            (4, 10),
            "no associated member",
        ),
        (
            "type_mismatch.sq",
            false,
            "io main (): U32 => return 1.5\n",
            "type_mismatch",
            "io main (): U32 => return 1.5",
            (1, 1),
            "F32; other side: U32",
        ),
        (
            "spent_value.sq",
            true,
            "func consume (xs: own #[U32]): U32 => return xs.length\nio main (): U32 =>\n  let a = #[1, 2, 3]\n  let n = consume a\n  return n + a.length\n",
            "spent_value",
            "a.length",
            (5, 14),
            "was given away",
        ),
        (
            "aliased_update.sq",
            true,
            "io main (): U32 =>\n  let a = #[1, 2, 3]\n  let b = a\n  a[0] := 99\n  return a[0] + b[0]\n",
            "aliased_update",
            "a[0] := 99",
            (4, 3),
            "may still observe",
        ),
        (
            "param_update.sq",
            true,
            "func bad (a: #[U32]): #[U32] =>\n  a[0] := 99\n  return a\nio main (): U32 => return (bad #[1, 2])[0]\n",
            "aliased_update",
            "a[0] := 99",
            (2, 3),
            "may still observe",
        ),
        (
            "unhandled_effect.sq",
            true,
            "type Clock is effect = { now: Unit -> U32 }\nio main (): U32 =>\n  use t <- Clock.now ()\n  return t\n",
            "entry_type",
            "use t <- Clock.now ()\n  return t\n",
            (3, 3),
            "unhandled: Clock.now",
        ),
    ] {
        project.write(file, source).unwrap();
        let run = invoke(&project, file, build, true);
        assert_eq!(run.code, Some(1), "{run:?}");
        let records = records(&run);
        let diagnostic = record(&records, "diagnostic");
        assert_eq!(string(diagnostic, "code"), code, "{diagnostic:?}");
        let start = number(diagnostic, "start") as usize;
        let end = number(diagnostic, "end") as usize;
        assert_eq!(&source[start..end], span);
        let (line, col, ..) = byte_to_line_col(source, start);
        assert_eq!((line, col), location, "{file}");
        assert!(
            string(diagnostic, "message").contains(message),
            "{diagnostic:?}"
        );
        assert_eq!(
            field(record(&records, "compilation"), "success").as_bool(),
            Some(false)
        );
        let rendered = invoke(&project, file, build, false);
        assert_eq!(rendered.code, Some(1));
        assert!(
            rendered.stderr.contains(&format!("{file}:{line}:{col}")),
            "{rendered:?}"
        );
        assert!(
            rendered
                .stderr
                .contains(&format!("[{}]", canonical_code(code))),
            "{rendered:?}"
        );
        assert!(!project.path().join(file).with_extension("wasm").exists());

        let origin = match file {
            "spent_value.sq" => "consume a",
            "aliased_update.sq" => "let b = a",
            "param_update.sq" => "(a: #[U32])",
            _ => "",
        };
        if !origin.is_empty() {
            let start = number(diagnostic, "origin_start") as usize;
            let end = number(diagnostic, "origin_end") as usize;
            assert_eq!(&source[start..end], origin);
        }
        if file == "missing_field.sq" {
            let details = field(field(diagnostic, "details"), "explanation");
            assert_eq!(string(details, "member"), "z");
            assert_eq!(
                string(&array(details, "candidates")[0], "operand"),
                "{ x: U32, y: U32 }"
            );
        }
    }
}

#[test]
fn compiler_diagnostic_edits_replay_and_native_quick_fixes_compile() {
    let project = TempProject::new().unwrap();
    for (file, build, source, code, old, new, blame, new_text) in [
        (
            "fn_simple.sq",
            false,
            "fn add (a: U32): U32 => return a + 1\n",
            "GPU_FRONTEND_SYNTAX_ERROR",
            "fn",
            "func",
            "start",
            Some("func"),
        ),
        (
            "bare_list.sq",
            true,
            "io main (): #[U32] => return [1, 2, 3]\n",
            "unsupported_expression",
            "[1, 2, 3]",
            "#[1, 2, 3]",
            "start",
            Some("#"),
        ),
        (
            "missing_dollar.sq",
            false,
            "type Opt is data = $Just U32 | $Nothing\nfunc main (): Opt => return Just 1\n",
            "unknown_name",
            "Just",
            "$Just",
            "start",
            Some("$Just"),
        ),
        (
            "none_to_nothing.sq",
            false,
            "func main (): Maybe U32 => return None\n",
            "unknown_value",
            "None",
            "$Nothing",
            "start",
            Some("$Nothing"),
        ),
        (
            "typo_ident.sq",
            true,
            "func compute_total (x: U32): U32 => return x + 1\nio main (): U32 => return compute_totla 5\n",
            "unknown_value",
            "compute_totla",
            "compute_total",
            "start",
            Some("compute_total"),
        ),
        (
            "dot_len.sq",
            true,
            "io main (): U32 =>\n  let xs = #[1, 2, 3]\n  return xs.len\n",
            "missing_member",
            "xs.len",
            "xs.length",
            "start",
            Some("length"),
        ),
        (
            "spent_whole_local.sq",
            true,
            "func consume (xs: own #[U32]): U32 => return xs.length\nio main (): U32 =>\n  let a = #[1, 2, 3]\n  let n = consume a\n  return n + a.length\n",
            "spent_value",
            "consume a",
            "consume a.copy",
            "origin_start",
            Some(".copy"),
        ),
        (
            "spent_field_projection.sq",
            true,
            "type Row = { xs: #[U32] }\nfunc fill (xs: own #[U32]): U32 => return xs.length\nio main (): U32 =>\n  let row: Row = { xs: #[1, 2, 3] }\n  let n = fill row.xs\n  return n + row.xs.length\n",
            "spent_value",
            "row.xs",
            "(row.xs.copy)",
            "origin_start",
            Some("(row.xs.copy)"),
        ),
        (
            "aliased_local_borrow.sq",
            true,
            "io main (): U32 =>\n  let a = #[1, 2, 3]\n  let b = a\n  a[0] := 99\n  return a[0] + b[0]\n",
            "aliased_update",
            "let b = a",
            "let b = a.copy",
            "origin_start",
            Some(".copy"),
        ),
        (
            "aliased_nested_param.sq",
            true,
            "func f (xs: #[(U32, U32)]): #[(U32, U32)] =>\n  if xs.length > 0:\n    xs[0] := (1, 2)\n  return xs\nio main (): U32 =>\n  let out = f #[(0, 0)]\n  let (a, b) = out.at 0\n  return a + b\n",
            "aliased_update",
            "(xs: #[(U32, U32)])",
            "(xs: own #[(U32, U32)])",
            "origin_start",
            Some("own "),
        ),
        (
            "own_argument_param.sq",
            true,
            "func consume (xs: own #[U32]): #[U32] => return xs\nfunc forward (xs: #[U32]): #[U32] => return consume xs\nio main (): U32 => return (forward #[1, 2]).length\n",
            "own_argument",
            "(xs: #[U32])",
            "(xs: own #[U32])",
            "origin_start",
            Some("own "),
        ),
        (
            "result_record.sq",
            true,
            "type Box is data = $Box { rows: #[U32] }\nfunc duplicate (b: Box): Box => b\nio main (): U32 => (duplicate ($Box { rows: #[1] })).rows.length\n",
            "result_not_owned",
            "b",
            "@copy b",
            "start",
            Some("@copy b"),
        ),
        (
            "result_not_owned.sq",
            true,
            "func pick (xs: #[U32]): #[U32] => return xs\nio main (): U32 => return (pick #[1, 2]).length\n",
            "result_not_owned",
            "xs",
            "@copy xs",
            "start",
            Some("@copy xs"),
        ),
    ] {
        let source = format!("// café 雪 🦑\n{source}");
        let path = project.write(file, &source).unwrap();
        let initial = invoke(&project, file, build, true);
        assert_eq!(initial.code, Some(1), "{initial:?}");
        let records = records(&initial);
        let diag = record(&records, "diagnostic");
        assert_eq!(string(diag, "code"), code, "{diag:?}");
        let repairs = array(diag, "quickFixes");
        assert_eq!(repairs.len(), 1, "{file}: {diag:?}");
        assert_eq!(field(&repairs[0], "complete").as_bool(), Some(true));
        assert_eq!(
            repairs[0].get("newText").and_then(JsonValue::as_str),
            new_text
        );
        if file == "spent_field_projection.sq" {
            assert_eq!(number(field(diag, "primarySpan"), "line"), 7);
            assert_eq!(number(&array(diag, "related")[0], "line"), 6);
            assert!(string(diag, "fix").contains("(row.xs.copy)"));
        }
        let start = number(diag, blame) as usize;
        assert_eq!(
            source.get(start..start + old.len()),
            Some(old),
            "{file}: {diag:?}"
        );
        let mut expected = source.clone();
        expected.replace_range(start..start + old.len(), new);
        let actions = code_actions(&project, &path, &source);
        let patched = actions
            .iter()
            .filter_map(|action| {
                let edits = action
                    .get("edit")?
                    .get("changes")?
                    .as_object()?
                    .values()
                    .next()?
                    .as_array()?;
                if edits.len() != 1 || string(&edits[0], "newText") != new_text.unwrap() {
                    return None;
                }
                Some(apply_edit(&source, &edits[0]))
            })
            .find(|text| *text == expected);
        let patched = patched.unwrap_or_else(|| panic!("{file}: {actions:?}"));
        project.write(file, &patched).unwrap();
        invoke(&project, file, build, true).assert_ok();
    }

    let rust_style = "fn add (a: U32, b: U32) -> U32 { return a + b }\n";
    let path = project.write("rust_fn.sq", rust_style).unwrap();
    let run = invoke(&project, "rust_fn.sq", false, true);
    assert_eq!(run.code, Some(1), "{run:?}");
    assert!(
        code_actions(&project, &path, rust_style)
            .iter()
            .all(|action| string(action, "kind") != "quickfix")
    );
}

#[test]
fn match_completion_edits_apply_and_type_check() {
    let project = TempProject::new().unwrap();
    project
        .write("choices.sq", "pub type Choice is data = $On Bool | $Off | $Later\n")
        .unwrap();
    for (name, source, title, inserted) in [
        (
            "variants.sq",
            "import * as choices from \"./choices\"\nfunc select (v: choices.Choice): U32 => case v of\n  $choices.On true => 1\n  $choices.Off => 0\n",
            "Add missing match arms",
            "\n  $choices.On _ => @todo\n  $choices.Later => @todo",
        ),
        (
            "bool_guard.sq",
            "func select (v: Bool): U32 => case v of\n  true if v => 1\n",
            "Add missing match arms",
            "\n  false => @todo\n  true => @todo",
        ),
        (
            "string_domain.sq",
            "func select (v: \"on\" | \"off\"): U32 => case v of\n  \"on\" => 1\n",
            "Add missing match arms",
            "\n  \"off\" => @todo",
        ),
        (
            "int_domain.sq",
            "func select (v: 1..=3): U32 => case v of\n  1..=2 => 1\n",
            "Add missing match arms",
            "\n  3 => @todo",
        ),
        (
            "catch_all.sq",
            "func select (v: U32): U32 =>\r\n  let value = case v of\r\n    0 => 1 // Keep this comment\r\n  return value\r\n",
            "Add catch-all arm",
            "\r\n    x => @todo",
        ),
        (
            "multiple_columns.sq",
            "func select (v: U32) -> (b: Bool): U32 => case v, b of\n  0, true => 1",
            "Add catch-all arm",
            "\n  x, _ => @todo",
        ),
    ] {
        let path = project.write(name, source).unwrap();
        let initial = invoke(&project, name, false, true);
        assert_eq!(initial.code, Some(1), "{initial:?}");
        let initial_records = records(&initial);
        let diag = record(&initial_records, "diagnostic");
        assert_eq!(string(diag, "code"), "non_exhaustive_match", "{diag:?}");
        let actions = code_actions(&project, &path, source);
        let action = actions
            .iter()
            .find(|action| string(action, "title") == title)
            .unwrap_or_else(|| panic!("{name}: {actions:?}; diagnostic: {diag:?}"));
        let edits = field(field(action, "edit"), "changes")
            .as_object()
            .unwrap()
            .values()
            .next()
            .unwrap()
            .as_array()
            .unwrap();
        assert_eq!(edits.len(), 1);
        assert_eq!(string(&edits[0], "newText"), inserted);
        let patched = apply_edit(source, &edits[0]);
        project.write(name, &patched).unwrap();
        invoke(&project, name, false, true).assert_ok();
    }
}

fn apply_edit(source: &str, edit: &JsonValue) -> String {
    let byte_offset = |position: &JsonValue| {
        let wanted_line = number(position, "line") as usize;
        let wanted_col = number(position, "character") as usize;
        let start: usize = source
            .split_inclusive('\n')
            .take(wanted_line)
            .map(str::len)
            .sum();
        let mut col = 0;
        for (i, ch) in source[start..].char_indices() {
            if col == wanted_col {
                return start + i;
            }
            col += ch.len_utf16();
            assert!(ch != '\n' && col <= wanted_col, "{position:?}");
        }
        assert_eq!(col, wanted_col);
        source.len()
    };
    let range = field(edit, "range");
    let mut patched = source.to_owned();
    patched.replace_range(
        byte_offset(field(range, "start"))..byte_offset(field(range, "end")),
        string(edit, "newText"),
    );
    patched
}

fn code_actions(project: &TempProject, path: &std::path::Path, source: &str) -> Vec<JsonValue> {
    use squid_cli::diag::{json_escape, parse_json};
    use squid_cli::test_harness::squid_command;
    use std::{io::Write, process::Stdio};
    // The test project and fixture names contain no characters requiring URI escaping.
    let uri = json_escape(&format!("file://{}", path.display()));
    let root = json_escape(&format!("file://{}", project.path().display()));
    let text = json_escape(source);
    let lines = source.lines().count();
    let requests = [
        format!(
            r#"{{"jsonrpc":"2.0","id":1,"method":"initialize","params":{{"rootUri":{root}}}}}"#
        ),
        format!(
            r#"{{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{{"textDocument":{{"uri":{uri},"languageId":"squid","version":1,"text":{text}}}}}}}"#
        ),
        format!(
            r#"{{"jsonrpc":"2.0","id":2,"method":"textDocument/codeAction","params":{{"textDocument":{{"uri":{uri}}},"range":{{"start":{{"line":0,"character":0}},"end":{{"line":{lines},"character":0}}}},"context":{{"diagnostics":[]}}}}}}"#
        ),
        r#"{"jsonrpc":"2.0","id":3,"method":"shutdown","params":null}"#.into(),
        r#"{"jsonrpc":"2.0","method":"exit"}"#.into(),
    ];
    let mut child = squid_command()
        .arg("lsp")
        .current_dir(project.path())
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    {
        let mut stdin = child.stdin.take().unwrap();
        for body in requests {
            write!(stdin, "Content-Length: {}\r\n\r\n{body}", body.len()).unwrap();
        }
    }
    let output: CliOutput = child.wait_with_output().unwrap().into();
    let mut incoming = output.assert_ok().stdout.as_str();
    while !incoming.is_empty() {
        let (header, bytes) = incoming.split_once("\r\n\r\n").unwrap();
        let size: usize = header
            .strip_prefix("Content-Length: ")
            .unwrap()
            .parse()
            .unwrap();
        let (body, remaining) = bytes.split_at(size);
        let message = parse_json(body).unwrap();
        if message.get("id").and_then(JsonValue::as_u64) == Some(2) {
            return array(&message, "result").to_vec();
        }
        incoming = remaining;
    }
    panic!("missing codeAction reply: {output:?}");
}

#[test]
fn check_handles_generated_library_sources_and_reports_type_and_ownership_errors() {
    let project = TempProject::new().unwrap();
    project
        .write(
            "squid.json",
            r#"{"generators":[{"module":"shape","input":"shape.txt","generator":"generator.sq"}]}"#,
        )
        .unwrap();
    project
        .write(
            "generator.sq",
            "io generate (bytes: #[U32]): #[U32] => return bytes\n",
        )
        .unwrap();
    project
        .write("shape.txt", "type Shape is data = $Shape { width: U32 }\n")
        .unwrap();
    let import = "import { Shape } from \"./shape\"\n";
    project
        .write(
            "lib.sq",
            format!("{import}func measure (s: Shape): U32 => return s.width\n"),
        )
        .unwrap();
    let text = invoke(&project, "lib.sq", false, false);
    assert!(text.assert_ok().stdout.contains("checked"), "{text:?}");
    let run = invoke(&project, "lib.sq", false, true);
    let output = records(run.assert_ok());
    assert_eq!(output.len(), 1);
    let compiled = record(&output, "compilation");
    assert_eq!(field(compiled, "success").as_bool(), Some(true));
    assert_eq!(string(compiled, "stage"), "check-project");
    assert_eq!(number(compiled, "wasm_bytes"), 0);

    project
        .write(
            "lib.sq",
            format!("{import}func measure (s: Shape): F32 => return s.width\n"),
        )
        .unwrap();
    let run = invoke(&project, "lib.sq", false, true);
    assert_eq!(run.code, Some(1), "{run:?}");
    let output = records(&run);
    assert_eq!(
        string(record(&output, "diagnostic"), "canonicalCode"),
        "TYPE_MISMATCH"
    );
    assert_eq!(number(record(&output, "diagnostic"), "schemaVersion"), 1);
    project.write("lib.sq", format!("{import}func consume (xs: own #[U32]): U32 => return xs[0]\nfunc measure (s: Shape): U32 =>\n  let a = #[s.width]\n  let n = consume a\n  return @u32.add n a[0]\n")).unwrap();
    let run = invoke(&project, "lib.sq", false, false);
    assert_eq!(run.code, Some(1), "{run:?}");
    assert!(run.stderr.contains("[SPENT_VALUE]"), "{run:?}");

    project
        .write(
            "shape.txt",
            "type Shape is data = $Shape { width: U32 }\nfunc invalid (): U32 => return 1.5\n",
        )
        .unwrap();
    project
        .write(
            "lib.sq",
            format!("{import}func measure (s: Shape): U32 => return s.width\n"),
        )
        .unwrap();
    let run = invoke(&project, "lib.sq", false, true);
    assert_eq!(run.code, Some(1), "{run:?}");
    let output = records(&run);
    let diagnostic = record(&output, "diagnostic");
    assert_eq!(
        string(field(diagnostic, "provenance"), "phase"),
        "generated_source"
    );
    assert!(string(diagnostic, "virtual_source").contains("func invalid"));
    assert_eq!(number(field(diagnostic, "primarySpan"), "line"), 2);
    assert!(!project.path().join("shape.sq").exists());
    let run = invoke(&project, "lib.sq", false, false);
    assert!(
        run.stderr
            .contains("from shape.txt via generator.sq (stage0 generated_source)"),
        "{run:?}"
    );
}

#[test]
fn positive_examples_in_guides_and_diagnostic_handbook_compile() {
    let project = TempProject::new().unwrap();
    for (doc, count, handbook) in [
        ("CHEATSHEET.md", 4, false),
        ("IDIOMS.md", 7, false),
        ("skills/squid-diagnostics/SKILL.md", 15, true),
    ] {
        let content = fs::read_to_string(repo_root().join(doc)).unwrap();
        let snippets: Vec<_> = content
            .split("```squid\n")
            .skip(1)
            .filter_map(|text| {
                let (block, _) = text.split_once("```")?;
                if !handbook {
                    return Some(block);
                }
                let (_, after) = block.split_once("// After\n")?;
                let after = after.trim();
                let starts_module = [
                    "type ",
                    "func ",
                    "const ",
                    "import ",
                    "io ",
                    "#kernel ",
                    "#process ",
                ]
                .iter()
                .any(|prefix| after.starts_with(prefix));
                starts_module.then_some(after)
            })
            .collect();
        assert!(snippets.len() >= count, "{doc}: {}", snippets.len());
        for (index, source) in snippets.into_iter().enumerate() {
            let filename = format!("snippet_{index}.sq");
            project.write(&filename, source).unwrap();
            let run = invoke(&project, &filename, false, false);
            assert!(
                run.status.success(),
                "{doc} block {index}\n{source}\n{run:?}"
            );
        }
    }
}

#[test]
fn diagnostics_distinguish_record_members_kernel_effects_and_raw_io_types() {
    let project = TempProject::new().unwrap();
    for (file, source, expected) in [
        (
            "projected_method.sq",
            "type Data = { items: U32 }\nfunc reset (own v) =>\n  v.items := self.truncate 0\n  return v\nio run (n: U32): U32 =>\n  let v: Data = { items: n }\n  v := reset v\n  return v.items\n",
            "requires `.truncate` on `U32`",
        ),
        (
            "non_contiguous.sq",
            "type Data = { items: ~[U32] }\nfunc total (xs: &[U32]): U32 => xs.length\nfunc size v => total &v.items[..]\nio run (n: U32): U32 =>\n  let v: Data = { items: ~[n] }\n  return size v\n",
            "requires a contiguous array or view",
        ),
    ] {
        project.write(file, source).unwrap();
        let run = invoke(&project, file, false, true);
        assert_eq!(run.code, Some(1), "{run:?}");
        assert!(run.stdout.contains(expected), "{run:?}");
    }
    for (file, source, expected) in [
        (
            "record_field.sq",
            "type Pt = { x: U32, y: U32 }\nio main () =>\n  let p: Pt = { x: 1, z: 2 }\n  return p.x\n",
            "TYPE_MISMATCH",
        ),
        (
            "record_len.sq",
            "type Pt = { x: U32, y: U32 }\nio main () =>\n  let p: Pt = { x: 1, y: 2 }\n  return p.len\n",
            "MISSING_MEMBER",
        ),
        (
            "kernel_effect.sq",
            "type Clock is effect = { now: Unit -> U32 }\n#kernel func step (x: U32): U32 =>\n  use t <- Clock.now ()\n  return x + t\n",
            "KERNEL_EFFECTFUL",
        ),
        (
            "invalid_io.sq",
            "type Packet = { x: U32, y: U32 }\nio main (packet: Packet): U32 => return packet.x\n",
            "ENTRY_TYPE",
        ),
    ] {
        let path = project.write(file, source).unwrap();
        let run = invoke(&project, file, file == "invalid_io.sq", true);
        assert_eq!(run.code, Some(1), "{run:?}");
        let records = records(&run);
        let diag = record(&records, "diagnostic");
        assert_eq!(canonical_code(string(diag, "code")), expected, "{diag:?}");
        if file == "record_len.sq" {
            let details = field(field(diag, "details"), "explanation");
            assert_eq!(string(details, "member"), "len");
            assert_eq!(
                string(&array(details, "candidates")[0], "operand"),
                "{ x: U32, y: U32 }"
            );
            let actions = code_actions(&project, &path, source);
            assert!(
                actions
                    .iter()
                    .all(|action| !string(action, "title").contains(".length")),
                "{actions:?}"
            );
        }
    }

    let kernel = cli(&["explain", "KERNEL_EFFECTFUL"]);
    assert!(
        kernel
            .assert_ok()
            .stdout
            .contains("must be completely pure")
    );
    let entry = cli(&["explain", "ENTRY_TYPE"]);
    assert!(entry.assert_ok().stdout.contains("#[U32]"));
    assert!(entry.stdout.contains("#kernel"));
    let alias = cli(&["explain", "ALIASED_UPDATE"]);
    assert!(alias.assert_ok().stdout.contains("handler"));
}

#[test]
fn diagnostic_json_keeps_source_locations_documentation_and_repairs() {
    let project = TempProject::new().unwrap();
    project
        .write("type.sq", "io main (): U32 => return 1.5\n")
        .unwrap();
    let run = invoke(&project, "type.sq", false, true);
    assert_eq!(run.code, Some(1));
    let output = records(&run);
    let diag = record(&output, "diagnostic");
    assert_eq!(number(diag, "schemaVersion"), 1);
    assert_eq!(string(diag, "severity"), "error");
    assert_eq!(string(diag, "rawCode"), "type_mismatch");
    assert_eq!(string(diag, "canonicalCode"), "TYPE_MISMATCH");
    assert_eq!(string(diag, "scope"), "io main");
    assert_eq!(number(field(diag, "primarySpan"), "line"), 1);
    assert!(number(field(diag, "primarySpan"), "col") >= 1);
    assert_eq!(string(diag, "docRef"), "squid explain TYPE_MISMATCH");
    assert!(!string(diag, "headline").is_empty());
    assert!(array(diag, "quickFixes").is_empty());
    assert!(array(diag, "related").is_empty());
    assert_eq!(
        field(record(&output, "compilation"), "success").as_bool(),
        Some(false)
    );

    let related_file = project
        .write("caller.sq", "import a\nlet x = generated ()\n")
        .unwrap();
    let raw = squid_cli::diag::parse_json(&format!(
        r#"{{"kind":"diagnostic","filename":"/virtual/shape.sq","start":28,"end":31,"code":"type_mismatch","message":"Types do not match","virtual_source":{},"provenance":{{"stage":"stage0","phase":"generated_source","input":"shape.txt","generator":"generator.sq"}},"related":{{"filename":{},"start":10,"end":15}}}}"#,
        squid_cli::diag::json_escape("func generated (): U32 => return 1.5\n"),
        squid_cli::diag::json_escape(related_file.to_str().unwrap()),
    )).unwrap();
    let enriched = squid_cli::diag::enrich_diagnostic(&raw).unwrap();
    let related = &array(&enriched, "related")[0];
    assert_eq!(number(related, "line"), 2);
    assert_eq!(number(related, "col"), 2);
    assert_eq!(string(related, "filename"), related_file.to_str().unwrap());
    assert_eq!(number(field(&enriched, "primarySpan"), "line"), 1);
    let records = squid_cli::diag::parse_compiler_diagnostics(&raw.to_json());
    let rendered = squid_cli::diag::format_diagnostics(&records);
    assert!(rendered.contains("func generated (): U32 => return 1.5"));
    assert!(rendered.contains("from shape.txt via generator.sq (stage0 generated_source)"));
    assert!(rendered.contains(&format!("note: related at {}:2:2", related_file.display())));
}

#[test]
fn diagnostic_advice_respects_record_fields_effects_and_string_types() {
    use squid_cli::diag::{enrich_diagnostic, humanize_token, json_escape, parse_json};
    for (token, text) in [
        ("kw_func", "'func'"),
        ("fat_arrow", "'=>'"),
        ("colon_equal", "':='"),
        ("eof", "end of file"),
    ] {
        assert_eq!(humanize_token(token), text);
    }
    for (code, source, extras, expected, excluded) in [
        (
            "unknown_record_field",
            "p.z",
            "",
            &["declared"][..],
            ".length",
        ),
        (
            "missing_member",
            "p.len",
            r#","details":{"explanation":{"member":"len","candidates":[{"operand":"{ x: U32, y: U32 }"}]}}"#,
            &["Available fields", "x", "y"][..],
            ".length",
        ),
        (
            "kernel_effectful",
            "#kernel func k (): U32 => return 0",
            "",
            &["pure"][..],
            "`use`",
        ),
        (
            "unknown_value",
            "str",
            "",
            &["`String`", "`Text`"][..],
            "#[U8]",
        ),
        (
            "unsupported_type",
            "str",
            "",
            &["`String`", "`Text`"][..],
            "#[U8]",
        ),
        (
            "entry_type",
            "io",
            "",
            &["#[U32]", "#kernel"][..],
            "handler",
        ),
        (
            "aliased_update",
            "xs[0] := 9",
            r#","origin_kind":"aliased""#,
            &["`handler`"][..],
            "let b =",
        ),
        (
            "own_argument",
            "let q = deque.empty ()\nq := self.push_back key\nconsume q",
            r#","origin_kind":"weakened","origin_start":43,"origin_end":46"#,
            &["Container lost deep ownership", "`key`", "line 2", "`@copy key`"][..],
            "Return a copy",
        ),
        (
            "result_not_owned",
            "let q = deque.empty ()\nq := self.push_back key\nreturn q",
            r#","origin_kind":"weakened","origin_start":43,"origin_end":46"#,
            &["Container lost deep ownership", "`key`", "line 2", "deep copy"][..],
            "q.copy",
        ),
        (
            "own_argument",
            "let view = &xs[..]\nconsume xs",
            r#","origin_kind":"borrowed","origin_start":0,"origin_end":18"#,
            &["borrowed at line 1", "let view = &xs[..]"][..],
            "Return a copy",
        ),
        (
            "own_argument",
            "let alias = xs\nconsume xs",
            r#","origin_kind":"aliased","origin_start":0,"origin_end":14"#,
            &["aliased at line 1", "let alias = xs"][..],
            "Return a copy",
        ),
    ] {
        let raw = parse_json(&format!(
            r#"{{"filename":"fixture.sq","code":"{code}","start":0,"end":{},"message":"fixture","virtual_source":{}{extras}}}"#,
            source.len(), json_escape(source),
        )).unwrap();
        let diag = enrich_diagnostic(&raw).unwrap();
        let fix = string(&diag, "fix");
        assert!(expected.iter().all(|text| fix.contains(text)), "{diag:?}");
        assert!(!fix.contains(excluded), "{diag:?}");
        assert!(array(&diag, "quickFixes").is_empty(), "{diag:?}");
    }
}
