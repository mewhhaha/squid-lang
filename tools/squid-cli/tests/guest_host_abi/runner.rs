use crate::helpers::{array, build, field, guest, leb, name, number, with_custom};
use squid_cli::diag::{JsonValue, byte_to_line_col, parse_json};
use squid_cli::test_harness::{
    AbiValue, BuildOptions, CliOutput, CompilerMode, GuestInstance, TempProject, run_squid,
    squid_command,
};
use squid_cli::wasm_abi::{
    TEST_REPORT_MAGIC, TEST_REPORT_VERSION, TRAP_SITE_OFFSET, TestKind, TrapKind,
    decode_test_report, parse_test_metadata, parse_trap_metadata,
};

const ASCII_FAILURE: [&str; 5] = [
    "arithmetic / addition",
    "integer sum",
    "values differ",
    "42",
    "41",
];

fn packet(passed: u32, failures: &[[&str; 5]]) -> Vec<u32> {
    let mut words = vec![
        TEST_REPORT_MAGIC,
        TEST_REPORT_VERSION,
        passed,
        failures.len() as u32,
    ];
    for failure in failures {
        for text in failure {
            words.push(text.chars().count() as u32);
            words.extend(text.chars().map(u32::from));
        }
    }
    words
}

#[test]
fn btst_v1_preserves_multiple_failures_and_unicode_scalars() {
    assert_eq!(TEST_REPORT_MAGIC, 1112822612);
    assert_eq!(TEST_REPORT_VERSION, 1);
    let failures = [ASCII_FAILURE, ["λ", "誕生日🎂", "Zażółć", "😀🪷", ""]];
    let report = decode_test_report(&packet(12, &failures)).unwrap();
    assert_eq!(
        (report.passed, report.failed, report.failures.len()),
        (12, 2, 2)
    );
    for (failure, expected) in report.failures.iter().zip(failures) {
        assert_eq!(
            [
                &*failure.group,
                &failure.label,
                &failure.message,
                &failure.expected,
                &failure.actual
            ],
            expected
        );
    }
}

#[test]
fn btst_v1_rejects_malformed_headers_records_and_trailing_words() {
    let words = packet(0, &[ASCII_FAILURE]);
    for scalar in [0xd800, 0xdfff, 0x11_0000, u32::MAX] {
        let invalid = [words[0], 1, 0, 1, 1, scalar, 0, 0, 0, 0];
        assert!(
            decode_test_report(&invalid)
                .unwrap_err()
                .contains("Unicode scalar")
        );
    }
    assert!(decode_test_report(&[words[0], 1, 0, u32::MAX]).is_err());
    let mut bad_magic = words.clone();
    bad_magic[0] = 0;
    let mut bad_version = words.clone();
    bad_version[1] = 2;
    let mut trailing = words.clone();
    trailing.push(0);
    for (malformed, expected) in [
        (&words[..3], "truncated"),
        (&words[..words.len() - 1], "truncated"),
        (&bad_magic, "magic"),
        (&bad_version, "version"),
        (&trailing, "trailing"),
    ] {
        let error = decode_test_report(malformed).unwrap_err();
        assert!(error.contains(expected), "{error}");
    }
}

#[test]
fn test_metadata_keeps_order_kind_utf8_and_u32_lines() {
    let display = "check 🌱".repeat(24);
    let payload = [
        vec![1, 2, 0],
        name("generated_check"),
        name(&display),
        name("prüfung.sq"),
        leb(128),
        vec![1],
        name("generated_trap"),
        name("trap"),
        name("é.sq"),
        leb(u32::MAX),
    ]
    .concat();
    let entries = parse_test_metadata(&with_custom("squid:tests", &[&payload]))
        .unwrap()
        .unwrap();
    let fields = entries
        .iter()
        .map(|test| {
            (
                test.kind,
                &*test.export_name,
                &*test.display_name,
                &*test.filename,
                test.line,
            )
        })
        .collect::<Vec<_>>();
    assert_eq!(
        fields,
        [
            (
                TestKind::Check,
                "generated_check",
                display.as_str(),
                "prüfung.sq",
                128
            ),
            (TestKind::Trap, "generated_trap", "trap", "é.sq", u32::MAX),
        ]
    );
    assert!(
        parse_test_metadata(&with_custom("squid:tests", &[]))
            .unwrap()
            .is_none()
    );
    assert!(
        parse_test_metadata(&with_custom("squid:tests", &[&[1, 0]]))
            .unwrap()
            .unwrap()
            .is_empty()
    );
}

