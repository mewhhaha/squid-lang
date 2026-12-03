pub(super) use squid_cli::diag::{JsonValue, parse_json};
pub(super) use squid_cli::project_client::{BuildOptions, BuildResult, ProjectClient, SourceFiles};
pub(super) use squid_cli::test_harness::{
    AbiValue::{self, Array, Bool, F32, U32, U64, Unit},
    CompilerMode, GuestInstance, TempProject, compile_source_with, repo_root, squidc_bin, std_root,
    validate_wasm,
};
use squid_cli::test_harness::{
    compile_and_run as run_compiled, compile_expected_failure_with as reject_compilation,
};
pub(super) use squid_cli::wasm_abi::GuestError;
use std::{path::Path, process::Command};

pub(super) fn no_prelude() -> BuildOptions {
    BuildOptions {
        prelude: None,
        std_root: None,
        ..BuildOptions::default()
    }
}

pub(super) fn storage(
    temporary: u32,
    grower: u32,
    persistent: u32,
    transport: u32,
    owners: u32,
) -> Option<JsonValue> {
    Some(parse_json(&format!(
        r#"{{"temporaryBytes":{temporary},"growerBytes":{grower},"persistentBytes":{persistent},"transportBytes":{transport},"ownerCapacity":{owners}}}"#
    )).unwrap())
}

pub(super) fn session(source: &str, options: &BuildOptions) -> BuildResult {
    compile_source_with(source, options, CompilerMode::Session).unwrap()
}

pub(super) fn open_project<const N: usize>(
    files: [(&str, &str); N],
    options: BuildOptions,
) -> (TempProject, ProjectClient) {
    let project = TempProject::new().unwrap();
    for (name, source) in files {
        project.write(name, source).unwrap();
    }
    let client = project.open("main.sq", options).unwrap();
    (project, client)
}

pub(super) fn overlay(client: &mut ProjectClient, files: &[(&str, &str)]) -> BuildResult {
    client.set_files(
        files
            .iter()
            .map(|(path, src)| ((*path).into(), Some((*src).into())))
            .collect(),
    );
    client.build().unwrap()
}

#[track_caller]
pub(super) fn assert_same_build(actual: &BuildResult, expected: &BuildResult) {
    assert_eq!(
        actual.ok, expected.ok,
        "{:?} vs {:?}",
        actual.diagnostics, expected.diagnostics
    );
    assert_eq!(diagnostic_records(actual), diagnostic_records(expected));
    assert_eq!(
        actual.wasm.as_deref(),
        expected.wasm.as_deref(),
        "Wasm emission changed"
    );
}

pub(super) fn dependency_bundle(entry: &Path, bundle: &Path, flags: &[&str]) {
    let output = Command::new(squidc_bin())
        .arg("dependencies")
        .arg(entry)
        .arg(bundle)
        .args(flags)
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
}

pub(super) fn fixture(name: &str) -> String {
    std::fs::read_to_string(repo_root().join("compiler-goose/tests/fixtures").join(name)).unwrap()
}

pub(super) fn guest(build: &BuildResult) -> GuestInstance {
    validate_wasm(build.wasm()).unwrap();
    GuestInstance::new(build.wasm()).unwrap()
}

#[track_caller]
pub(super) fn call(guest: &mut GuestInstance, name: &str, arg: AbiValue) -> AbiValue {
    guest
        .call(name, arg)
        .unwrap_or_else(|error| panic!("{name}: {error}"))
}

pub(super) fn words(values: impl IntoIterator<Item = u32>) -> AbiValue {
    Array(values.into_iter().map(U32).collect())
}

pub(super) fn floats(values: impl IntoIterator<Item = f32>) -> AbiValue {
    Array(values.into_iter().map(F32).collect())
}

pub(super) fn float_bits(value: AbiValue) -> Vec<u32> {
    let Array(values) = value else {
        panic!("expected F32 array, got {value:?}")
    };
    values
        .into_iter()
        .map(|lane| match lane {
            F32(value) => value.to_bits(),
            _ => panic!("expected F32 lane, got {lane:?}"),
        })
        .collect()
}

#[track_caller]
pub(super) fn runtime_trap(guest: &mut GuestInstance, name: &str, arg: AbiValue) -> String {
    match guest.call(name, arg) {
        Err(GuestError::Trap { message, .. }) => message,
        result => panic!("{name} should trap, got {result:?}"),
    }
}

pub(super) fn field<'a>(value: &'a JsonValue, name: &str) -> &'a JsonValue {
    value
        .get(name)
        .unwrap_or_else(|| panic!("missing {name} in {value:?}"))
}

pub(super) fn stat(build: &BuildResult, name: &str) -> u64 {
    field(build.metrics.raw_stats.as_ref().unwrap(), name)
        .as_u64()
        .unwrap()
}

pub(super) fn memory_bytes(guest: &GuestInstance, export: &str) -> u64 {
    let runtime = &guest.runtime;
    let wtime_runtime::External::Memory(memory) =
        runtime.instance.export(&runtime.store, export).unwrap()
    else {
        panic!("{export} must be a Wasm memory");
    };
    let mut low = 0;
    let mut high = 1u64 << 32;
    while low < high {
        let middle = low + (high - low).div_ceil(2);
        match runtime.store.read_memory(memory, middle, 0) {
            Ok(_) => low = middle,
            Err(error)
                if error.kind == wtime_runtime::ErrorKind::Trap
                    && error.message == "out of bounds" =>
            {
                high = middle - 1
            }
            Err(error) => panic!("checking {export} at {middle}: {error}"),
        }
    }
    low
}

pub(super) fn checking_stat(build: &BuildResult, name: &str) -> u64 {
    let stats = build.metrics.raw_stats.as_ref().unwrap();
    field(field(field(stats, "phaseProfile"), "checking"), name)
        .as_u64()
        .unwrap()
}

pub(super) fn diagnostic_records(build: &BuildResult) -> Vec<JsonValue> {
    build
        .diagnostics
        .iter()
        .map(|diagnostic| diagnostic.raw.clone())
        .collect()
}

#[track_caller]
pub(super) fn compile_and_run(
    source: &str,
    options: &BuildOptions,
    run: impl FnOnce(&mut GuestInstance, &BuildResult),
) {
    run_compiled(source, options, |guest, result| {
        assert_eq!(field(&result.raw_response, "success").as_bool(), Some(true));
        result.assert_no_memory_leak();
        run(guest, result);
    });
}

#[track_caller]
pub(super) fn compile_expected_failure(source: &str, code: &str) {
    compile_expected_failure_with(source, code, &BuildOptions::default());
}

#[track_caller]
pub(super) fn compile_expected_failure_with(source: &str, code: &str, options: &BuildOptions) {
    let result = reject_compilation(source, code, options);
    result.assert_no_memory_leak();
    assert_eq!(
        field(&result.raw_response, "success").as_bool(),
        Some(false)
    );
    let diagnostic = result
        .diagnostics
        .first()
        .expect("missing compiler diagnostic");
    assert_eq!(diagnostic.code, code, "{diagnostic:?}");
}
