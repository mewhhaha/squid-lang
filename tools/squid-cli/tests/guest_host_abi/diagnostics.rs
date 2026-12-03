use crate::helpers::{array, field, number, string};
use squid_cli::diag::{JsonValue, byte_to_line_col, canonical_code};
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

    for (path, emitted) in [
        (
            "check/check.goose",
            &[
                "unknown_value",
                "unknown_record_field",
                "kernel_effectful",
                "entry_type",
            ][..],
        ),
        (
            "check/core.goose",
            &["spent_value", "aliased_update", "parallel_mutable_capture"][..],
        ),
        (
            "check/diagnostic_code.goose",
            &["type_mismatch", "no_entry"][..],
        ),
        (
            "reuse/project.goose",
            &["syntax_error", "lexical_error"][..],
        ),
        ("reuse/project_check.goose", &["duplicate_name"][..]),
    ] {
        let source = fs::read_to_string(root.join("compiler-goose/src").join(path)).unwrap();
        let (_, definition) = source.split_once("enum Code {").unwrap();
        let variants: BTreeSet<_> = definition
            .split_once('}')
            .unwrap()
            .0
            .split(',')
            .map(str::trim)
            .collect();
        for code in emitted {
            assert!(variants.contains(code), "{path}: missing {code}");
            assert!(
                listed.contains(canonical_code(code).as_str()),
                "{path}: no handbook topic for {code}"
            );
        }
    }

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
            "type Opt is data = $Some U32 | $Nothing\nio main (): Opt => return Some 1\n",
            "unknown_name",
            "Some",
            (2, 27),
            "`$Some`",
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
    for (file, build, source, code, old, new, blame, action) in [
        (
            "fn_simple.sq",
            false,
            "fn add (a: U32): U32 => return a + 1\n",
            "GPU_FRONTEND_SYNTAX_ERROR",
            "fn",
            "func",
            "start",
            None,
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
            "type Opt is data = $Some U32 | $Nothing\nfunc main (): Opt => return Some 1\n",
            "unknown_name",
            "Some",
            "$Some",
            "start",
            Some("$Some"),
        ),
        (
            "none_to_nothing.sq",
            false,
            "func main (): Maybe U32 => return None\n",
            "unknown_value",
            "None",
            "$Nothing",
            "start",
            None,
        ),
        (
            "typo_ident.sq",
            true,
            "func compute_total (x: U32): U32 => return x + 1\nio main (): U32 => return compute_totla 5\n",
            "unknown_value",
            "compute_totla",
            "compute_total",
            "start",
            None,
        ),
        (
            "dot_len.sq",
            true,
            "io main (): U32 =>\n  let xs = #[1, 2, 3]\n  return xs.len\n",
            "missing_member",
            "xs.len",
            "xs.length",
            "start",
            None,
        ),
        (
            "spent_whole_local.sq",
            true,
            "func consume (xs: own #[U32]): U32 => return xs.length\nio main (): U32 =>\n  let a = #[1, 2, 3]\n  let n = consume a\n  return n + a.length\n",
            "spent_value",
            "consume a",
            "consume a.copy",
            "origin_start",
            None,
        ),
        (
            "spent_field_projection.sq",
            true,
            "type Row = { xs: #[U32] }\nfunc fill (xs: own #[U32]): U32 => return xs.length\nio main (): U32 =>\n  let row: Row = { xs: #[1, 2, 3] }\n  let n = fill row.xs\n  return n + row.xs.length\n",
            "spent_value",
            "row.xs",
            "(row.xs.copy)",
            "origin_start",
            None,
        ),
        (
            "aliased_local_borrow.sq",
            true,
            "io main (): U32 =>\n  let a = #[1, 2, 3]\n  let b = a\n  a[0] := 99\n  return a[0] + b[0]\n",
            "aliased_update",
            "let b = a",
            "let b = a.copy",
            "origin_start",
            None,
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
            "result_not_owned.sq",
            true,
            "func pick (xs: #[U32]): #[U32] => return xs\nio main (): U32 => return (pick #[1, 2]).length\n",
            "result_not_owned",
            "xs",
            "xs.copy",
            "start",
            Some("xs.copy"),
        ),
    ] {
        let source = format!("// café 雪 🦑\n{source}");
        let path = project.write(file, &source).unwrap();
        let initial = invoke(&project, file, build, true);
        assert_eq!(initial.code, Some(1), "{initial:?}");
        let records = records(&initial);
        let diag = record(&records, "diagnostic");
        assert_eq!(string(diag, "code"), code, "{diag:?}");
        let start = number(diag, blame) as usize;
        assert_eq!(
            source.get(start..start + old.len()),
            Some(old),
            "{file}: {diag:?}"
        );
        let mut expected = source.clone();
        expected.replace_range(start..start + old.len(), new);
        if let Some(new_text) = action {
            let actions = code_actions(&project, &path, &source);
            let patched = actions.iter().filter_map(|action| {
                let edits = action
                    .get("edit")?
                    .get("changes")?
                    .as_object()?
                    .values()
                    .next()?
                    .as_array()?;
                if edits.len() != 1 || string(&edits[0], "newText") != new_text {
                    return None;
                }
                Some(apply_edit(&source, &edits[0]))
            });
            assert!(
                patched.into_iter().any(|text| text == expected),
                "{file}: {actions:?}"
            );
        }
        project.write(file, &expected).unwrap();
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
    use crate::helpers::guest;
    use squid_cli::test_harness::AbiValue;

    let project = TempProject::new().unwrap();
    let mut generator = guest("io generate (bytes: #[U32]): #[U32] => return bytes");
    let source = "type Shape is data = $Shape { width: U32 }\n";
    let generated = generator
        .call_text("generate", AbiValue::Text(source.into()))
        .unwrap();
    assert_eq!(generated, source);
    project.write("shape.sq", generated).unwrap();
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
        canonical_code(string(record(&output, "diagnostic"), "code")),
        "TYPE_MISMATCH"
    );
    project.write("lib.sq", format!("{import}func consume (xs: own #[U32]): U32 => return xs[0]\nfunc measure (s: Shape): U32 =>\n  let a = #[s.width]\n  let n = consume a\n  return @u32.add n a[0]\n")).unwrap();
    let run = invoke(&project, "lib.sq", false, false);
    assert_eq!(run.code, Some(1), "{run:?}");
    assert!(run.stderr.contains("[SPENT_VALUE]"), "{run:?}");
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