#[test]
fn test_metadata_rejects_malformed_sections() {
    for (payload, message) in [
        (&[][..], "truncated"),
        (&[2, 0], "version"),
        (&[1, 1], "truncated"),
        (&[1, 1, 2, 0, 0, 0, 0], "kind"),
        (&[1, 1, 0, 8, 0, 0, 0], "truncated"),
        (&[1, 1, 0, 1, 0xff, 0, 0, 0], "UTF-8"),
        (&[1, 0, 1], "trailing"),
        (&[1, 128, 128, 128, 128, 16], "LEB128"),
        (&[1, 128, 0], "overlong"),
        (&[1, 1, 0, 0, 0, 0, 128, 0], "overlong"),
    ] {
        let error = parse_test_metadata(&with_custom("squid:tests", &[payload])).unwrap_err();
        assert!(
            error.contains(message)
                || message == "truncated" && error == "unexpected end of section",
            "{error}"
        );
    }
    assert!(
        parse_test_metadata(&with_custom("squid:tests", &[&[1, 0], &[1, 0]]))
            .unwrap_err()
            .contains("duplicate")
    );
}

fn trap_record(kind: u8, unit: u32, start: u32, end: u32, message: &[u8]) -> Vec<u8> {
    let mut bytes = vec![kind];
    for v in [unit, start, end, message.len() as u32] {
        bytes.extend(v.to_le_bytes());
    }
    bytes.extend(message);
    bytes
}

#[test]
fn trap_metadata_round_trips_and_rejects_malformed_sections() {
    assert_eq!(TRAP_SITE_OFFSET, 772);
    let empty = &[1, 0, 0, 0, 0];
    for sections in [&[][..], &[empty.as_slice()][..]] {
        assert!(
            parse_trap_metadata(&with_custom("squid:traps", sections))
                .unwrap()
                .is_empty()
        );
    }
    let payload = [
        vec![1, 3, 0, 0, 0],
        trap_record(1, 1, 10, 42, "audit: lost receipt 🧾".as_bytes()),
        trap_record(2, 2, 50, 55, b"index out of bounds"),
        trap_record(3, 3, 0, 0, b""),
    ]
    .concat();
    let entries = parse_trap_metadata(&with_custom("squid:traps", &[&payload])).unwrap();
    let fields: Vec<_> = entries
        .iter()
        .map(|t| (t.kind, t.unit, t.start, t.end, &*t.message))
        .collect();
    assert_eq!(
        fields,
        [
            (TrapKind::Panic, 1, 10, 42, "audit: lost receipt 🧾"),
            (TrapKind::Bounds, 2, 50, 55, "index out of bounds"),
            (TrapKind::Unreachable, 3, 0, 0, ""),
        ]
    );
    assert_eq!(entries[0].formatted(), "panic: audit: lost receipt 🧾");
    assert_eq!(entries[1].formatted(), "bounds error: index out of bounds");
    assert_eq!(entries[2].formatted(), "unreachable");
    for (kind, message, expected) in [
        (TrapKind::Panic, "", "panic"),
        (TrapKind::Bounds, "", "index out of bounds"),
        (
            TrapKind::Unreachable,
            "impossible branch",
            "unreachable: impossible branch",
        ),
    ] {
        let mut entry = entries[0].clone();
        entry.kind = kind;
        entry.message = message.into();
        assert_eq!(entry.formatted(), expected);
    }

    let header = [1, 1, 0, 0, 0];
    let mut short_text = trap_record(1, 1, 0, 0, b"ABCD");
    short_text.truncate(short_text.len() - 2);
    for (payload, message) in [
        (vec![], "truncated"),
        (vec![1, 0, 0], "truncated"),
        (vec![2, 0, 0, 0, 0], "version"),
        (header.to_vec(), "truncated"),
        (payload[..14].to_vec(), "truncated"),
        (
            [header.to_vec(), trap_record(0, 1, 0, 0, b"")].concat(),
            "kind",
        ),
        (
            [header.to_vec(), trap_record(4, 1, 0, 0, b"")].concat(),
            "kind",
        ),
        ([header.to_vec(), short_text].concat(), "truncated"),
        (
            [header.to_vec(), trap_record(1, 1, 0, 0, &[0xff])].concat(),
            "UTF-8",
        ),
        (vec![1, 0, 0, 0, 0, 0], "trailing"),
    ] {
        let error = parse_trap_metadata(&with_custom("squid:traps", &[&payload])).unwrap_err();
        assert!(
            error.contains(message)
                || message == "truncated" && error == "unexpected end of section",
            "{error}"
        );
    }
    assert!(
        parse_trap_metadata(&with_custom("squid:traps", &[empty, empty]))
            .unwrap_err()
            .contains("duplicate")
    );
}

