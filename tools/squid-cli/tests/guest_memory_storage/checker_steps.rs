use super::helpers::records;
use squid_cli::diag::JsonValue;
use squid_cli::test_harness::{TempProject, squidc_bin, std_root};
use std::fmt::Write;
use std::process::Command;

#[derive(Debug)]
struct Checker {
    obligations: u64,
    steps: u64,
}

fn check(source: &str) -> Checker {
    let project = TempProject::new().unwrap();
    let path = project.write("main.sq", source).unwrap();
    let output = Command::new(squidc_bin())
        .arg("check")
        .arg(path)
        .arg("--prelude")
        .arg(std_root().join("prelude.sq"))
        .output()
        .unwrap();
    let records = records(&output);
    let result = &records[0];
    assert!(
        output.status.success() && result.get("success").and_then(JsonValue::as_bool) == Some(true),
        "{output:?}"
    );
    let checker = result.get("checker").unwrap();
    Checker {
        obligations: checker
            .get("obligations_appended")
            .and_then(JsonValue::as_u64)
            .unwrap(),
        steps: checker
            .get("inference_steps")
            .and_then(JsonValue::as_u64)
            .unwrap(),
    }
}

#[test]
fn open_operator_uses_wait_for_operand_types() {
    fn late(count: usize) -> Checker {
        let mut source = String::from("const late = ");
        for i in 0..count {
            write!(source, "func p{i} => return ").unwrap();
        }
        source.push_str("do:\n");
        for i in 0..count {
            writeln!(source, "  let same_{i} = p{i} == p{i}").unwrap();
        }
        for i in 0..count {
            writeln!(source, "  let used_{i} = p{i} + 1").unwrap();
        }
        source.push_str("  break 0\n");
        check(&source)
    }

    let small = late(32);
    let large = late(128);
    let obligations = large.obligations - small.obligations;
    assert!(obligations > 0);
    assert!(
        large.steps - small.steps <= 16 * obligations,
        "{small:?} {large:?}"
    );
}

#[test]
fn pending_effect_operations_wait_for_types() {
    fn record(count: usize) -> Checker {
        let fields = (0..count)
            .map(|i| format!("f{i}: func () => return Probe.ask ()"))
            .collect::<Vec<_>>()
            .join(", ");
        let mut source =
            format!("type Probe a is effect = {{ ask: Unit -> a }}\nconst app = {{ {fields} }}\n");
        for i in 0..count {
            writeln!(source, "const use_{i} = func () => return do:\n  let handlers = app\n  use value <- handlers.f{i} ()\n  break value").unwrap();
        }
        check(&source)
    }

    let small = record(8);
    let large = record(64);
    assert!(large.obligations >= 64 * 64);
    let obligations = large.obligations - small.obligations;
    assert!(obligations > 0);
    assert!(
        large.steps - small.steps <= 2 * obligations,
        "{small:?} {large:?}"
    );
}
