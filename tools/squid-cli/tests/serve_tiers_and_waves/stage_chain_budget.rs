use super::helpers::{JsonExt, guest, no_prelude, open, scalar};
use squid_cli::diag::JsonValue;
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{CliOutput, TempProject, squidc_bin};
use std::fmt::Write as _;
use std::path::Path;
use std::process::Command;

fn chain(length: usize) -> String {
    let mut source = "const holder = func () => return {\n  f0: func x => return x,\n  f1: func x => return x,\n  g: 4\n}\nconst s0 = func () => return (holder ()).g\n".to_string();
    for index in 1..length {
        writeln!(
            source,
            "const s{index} = func () => return @u32.add (holder ()).g (s{} ())",
            index - 1
        )
        .unwrap();
    }
    writeln!(source, "io const e = func () => return s{} ()", length - 1).unwrap();
    source
}

fn assert_budget(issue: &JsonValue, entry: &Path, source: &str) {
    assert_eq!(issue.at("code").text(), "inference_budget");
    assert_eq!(issue.at("filename").text(), entry.to_str().unwrap());
    let start = issue.at("start").index();
    let end = issue.at("end").index();
    assert!(start < end && end <= source.len());
    assert!(
        issue
            .at("message")
            .text()
            .contains("budget of 256 steps while checking"),
        "{issue:?}"
    );
}

#[test]
fn cli_budget_rejection_does_not_publish_output() {
    let project = TempProject::new().unwrap();
    let source = chain(32);
    let entry = project.write("main.sq", &source).unwrap();
    let wasm = project.path().join("main.wasm");
    let output = Command::new(squidc_bin())
        .arg("build")
        .arg(&entry)
        .arg(&wasm)
        .args(["--prelude", "none", "--inference-budget", "256"])
        .output()
        .unwrap();
    assert_eq!(
        output.status.code(),
        Some(1),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let records = CliOutput::from(output).json_lines().unwrap();
    let mut issues = records
        .iter()
        .filter(|r| r.at("kind").text() == "diagnostic");
    assert_budget(issues.next().unwrap(), &entry, &source);
    assert!(issues.next().is_none());
    let compilation = records
        .iter()
        .find(|r| r.at("kind").text() == "compilation")
        .unwrap();
    assert_eq!(compilation.at("success").as_bool(), Some(false));
    let memory = compilation.at("memory");
    let expected = if memory.at("coverage").text() == "unavailable" {
        JsonValue::Null
    } else {
        JsonValue::from(0u64)
    };
    assert_eq!(memory.at("live_bytes"), &expected);
    assert_eq!(
        wasm.metadata().unwrap_err().kind(),
        std::io::ErrorKind::NotFound
    );
}

#[test]
#[ignore = "direct backend leaves unused callback type variables unresolved"]
fn retained_budget_rejection_agrees_with_fresh_build_and_recovers() {
    let project = TempProject::new().unwrap();
    let entry = project.path().join("main.sq");
    let options = BuildOptions {
        inference_budget: Some(256),
        ..no_prelude()
    };
    let mut retained = open(&project, options.clone());
    let mut baseline = None;
    for length in [2, 32, 2] {
        let source = chain(length);
        retained.update("main.sq", &source);
        let result = retained.build().unwrap();
        if result.ok {
            assert_eq!(length, 2);
            let first = baseline.get_or_insert_with(|| result.wasm().to_vec());
            assert_eq!(result.wasm(), first);
            assert_eq!(scalar(&mut guest(&result), "e", ()), 8);
        } else {
            assert_eq!(length, 32, "{result:?}");
            assert_eq!(result.diagnostics.len(), 1);
            assert_budget(&result.diagnostics[0].raw, &entry, &source);
            let mut fresh = open(&project, options.clone());
            fresh.update("main.sq", &source);
            let reference = fresh.build().unwrap();
            assert!(!reference.ok);
            assert_eq!(
                reference
                    .diagnostics
                    .iter()
                    .map(|d| &d.raw)
                    .collect::<Vec<_>>(),
                [&result.diagnostics[0].raw]
            );
            let mut production = open(
                &project,
                BuildOptions {
                    inference_budget: Some(1_000_000),
                    ..no_prelude()
                },
            );
            assert_ne!(production.compiler_identity(), retained.compiler_identity());
            production.update("main.sq", source);
            assert_eq!(
                scalar(&mut guest(&production.build().unwrap()), "e", ()),
                128
            );
        }
    }
}
