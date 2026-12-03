use super::helpers::{JsonExt, build, guest, no_prelude, open, scalar};
use squid_cli::diag::JsonValue;
use squid_cli::project_client::{BuildOptions, ProjectClient};
use squid_cli::test_harness::{CliOutput, TempProject, squidc_bin, std_root};
use std::process::Command;
use std::time::Duration;

const SOURCE: &str = "const twice = func x => return x + x\nconst quad = func x => return twice (twice x)\nio const answer = func (x: U32) : U32 => return quad x + quad 1\n";

fn assert_phases(profile: &JsonValue) {
    let total = profile.at("total_us").nat();
    let peak = profile.at("peak_rss_kib").nat();
    let phases = profile.at("phases").as_object().unwrap();
    let (mut sum, mut growth, mut observed_pools) = (0, 0, false);
    for phase in phases.values() {
        sum += phase.at("us").nat();
        growth += phase.at("rss_growth_kib").nat();
        let bytes = phase.at("requested_bytes");
        let allocations = phase.at("allocations");
        if *bytes != JsonValue::Null || *allocations != JsonValue::Null {
            observed_pools = true;
            bytes.nat();
            allocations.nat();
        }
    }
    for phase in ["load", "lex", "parse", "check", "lower", "backend"] {
        assert!(phases.contains_key(phase), "{profile:?}");
    }
    for phase in [&phases["check"], &phases["backend"]] {
        assert!(phase.at("us").nat() > 0);
        if observed_pools {
            assert!(phase.at("allocations").nat() > 0);
            assert!(phase.at("requested_bytes").nat() > 0);
        }
    }
    assert!(growth <= peak);
    if cfg!(target_os = "linux") {
        assert!(peak > 0);
    }
    assert!(sum <= total && total - sum <= phases.len() as u64);
}

fn compilation_record(result: &[JsonValue]) -> &JsonValue {
    result
        .iter()
        .find(|r| r.get("kind").and_then(JsonValue::as_str) == Some("compilation"))
        .unwrap()
}

fn cli_profile(command: &str) {
    let project = TempProject::new().unwrap();
    let build = |subdir: &str, profile: bool| {
        let entry = project.write(format!("{subdir}/main.sq"), SOURCE).unwrap();
        let output = entry.with_extension("wasm");
        let mut cmd = Command::new(squidc_bin());
        cmd.arg(command)
            .arg(entry)
            .arg(&output)
            .arg("--prelude")
            .arg(std_root().join("prelude.sq"));
        if profile {
            cmd.arg("--profile");
        }
        let result = CliOutput::from(cmd.output().unwrap());
        result.assert_ok();
        (result.json_lines().unwrap(), std::fs::read(output).unwrap())
    };
    let (plain, plain_wasm) = build("plain", false);
    let (profiled, profiled_wasm) = build("clock", true);
    assert!(
        compilation_record(&plain)
            .get("phase_profile")
            .is_none_or(|p| p.as_object().is_some_and(|p| p.is_empty()))
    );
    assert_phases(compilation_record(&profiled).at("phase_profile"));
    assert_eq!(plain_wasm, profiled_wasm);
}

#[test]
fn build_only_emits_clocks_when_profiled() {
    cli_profile("build");
}

#[test]
fn build_project_only_emits_clocks_when_profiled() {
    cli_profile("build-project");
}

#[test]
fn profile_is_rejected_by_checks_and_parsing() {
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", SOURCE).unwrap();
    for command in ["check-project", "parse-project"] {
        let output = Command::new(squidc_bin())
            .arg(command)
            .arg(&entry)
            .arg("--prelude")
            .arg(std_root().join("prelude.sq"))
            .arg("--profile")
            .output()
            .unwrap();
        assert!(!output.status.success(), "{command} accepted --profile");
    }
}

#[test]
fn project_clocks_are_opt_in_and_preserve_wasm() {
    let project = TempProject::new().unwrap();
    project.write("main.sq", SOURCE).unwrap();
    let mut plain = open(&project, BuildOptions::default());
    let mut profiled = open(
        &project,
        BuildOptions {
            profile_backend: true,
            ..BuildOptions::default()
        },
    );
    let left = build(&mut plain);
    let right = build(&mut profiled);
    assert!(
        left.raw_response
            .at("stats")
            .at("phaseProfile")
            .as_object()
            .unwrap()
            .is_empty()
    );
    assert_phases(right.raw_response.at("stats").at("phaseProfile"));
    assert_eq!(left.wasm(), right.wasm());
}

#[test]
fn independent_field_requirements_take_linear_candidate_scans() {
    let project = TempProject::new().unwrap();
    let count = 128;
    let mut lines: Vec<_> = (0..count)
        .map(|i| format!("func read{i} x => return x.value"))
        .collect();
    lines.push(format!(
        "io answer (x: U32): U32 => return read0 {{value: read{} {{value: x}}}}",
        count - 1
    ));
    project.write("main.sq", lines.join("\n")).unwrap();
    let mut client = open(
        &project,
        BuildOptions {
            profile_backend: true,
            frontend_workers: Some(1),
            ..no_prelude()
        },
    );
    let result = build(&mut client);
    let checking = result
        .raw_response
        .at("stats")
        .at("phaseProfile")
        .at("checking");
    assert!(checking.at("candidates").nat() >= count);
    assert!(
        checking.at("candidate_scans").nat() <= 8 * count,
        "{checking:?}"
    );
    assert_eq!(scalar(&mut guest(&result), "answer", 42), 42);
}

#[test]
fn ownership_analysis_handles_shared_tuple_and_record_subtrees() {
    let project = TempProject::new().unwrap();
    let mut lines = Vec::new();
    for (name, seed, layers) in [
        ("pair", "(x, x)", 10),
        ("mixed", "(x, 0, x)", 10),
        ("diamond", "((x, 0), (0, x))", 8),
        ("record", "{left: x, middle: 0, right: x}", 10),
    ] {
        lines.push(format!("func {name}0 x => return {seed}"));
        for i in 1..layers {
            let previous = format!("{name}{}", i - 1);
            lines.push(format!(
                "func {name}{i} x => return {previous} ({previous} x)"
            ));
        }
    }
    lines.extend(
        [
            "io answer (x: U32): U32 => return do:",
            "  let (_, _, (_, _, (_, _, (_, _, right)))) = mixed2 x",
            "  let ((left, _), _) = diamond0 right",
            "  break (record0 left).right",
        ]
        .map(str::to_string),
    );
    let entry = project.write("main.sq", lines.join("\n")).unwrap();
    let mut client =
        ProjectClient::open_with_timeout(squidc_bin(), entry, no_prelude(), Duration::from_secs(5))
            .unwrap();
    assert_eq!(scalar(&mut guest(&build(&mut client)), "answer", 42), 42);
}