const UNIT: &str = "io test_unit (): Unit => return ()\n";

fn run_in(project: &TempProject, args: &[&str]) -> CliOutput {
    squid_command()
        .current_dir(project.path())
        .arg("test")
        .args(args)
        .output()
        .unwrap()
        .into()
}

fn summary(run: &CliOutput, exit: i32, totals: [u64; 6]) -> JsonValue {
    assert_eq!(run.code, Some(exit), "{run:?}");
    let report = parse_json(&run.stdout).unwrap_or_else(|error| panic!("{error}: {run:?}"));
    assert_eq!(field(&report, "success").as_bool(), Some(exit == 0));
    assert_eq!(
        [
            "modulesPassed",
            "modulesFailed",
            "testsPassed",
            "testsFailed",
            "assertionsPassed",
            "assertionsFailed"
        ]
        .map(|key| number(&report, key)),
        totals,
        "{report:?}"
    );
    report
}

#[test]
fn cli_directory_discovery_selects_first_class_tests_and_rejections() {
    let project = TempProject::new().unwrap();
    for (path, source) in [
        ("src/plain.sq", "test \"check\" => true\n"),
        ("src/trap.sq", "test expect_trap \"trap\" => 1 / 0\n"),
        (
            "src/tagged.sq",
            "import * as test from \"std/test\"\n@[test.suite]\ntest \"tagged\":\n  use test.eq \"tagged assertion\" 42 42\n",
        ),
        (
            "src/inline.sq",
            "import * as test from \"std/test\"\n@[test.suite] test expect_trap \"inline\" => @panic \"inline expected\"\n",
        ),
        (
            "src/reject.sq",
            "// rejects: unknown_value\nconst value = missing\n",
        ),
        (
            "src/helper.sq",
            "const test = \"helper\"\n// test \"comment\" => true\n",
        ),
    ] {
        project.write(path, source).unwrap();
    }
    let result = run_in(&project, &["src", "--jobs", "1"]);
    assert!(
        result
            .assert_ok()
            .stdout
            .contains("5 modules passed, 0 failed"),
        "{result:?}"
    );
    for file in ["inline", "plain", "reject", "tagged", "trap"] {
        assert!(
            result.stdout.contains(&format!("src/{file}.sq")),
            "{result:?}"
        );
    }
    assert!(!result.stdout.contains("helper.sq"));
    let explicit = run_in(&project, &["src/helper.sq", "--json"]);
    let report = summary(&explicit, 1, [0, 1, 0, 1, 0, 1]);
    let failure = array(&report, "failures")[0].as_str().unwrap();
    assert!(
        failure.contains("src/helper.sq") && failure.contains("NO_ENTRY"),
        "{failure}"
    );
}

