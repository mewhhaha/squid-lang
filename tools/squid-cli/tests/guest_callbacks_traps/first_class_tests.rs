use squid_cli::test_harness::{
    AbiValue,
    AbiValue::{Bool, U32, Unit},
    BuildOptions, TempProject, run_squid,
};
use squid_cli::wasm_abi::{
    TestKind::{Check, Trap},
    decode_test_report, parse_abi_manifest, parse_test_metadata,
};

use super::helpers::{call, format_source, instantiate};

const PROD: &str =
    "private func helper (x: U32): U32 => x * 2\nio prod (x: U32): U32 => helper x + 1\n";
const WITH_TESTS: &str = r#"import * as test from "std/test"

private func helper (x: U32): U32 => x * 2
io prod (x: U32): U32 => helper x + 1

@[test.suite]
test "private helper suite":
  use test.eq "doubled" 10 (helper 5)

test "bool shortcut" => helper 21 == 42

test "unit fallthrough":
  let _ = helper 3

test expect_trap "bare panic" => panic "boom"
"#;

fn test_options() -> BuildOptions {
    BuildOptions {
        emit_test_metadata: true,
        ..BuildOptions::default()
    }
}

fn assert_only_export(wasm: &[u8], name: &str) {
    let abi = parse_abi_manifest(wasm).unwrap().unwrap();
    assert_eq!(
        abi.functions
            .iter()
            .map(|f| f.name.as_str())
            .collect::<Vec<_>>(),
        [name]
    );
}

#[test]
fn normal_builds_strip_tests_and_test_builds_emit_and_run_cases() {
    let fixture = TempProject::new().unwrap();
    fixture.write("prod_only.sq", PROD).unwrap();
    let input = fixture.write("with_tests.sq", WITH_TESTS).unwrap();

    let formatted = format_source(WITH_TESTS);
    assert_eq!(format_source(&formatted), formatted);

    let mut prod = fixture
        .open("prod_only.sq", BuildOptions::default())
        .unwrap();
    let mut normal = fixture
        .open("with_tests.sq", BuildOptions::default())
        .unwrap();
    let mut testing = fixture.open("with_tests.sq", test_options()).unwrap();
    let bare = prod.build().unwrap();
    let stripped = normal.build().unwrap();
    assert_eq!(stripped.wasm(), bare.wasm());
    assert!(parse_test_metadata(stripped.wasm()).unwrap().is_none());
    assert_only_export(stripped.wasm(), "prod");

    let built = testing.build().unwrap();
    let metadata = parse_test_metadata(built.wasm()).unwrap().unwrap();
    let expected = [
        (Check, "__squid_test_0", "private helper suite", "", 7),
        (Check, "__squid_test_1", "bool shortcut", "", 10),
        (Check, "__squid_test_2", "unit fallthrough", "", 12),
        (Trap, "__squid_test_3", "bare panic", "", 15),
    ];
    let actual = metadata
        .iter()
        .map(|test| {
            (
                test.kind,
                test.export_name.as_str(),
                test.display_name.as_str(),
                test.filename.as_str(),
                test.line,
            )
        })
        .collect::<Vec<_>>();
    assert_eq!(actual, expected);

    let mut guest = instantiate(&built);
    call(&mut guest, "prod", U32(4), U32(9));
    let AbiValue::Array(packet) = guest.call("__squid_test_0", Unit).unwrap() else {
        panic!("expected a U32 assertion report");
    };
    let packet: Vec<u32> = packet
        .into_iter()
        .map(|word| {
            let U32(word) = word else {
                panic!("expected a U32 report word, got {word:?}")
            };
            word
        })
        .collect();
    let report = decode_test_report(&packet).unwrap();
    assert_eq!((report.passed, report.failed), (1, 0));
    assert!(report.failures.is_empty());
    call(&mut guest, "__squid_test_1", Unit, Bool(true));
    call(&mut guest, "__squid_test_2", Unit, Unit);
    let trap = guest.call_expect_trap("__squid_test_3", Unit);
    assert!(trap.message.contains("boom"), "{trap:?}");

    testing.update(
        "with_tests.sq",
        WITH_TESTS.replace("\"private helper suite\"", "\"renamed suite\""),
    );
    let rebuilt = testing.build().unwrap();
    assert_eq!(
        parse_test_metadata(rebuilt.wasm()).unwrap().unwrap()[0].display_name,
        "renamed suite"
    );
    prod.close().unwrap();
    normal.close().unwrap();
    testing.close().unwrap();

    let output = run_squid(["test", "--jobs", "1", input.to_str().unwrap()]).unwrap();
    output.assert_ok();
    assert!(
        output
            .stdout
            .contains("1 modules passed, 0 failed | 4 tests passed, 0 failed"),
        "{}",
        output.stdout
    );
    let names: Vec<_> = output
        .stdout
        .lines()
        .filter(|line| line.starts_with("ok   "))
        .map(|line| line.split_once(" :: ").unwrap().1)
        .map(|name| name.split_once(" (").map_or(name, |(name, _)| name))
        .collect();
    assert_eq!(names, expected.map(|(_, _, name, _, _)| name));
}

#[test]
fn imported_tests_stay_private_and_keywords_remain_contextual() {
    let fixture = TempProject::new().unwrap();
    fixture
        .write(
            "lib.sq",
            "func answer (): U32 => 42\ntest \"library internal check\" => answer () == 42\n",
        )
        .unwrap();
    fixture
        .write(
            "main.sq",
            r#"import * as lib from "./lib"
const test = 40
const expect_trap = 2
io main (): U32 => lib.answer () + test - 40 + expect_trap - 2
"#,
        )
        .unwrap();
    let mut testing = fixture.open("main.sq", test_options()).unwrap();
    let built = testing.build().unwrap();
    assert!(parse_test_metadata(built.wasm()).unwrap().is_none());
    assert_only_export(built.wasm(), "main");
    call(&mut instantiate(&built), "main", Unit, U32(42));
    testing.close().unwrap();
}
