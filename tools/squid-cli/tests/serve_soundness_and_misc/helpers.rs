use squid_cli::test_harness::{
    BuildOptions, BuildResult, CompilerMode, GuestInstance, ProjectClient, TempProject,
    compile_project_with, compile_source_with, squidc_bin, validate_wasm,
};
use squid_cli::wasm_abi::{GuestError, TrapKind, TrapMetadataEntry, parse_trap_metadata};
use std::path::Path;
use std::time::Duration;
use wtime_runtime::{ExternalType, RunOutcome, Value};

pub(super) fn no_prelude() -> BuildOptions {
    BuildOptions {
        prelude: None,
        std_root: None,
        ..BuildOptions::default()
    }
}

pub(super) fn session(entry: &Path, options: BuildOptions, seconds: u64) -> ProjectClient {
    ProjectClient::open_with_timeout(squidc_bin(), entry, options, Duration::from_secs(seconds))
        .expect("open serve-project session")
}

pub(super) fn update(client: &mut ProjectClient, source: &str) -> BuildResult {
    let entry = client.entry().to_owned();
    client.update(entry, source);
    client.build().expect("serve-project build")
}

pub(super) fn new_session(source: &str, options: BuildOptions) -> (TempProject, ProjectClient) {
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", source).unwrap();
    let client = session(&entry, options, 30);
    (project, client)
}

pub(super) fn build(source: &str, options: &BuildOptions, mode: CompilerMode) -> BuildResult {
    compile_source_with(source, options, mode).unwrap()
}

pub(super) fn cli_guest(source: &str) -> GuestInstance {
    let built = build(source, &BuildOptions::default(), CompilerMode::Cli);
    built.assert_ok().assert_no_memory_leak();
    validate_wasm(built.wasm()).unwrap();
    guest(&built)
}

pub(super) fn session_guest(source: &str, options: &BuildOptions) -> GuestInstance {
    guest(&build(source, options, CompilerMode::Session))
}

pub(super) fn overlay_build(source: &str, options: &BuildOptions, seconds: u64) -> BuildResult {
    let project = TempProject::new().unwrap();
    let mut client = session(&project.path().join("main.sq"), options.clone(), seconds);
    let built = update(&mut client, source);
    client.close().unwrap();
    built
}

pub(super) fn overlay_guest(source: &str, options: &BuildOptions, seconds: u64) -> GuestInstance {
    guest(&overlay_build(source, options, seconds))
}

pub(super) fn project_build<const N: usize>(
    files: [(&str, &str); N],
    options: &BuildOptions,
) -> BuildResult {
    compile_project_with(files, "main.sq", options, CompilerMode::Session).unwrap()
}

pub(super) fn guest(built: &BuildResult) -> GuestInstance {
    let guest = GuestInstance::new(built.wasm()).unwrap();
    assert_eq!(guest.abi().unwrap().version, 8);
    guest
}

pub(super) use squid_cli::test_harness::AbiValue::{self, Bool, F32, U32, Unit};

#[track_caller]
pub(super) fn call(guest: &mut GuestInstance, name: &str, arg: AbiValue) -> AbiValue {
    guest
        .call(name, arg)
        .unwrap_or_else(|error| panic!("{name}: {error}"))
}

#[track_caller]
pub(super) fn word(guest: &mut GuestInstance, name: &str, arg: u32) -> u32 {
    as_word(call(guest, name, U32(arg)))
}

#[track_caller]
pub(super) fn as_word(value: AbiValue) -> u32 {
    let U32(value) = value else {
        panic!("expected U32, got {value:?}")
    };
    value
}

pub(super) fn array(values: impl IntoIterator<Item = u32>) -> AbiValue {
    AbiValue::Array(values.into_iter().map(U32).collect())
}

pub(super) fn float_array(values: impl IntoIterator<Item = f32>) -> AbiValue {
    AbiValue::Array(values.into_iter().map(F32).collect())
}

#[track_caller]
pub(super) fn floats(value: AbiValue) -> Vec<f32> {
    let AbiValue::Array(values) = value else {
        panic!("expected F32 array, got {value:?}")
    };
    values
        .into_iter()
        .map(|value| {
            let F32(value) = value else {
                panic!("expected F32, got {value:?}")
            };
            value
        })
        .collect()
}

#[track_caller]
pub(super) fn callback_trap(result: Result<AbiValue, GuestError>) -> String {
    match result {
        Err(GuestError::Trap { message, .. }) => message,
        other => panic!("expected guest trap, got {other:?}"),
    }
}

pub(super) fn pack_dependencies(entry: &Path, name: &str) -> std::path::PathBuf {
    let archive = entry.with_file_name(name);
    let output = std::process::Command::new(squidc_bin())
        .arg("dependencies")
        .arg(entry)
        .arg(&archive)
        .args(["--prelude", "none"])
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    archive
}

pub(super) fn with_source_and_archive(
    main: &str,
    name: &str,
    library: &str,
    mut exercise: impl FnMut(&mut ProjectClient),
) {
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", main).unwrap();
    project.write(name, library).unwrap();
    let archive = pack_dependencies(&entry, &format!("{name}dep"));
    for dependencies in [None, Some(archive)] {
        let options = BuildOptions {
            dependencies,
            ..no_prelude()
        };
        exercise(&mut session(&entry, options, 30));
    }
}