#[test]
fn cli_runs_unit_bool_btst_and_expected_traps() {
    let project = TempProject::new().unwrap();
    let words = |words: Vec<u32>| {
        words
            .iter()
            .map(u32::to_string)
            .collect::<Vec<_>>()
            .join(", ")
    };
    project
        .write(
            "checks.sq",
            format!(
                r#"
{UNIT}
io test_true (): Bool => return true
io test_false (): Bool => return false
io test_report_ok (): #[U32] => return #[{}]
io test_report_bad (): #[U32] => return #[{}]
io test_empty_report (): #[U32] => return #[]
io test_traps (): Unit => return @panic "check failed"
io test_argument (value: U32): U32 => return value
io const test_scalar = 12
io test_return (): U32 => return 4
io trap_divide (): U32 => return @u32.div 1 0
io trap_returns (): U32 => return 42
"#,
                words(packet(3, &[])),
                words(packet(2, &[ASCII_FAILURE]))
            ),
        )
        .unwrap();
    let report = summary(
        &run_in(
            &project,
            &["checks.sq", "--json", "--jobs", "2", "--release"],
        ),
        1,
        [0, 1, 4, 7, 8, 6],
    );
    assert_eq!(number(&report, "jobs"), 2);
    for expected in [
        "arithmetic / addition / integer sum: values differ",
        "expected: 42",
        "actual:   41",
        "truncated BTST",
        "parameter must be Unit",
        "unsupported test return type U32",
        "expected trap, but returned",
        "panic: check failed",
    ] {
        assert!(
            array(&report, "failures")
                .iter()
                .any(|f| f.as_str().unwrap().contains(expected)),
            "{expected}: {report:?}"
        );
    }
}

#[test]
fn cli_default_discovery_classifies_traps_rejections_and_helpers() {
    let project = TempProject::new().unwrap();
    let bad = "io demo (): Bool => return missing_value\n";
    for (path, source) in [
        ("tests/helper.sq", "const value = 1\n".into()),
        ("node_modules/ignored.test.sq", UNIT.into()),
        ("app/sibling.test.sq", UNIT.into()),
        ("tests/nested/sample.sq", "test \"future syntax\"\n".into()),
        (
            "tests/traps/divide.sq",
            "io test_divide (): U32 => return @u32.div 1 0\n".into(),
        ),
        (
            "tests/rejected/a_code.sq",
            format!("// rejects: unknown_value\n{bad}"),
        ),
        (
            "tests/rejected/b_message.sq",
            format!("// first comment\n\n// rejects: missing_value\n{bad}"),
        ),
        (
            "tests/rejected/c_compiles.sq",
            format!("// rejects: unknown_value\n{UNIT}"),
        ),
        (
            "tests/rejected/d_wrong.sq",
            format!("// rejects: unknown_type\n{bad}"),
        ),
        ("tests/rejected/e_missing.sq", bad.into()),
        (
            "tests/rejection_marker.sq",
            format!("// rejects: unknown_value\n{bad}"),
        ),
    ] {
        project.write(path, source).unwrap();
    }
    let run = run_in(&project, &["--jobs", "1"]);
    assert_eq!(run.code, Some(1), "{run:?}");
    for passed in [
        "sibling.test.sq",
        "a_code.sq",
        "b_message.sq",
        "e_missing.sq",
        "rejection_marker.sq",
        "divide.sq",
    ] {
        assert!(run.stdout.contains(passed), "{run:?}");
    }
    for failed in ["c_compiles.sq", "d_wrong.sq", "missing_value"] {
        assert!(run.stderr.contains(failed), "{run:?}");
    }
    for ignored in ["helper.sq", "ignored.test.sq", "sample.sq"] {
        assert!(
            !run.stdout.contains(ignored) && !run.stderr.contains(ignored),
            "{run:?}"
        );
    }
    assert!(
        run_in(&project, &["--filter", "a_code"])
            .assert_ok()
            .stdout
            .contains("1 modules passed, 0 failed")
    );
    assert!(
        run_in(&project, &["tests/traps/divide.sq"])
            .assert_ok()
            .stdout
            .contains("trapped as expected")
    );
}

