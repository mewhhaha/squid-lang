use super::helpers::records;
use squid_cli::diag::JsonValue;
use squid_cli::test_harness::{TempProject, squidc_bin};
use std::process::Command;

#[test]
fn export_signatures_are_available_before_body_checking() {
    let project = TempProject::new().unwrap();
    let source = r#"type Box is data = $Box { value: U32 }
private func read box => return box.value
func get (box: Box): U32 => return missing_implementation box
func id (x: a): a => return x
const callback: U32 -> U32 = unknown_callback
"#;
    let check =
        |body: &str, include_private, exit, checked, missing, diagnostics: &[(&str, &str)]| {
            let path = project.write("module.sq", body).unwrap();
            let mut command = Command::new(squidc_bin());
            command.arg("check-exports");
            if include_private {
                command.arg("--include-private");
            }
            let output = command.arg(path).output().unwrap();
            assert_eq!(output.status.code(), Some(exit), "{output:?}");
            let records = records(&output);
            let (totals, emitted) = records.split_last().unwrap();
            assert_eq!(
                totals.get("checked").and_then(JsonValue::as_u64),
                Some(checked)
            );
            assert_eq!(
                totals.get("missing").and_then(JsonValue::as_u64),
                Some(missing)
            );
            let actual: Vec<_> = emitted
                .iter()
                .map(|diag| {
                    let code = diag.get("code").and_then(JsonValue::as_str).unwrap();
                    let start = diag.get("start").and_then(JsonValue::as_u64).unwrap() as usize;
                    let end = diag.get("end").and_then(JsonValue::as_u64).unwrap() as usize;
                    (code, &body[start..end])
                })
                .collect();
            assert_eq!(actual, diagnostics);
        };
    check(source, false, 0, 3, 0, &[]);
    check(source, true, 1, 4, 1, &[("missing_signature", "box")]);
    let extra = [
        source,
        "func curried (x: U32) -> y: U32 => return x\nconst amount = 3\n",
    ]
    .concat();
    check(
        &extra,
        false,
        1,
        5,
        2,
        &[("missing_signature", "y"), ("missing_signature", "amount")],
    );
}
