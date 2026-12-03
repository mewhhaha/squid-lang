use squid_cli::test_harness::{
    AbiValue, BuildOptions, BuildResult, CompilerMode, GuestInstance, TempProject,
    compile_source_with, validate_wasm,
};
use squid_cli::wasm_abi::WtimeInstance;
use std::sync::{Arc, Mutex};
use wtime_runtime::{External, RunOutcome, Value};

#[track_caller]
pub fn build(source: &str, options: &BuildOptions) -> BuildResult {
    let result = compile_source_with(source, options, CompilerMode::Cli).unwrap();
    result.assert_ok().assert_no_memory_leak();
    validate_wasm(result.wasm()).unwrap();
    result
}

#[track_caller]
pub fn run(source: &str) -> GuestInstance {
    GuestInstance::new(build(source, &BuildOptions::default()).wasm()).unwrap()
}

#[track_caller]
pub fn run_session(source: &str) -> GuestInstance {
    let project = TempProject::new().unwrap();
    let mut client = project.open("main.sq", BuildOptions::default()).unwrap();
    client.update("main.sq", source);
    let result = client.build().unwrap();
    result.assert_ok();
    let guest = GuestInstance::new(result.wasm()).unwrap();
    client.close().unwrap();
    guest
}

pub fn no_prelude() -> BuildOptions {
    BuildOptions {
        prelude: None,
        ..BuildOptions::default()
    }
}

#[track_caller]
pub fn reject(source: &str, code: &str) -> BuildResult {
    reject_with(source, code, &BuildOptions::default())
}

#[track_caller]
pub fn reject_with(source: &str, code: &str, options: &BuildOptions) -> BuildResult {
    let result = compile_source_with(source, options, CompilerMode::Cli).unwrap();
    assert!(
        !result.ok && result.wasm.is_none(),
        "expected rejection {code}"
    );
    assert_eq!(
        result.diagnostics.first().map(|d| d.code.as_str()),
        Some(code),
        "{source}\n{:?}",
        result.diagnostics
    );
    result.assert_no_memory_leak();
    result
}

pub fn words(values: impl IntoIterator<Item = u32>) -> AbiValue {
    AbiValue::Array(values.into_iter().map(AbiValue::U32).collect())
}

pub fn floats(values: impl IntoIterator<Item = f32>) -> AbiValue {
    AbiValue::Array(values.into_iter().map(AbiValue::F32).collect())
}

#[track_caller]
pub fn as_u32(value: AbiValue) -> u32 {
    let AbiValue::U32(value) = value else {
        panic!("expected U32, got {value:?}")
    };
    value
}

#[track_caller]
pub fn as_f32(value: AbiValue) -> f32 {
    let AbiValue::F32(value) = value else {
        panic!("expected F32, got {value:?}")
    };
    value
}

#[track_caller]
pub fn assert_f32(actual: f32, expected: f32) {
    if expected.is_nan() {
        assert!(actual.is_nan(), "expected NaN, got {actual}");
    } else {
        assert_eq!(
            actual.to_bits(),
            expected.to_bits(),
            "expected {expected:?}, got {actual:?}"
        );
    }
}

// Probe page ends through the runtime's checked memory read API.
pub fn memory_bytes(guest: &GuestInstance, name: &str) -> u64 {
    const PAGE_BYTES: u64 = 65_536;
    let runtime = &guest.runtime;
    let Ok(External::Memory(memory)) = runtime.instance.export(&runtime.store, name) else {
        return 0;
    };
    let page_exists = |pages| {
        runtime
            .store
            .read_memory(memory, pages * PAGE_BYTES - 1, 1)
            .is_ok()
    };
    let mut low = 0;
    let mut high = 1;
    while page_exists(high) {
        low = high;
        high *= 2;
    }
    while high - low > 1 {
        let middle = (low + high) / 2;
        if page_exists(middle) {
            low = middle;
        } else {
            high = middle;
        }
    }
    low * PAGE_BYTES
}

#[derive(Clone, Default)]
pub struct Trace(Arc<Mutex<Vec<u32>>>);

impl Trace {
    pub fn push(&self, value: u32) {
        self.0.lock().unwrap().push(value);
    }

    pub fn take(&self) -> Vec<u32> {
        std::mem::take(&mut *self.0.lock().unwrap())
    }
}

pub fn records(output: &std::process::Output) -> Vec<squid_cli::diag::JsonValue> {
    std::str::from_utf8(&output.stdout)
        .unwrap()
        .lines()
        .filter(|line| !line.trim().is_empty())
        .map(|line| squid_cli::diag::parse_json(line).unwrap())
        .collect()
}

pub fn reclaimed_owners(runtime: &mut WtimeInstance) -> i32 {
    let RunOutcome::Returned(values) = runtime.invoke_raw("squid:finish_invocation", &[]).unwrap()
    else {
        panic!("finish_invocation did not return");
    };
    let [Value::I32(count)] = values.as_slice() else {
        panic!("finish_invocation returned {values:?}");
    };
    *count
}