#[test]
fn cli_filter_skips_unrelated_builds_and_bail_stops_queued_work() {
    let project = TempProject::new().unwrap();
    project
        .write(
            "tests/a.sq",
            "io test_a_fails (): Bool => return false\nio test_b_target (): Bool => return true\n",
        )
        .unwrap();
    project
        .write("tests/b.sq", "io test_other (): Bool => return unknown\n")
        .unwrap();
    project
        .write(
            "tests/c.sq",
            format!("{UNIT}// mentions target but has no matching export\n"),
        )
        .unwrap();
    let filtered = run_in(&project, &["--filter", "target", "--jobs", "2"]);
    let text = &filtered.assert_ok().stdout;
    assert!(
        text.contains("test_b_target") && text.contains("1 modules passed, 0 failed"),
        "{filtered:?}"
    );
    let bailed = run_in(&project, &["--bail", "--jobs", "1", "--json"]);
    let report = summary(&bailed, 1, [0, 1, 0, 1, 0, 1]);
    assert!(
        array(&report, "failures")[0]
            .as_str()
            .unwrap()
            .contains("test_a_fails")
    );
    for args in [
        vec!["--filter", "unmatched"],
        vec!["tests/a.sq", "--filter", "unmatched"],
        vec!["--filter", "mentions target"],
    ] {
        let output = run_in(&project, &args);
        assert_eq!(output.code, Some(1), "{output:?}");
        assert!(
            output.stderr.contains("No tests matched filter"),
            "{output:?}"
        );
    }
    let unmatched_json = run_in(&project, &["--filter", "unmatched", "--json"]);
    let report = summary(&unmatched_json, 1, [0; 6]);
    assert_eq!(
        array(&report, "failures")[0].as_str(),
        Some("No tests matched filter")
    );
    let empty = run_in(&TempProject::new().unwrap(), &[]);
    assert_eq!(empty.code, Some(1), "{empty:?}");
    assert!(empty.stderr.contains("No test modules found"), "{empty:?}");
}

#[cfg_attr(windows, ignore = "The original fixture is Unix-only")]
#[test]
fn compiler_test_mode_emits_metadata_in_direct_and_session_builds() {
    fn verify(wasm: &[u8]) {
        let tests = parse_test_metadata(wasm).unwrap().unwrap();
        assert_eq!(
            (tests.len(), tests[0].kind, tests[0].display_name.as_str()),
            (1, TestKind::Check, "from compiler")
        );
        assert_eq!(
            GuestInstance::new(wasm)
                .unwrap()
                .call(&tests[0].export_name, AbiValue::Unit)
                .unwrap(),
            AbiValue::Bool(true)
        );
    }

    let source = "test \"from compiler\" => true";
    for mode in [CompilerMode::Cli, CompilerMode::Session] {
        let result = build(
            source,
            &BuildOptions {
                emit_test_metadata: true,
                ..BuildOptions::default()
            },
            mode,
        );
        verify(result.wasm());
    }

    let project = TempProject::new().unwrap();
    let entry = project.write("test.sq", source).unwrap();
    let wasm = project.path().join("test.wasm");
    run_squid([
        "build",
        entry.to_str().unwrap(),
        wasm.to_str().unwrap(),
        "--test",
    ])
    .unwrap()
    .assert_ok();
    verify(&std::fs::read(wasm).unwrap());
}