pub(super) fn validated_guest(result: &BuildResult) -> GuestInstance {
    validate_wasm(result.wasm()).unwrap();
    guest(result)
}

pub(super) fn wave_guest(source: &str, options: &BuildOptions) -> GuestInstance {
    validated_guest(&overlay_build(source, options, 30))
}

#[track_caller]
pub(super) fn assert_unreachable(guest: &mut GuestInstance, name: &str, arg: AbiValue) {
    let trap = guest.call_expect_trap(name, arg);
    assert!(
        trap.message.to_lowercase().contains("unreachable"),
        "{trap:?}"
    );
}

pub(super) fn memory_bytes(guest: &GuestInstance) -> u64 {
    let runtime = &guest.runtime;
    let memory = runtime
        .instance
        .export(&runtime.store, "squid:memory")
        .unwrap();
    let wtime_runtime::ExternalType::Memory(ty) = runtime.store.external_type(memory).unwrap()
    else {
        panic!("expected exported guest memory")
    };
    ty.limits.min << ty.page_size_log2
}

pub(super) fn read_leb(bytes: &mut &[u8]) -> usize {
    let mut value = 0;
    for shift in (0..35).step_by(7) {
        let (byte, tail) = bytes.split_first().expect("truncated LEB128");
        *bytes = tail;
        value |= usize::from(byte & 0x7f) << shift;
        if byte & 0x80 == 0 {
            return value;
        }
    }
    panic!("invalid Wasm u32 LEB128")
}

pub(super) fn standard_section_if_present(wasm: &[u8], id: u8) -> Option<&[u8]> {
    let mut sections = &wasm[8..];
    while let Some((&section_id, rest)) = sections.split_first() {
        sections = rest;
        let size = read_leb(&mut sections);
        let (section, rest) = sections.split_at(size);
        if section_id == id {
            return Some(section);
        }
        sections = rest;
    }
    None
}

pub(super) fn standard_section(wasm: &[u8], id: u8) -> &[u8] {
    standard_section_if_present(wasm, id).unwrap_or_else(|| panic!("missing Wasm section {id}"))
}

pub(super) fn reject_cli(source: &str, code: &str) {
    let result = build(source, &BuildOptions::default(), CompilerMode::Cli);
    result.assert_fails_with_code(code);
    assert_eq!(result.diagnostics[0].code, code);
    assert!(result.wasm.is_none());
    assert_eq!(
        result.raw_response.get("success").unwrap().as_bool(),
        Some(false)
    );
    result.assert_no_memory_leak();
}

pub(super) fn strict_compile(source: &str, check_only: bool) -> BuildResult {
    let opts = BuildOptions {
        check_only,
        emit_test_metadata: !check_only,
        ..BuildOptions::default()
    };
    let result =
        compile_project_with([("proof.sq", source)], "proof.sq", &opts, CompilerMode::Cli).unwrap();
    assert_eq!(result.stderr, "");
    if !check_only {
        result.assert_ok();
    }
    result
}

pub(super) fn reject_index_proof(source: &str, code: &str) {
    let result = strict_compile(source, true);
    result.assert_fails_with_code(code);
    assert_eq!(
        result
            .diagnostics
            .iter()
            .map(|d| d.code.as_str())
            .collect::<Vec<_>>(),
        [code],
        "{source}"
    );
}

pub(super) fn assert_no_bounds(result: &BuildResult, matches: impl Fn(&TrapMetadataEntry) -> bool) {
    let bounds: Vec<_> = parse_trap_metadata(result.wasm())
        .unwrap()
        .into_iter()
        .filter(|trap| trap.kind == TrapKind::Bounds && matches(trap))
        .collect();
    assert!(bounds.is_empty(), "{bounds:?}");
}

pub(super) fn source_span<'a>(source: &'a str, trap: &TrapMetadataEntry) -> &'a str {
    source
        .get(trap.start as usize..trap.end as usize)
        .unwrap_or_default()
}

pub(super) fn byte_array<const N: usize>(values: [u8; N]) -> AbiValue {
    AbiValue::Array(values.into_iter().map(AbiValue::U8).collect())
}

pub(super) fn machine_ops(
    guest: &squid_cli::test_harness::GuestInstance,
    wasm: &[u8],
) -> (ExternalType, Vec<u8>) {
    assert!(standard_section_if_present(wasm, 2).is_none());
    let (_, _, index) = guest
        .guest
        .module()
        .exports()
        .into_iter()
        .find(|(name, _, _)| *name == "run")
        .unwrap();
    let runtime = &guest.runtime;
    let export = runtime.instance.export(&runtime.store, "run").unwrap();
    let signature = runtime.store.external_type(export).unwrap();
    let mut code = standard_section(wasm, 10);
    let count = read_leb(&mut code);
    assert!((index as usize) < count);
    for _ in 0..index {
        let length = read_leb(&mut code);
        code = &code[length..];
    }
    let length = read_leb(&mut code);
    (signature, code[..length].to_vec())
}

pub(super) fn assert_returned_i32(outcome: RunOutcome, expected: i32) {
    let RunOutcome::Returned(values) = outcome else {
        panic!("expected returned I32, got {outcome:?}")
    };
    assert!(
        matches!(values.as_slice(), [Value::I32(value)] if *value == expected),
        "{values:?}, expected {expected}"
    );
}