#[test]
fn cli_trace_writes_dynamic_text_to_stderr_without_changing_results() {
    let project = TempProject::new().unwrap();
    let entry = project
        .write(
            "trace.sq",
            r#"import * as text from "std/text"
import * as test from "std/test"

func compute (n: U32) =>
  @trace (text.concat "λ: " (text.format #[n, n + 1]))
  return n + 1

io main (n: U32): U32 => compute n

@[test.suite]
test "trace through suite":
  use answer <- compute 6
  use test.eq "answer" 7 answer
"#,
        )
        .unwrap();
    let path = entry.to_str().unwrap();

    let run = run_squid(["run", path, "main", "41"]).unwrap();
    run.assert_ok();
    assert_eq!(run.stdout.trim(), "42");
    assert_eq!(run.stderr, "λ: [41, 42]\n");

    let tests = run_squid(["test", path, "--json"]).unwrap();
    summary(&tests, 0, [1, 0, 1, 0, 1, 0]);
    assert_eq!(tests.stderr, "λ: [6, 7]\n");
}

#[test]
fn cli_fuel_interrupts_non_yielding_wasm_and_runs_the_next_test() {
    let project = TempProject::new().unwrap();
    project
        .write(
            "deadline.sq",
            format!("io test_a_loop (): Unit =>\n  for ever:\n    continue\n  return ()\n{UNIT}"),
        )
        .unwrap();
    let timed = run_in(
        &project,
        &["deadline.sq", "--deadline", "0.15", "--jobs", "1", "--json"],
    );
    let report = summary(&timed, 1, [0, 1, 1, 1, 1, 1]);
    let failure = array(&report, "failures")[0].as_str().unwrap();
    assert!(
        failure.contains("test_a_loop") && failure.contains("Timeout after 0.15s"),
        "{failure}"
    );
    let result = run_in(
        &project,
        &["deadline.sq", "--fuel", "10000", "--jobs", "1", "--json"],
    );
    let report = summary(&result, 1, [0, 1, 1, 1, 1, 1]);
    let failed = array(&report, "failures")[0].as_str().unwrap();
    assert!(
        failed.contains("test_a_loop") && failed.to_lowercase().contains("fuel"),
        "{failed}"
    );
}

#[test]
fn cli_manifest_selects_tests_with_per_file_imports_and_dependencies() {
    let project = TempProject::new().unwrap();
    project
        .write("library/lib/value.sq", "const shared = 40\n")
        .unwrap();
    project.write("app/squid.json", r#"{"tests":{"files":["a/check.sq","b/check.sq"]},"dependencies":{"math":{"path":"../library"}}}"#).unwrap();
    project
        .write(
            "app/tests/ignored.sq",
            "io test_ignored (): Bool => return false\n",
        )
        .unwrap();
    for (directory, local) in [("a", 2), ("b", 3)] {
        project
            .write(
                format!("app/{directory}/helper.sq"),
                format!("const local = {local}\n"),
            )
            .unwrap();
        project.write(format!("app/{directory}/check.sq"), format!("import {{ local }} from \"./helper\"\nimport {{ shared }} from \"math/value\"\nio test_imports () => return @u32.eq (@u32.add shared local) {}\n", 40+local)).unwrap();
    }
    let output: CliOutput = squid_command()
        .current_dir(project.path().join("app/a"))
        .args(["test", "--json", "--jobs", "2"])
        .output()
        .unwrap()
        .into();
    summary(&output, 0, [2, 0, 2, 0, 2, 0]);
    project
        .write("override/value.sq", "const shared = 41\n")
        .unwrap();
    let alias = format!("math/={}", project.path().join("override").display());
    let output = run_in(&project, &["app/a/check.sq", "--json", "--alias", &alias]);
    summary(&output, 1, [0, 1, 0, 1, 0, 1]);
}

#[test]
fn cli_emits_one_json_report_and_validates_test_flags() {
    let project = TempProject::new().unwrap();
    let path = project.write("checks.sq", UNIT).unwrap();
    let args = [
        "test",
        path.to_str().unwrap(),
        "--filter",
        "test_unit",
        "--json",
        "--release",
        "--jobs",
        "2",
        "--deadline",
        "2",
        "--prelude",
        "none",
        "--wasm3",
    ];
    let result = run_squid(args).unwrap();
    let report = summary(&result, 0, [1, 0, 1, 0, 1, 0]);
    assert_eq!(number(&report, "jobs"), 2);
    for flags in [
        &["--unknown"][..],
        &["--jobs", "0"],
        &["--jobs", "1.5"],
        &["--deadline", "NaN"],
        &["--deadline", "-1"],
        &["--alias"],
        &["--filter"],
        &["--input-mode"],
    ] {
        let result = run_in(&project, flags);
        assert_eq!(result.code, Some(2), "{flags:?}: {result:?}");
    }
    for flags in [["--alias", "prefix"], ["--input-mode", "bad"]] {
        let result = run_in(&project, &["checks.sq", flags[0], flags[1]]);
        assert_eq!(result.code, Some(1), "{flags:?}: {result:?}");
        assert!(
            result.stderr.contains("checks.sq") && result.stderr.contains("compile error"),
            "{result:?}"
        );
    }
}

#[test]
fn cli_reports_panics_bounds_and_btst_failures_and_passes_expected_traps() {
    let project = TempProject::new().unwrap();
    const PANIC: &str = "test \"panics\":\n  @panic \"audit: lost receipt\"\n";
    const MIXED: &str = r#"import * as test from "std/test"

test "out of bounds":
  let xs = #[10, 20, 30]
  let _ = xs.at 5

test expect_trap "expected panic" => @panic "expected"

@[test.suite]
test "btst assertion location":
  use test.eq "expected sum" 42 41
"#;
    project.write("scalar_panic.sq", PANIC).unwrap();
    project.write("traps_provenance.sq", MIXED).unwrap();
    let output = run_in(
        &project,
        &["scalar_panic.sq", "traps_provenance.sq", "--jobs", "1"],
    );
    assert_eq!(output.code, Some(1), "{output:?}");
    assert!(
        output
            .stdout
            .contains("expected panic (trapped as expected)")
            && output.stdout.contains("1 tests passed, 3 failed"),
        "{output:?}"
    );
    for expected in [
        "panics",
        "panic: audit: lost receipt",
        "scalar_panic.sq:2:3",
        "out of bounds",
        "traps_provenance.sq:5:11",
        "traps_provenance.sq:11",
        "expected sum: expected equal values",
        "expected: 42",
        "actual:   41",
    ] {
        assert!(output.stderr.contains(expected), "{expected}: {output:?}");
    }
    for (source, kind, expected) in [
        (PANIC, TrapKind::Panic, (2, 3)),
        (MIXED, TrapKind::Bounds, (5, 11)),
    ] {
        let result = build(
            source,
            &BuildOptions {
                emit_test_metadata: true,
                ..BuildOptions::default()
            },
            CompilerMode::Cli,
        );
        let traps = parse_trap_metadata(result.wasm()).unwrap();
        let site = traps.iter().find(|site| site.kind == kind).unwrap();
        let (line, col, ..) = byte_to_line_col(source, site.start as usize);
        assert_eq!((line, col), expected, "{site:?}");
    }
}

#[test]
fn trap_ids_do_not_leak_between_invocations() {
    let mut guest = guest(
        r#"
io first_panic (): U32 => return @panic "first panic"
io second_panic (): U32 => return @panic "second panic"
io div_zero (): U32 => return @u32.div 1 0
io ok_value (): U32 => return 42
"#,
    );
    let panic = guest.call_expect_trap("first_panic", AbiValue::Unit);
    let site = panic.site.unwrap();
    assert_eq!(
        (site.kind, &*site.message),
        (TrapKind::Panic, "first panic")
    );
    let unrecorded = guest.call_expect_trap("div_zero", AbiValue::Unit);
    assert!(
        unrecorded.site.is_none() && !unrecorded.message.contains("first panic"),
        "{unrecorded:?}"
    );
    assert_eq!(
        guest.call("ok_value", AbiValue::Unit).unwrap(),
        AbiValue::U32(42)
    );
    assert_eq!(
        guest
            .call_expect_trap("second_panic", AbiValue::Unit)
            .site
            .unwrap()
            .message,
        "second panic"
    );
}

#[test]
fn test_manifest_rejects_invalid_shapes_and_nonlocal_paths() {
    for (tests, expected) in [
        ("null", "must be an object"),
        (r#"{"extra":true}"#, "unknown field extra"),
        (r#"{"files":"check.sq"}"#, "must be an array"),
        (r#"{"files":[""]}"#, "nonempty string"),
        (r#"{"files":[42]}"#, "nonempty string"),
        (r#"{"files":["../check.sq"]}"#, "project-relative"),
        (r#"{"files":["../reentry/check.sq"]}"#, "project-relative"),
        (r#"{"files":["/check.sq"]}"#, "project-relative"),
        (r#"{"files":["C:/check.sq"]}"#, "project-relative"),
        (r#"{"files":["test\\check.sq"]}"#, "project-relative"),
    ] {
        let project = TempProject::new().unwrap();
        project
            .write("squid.json", format!(r#"{{"tests":{tests}}}"#))
            .unwrap();
        let run = run_in(&project, &[]);
        assert_eq!(run.code, Some(1), "{tests}: {run:?}");
        assert!(run.stderr.contains(expected), "{tests}: {run:?}");
    }
}
