use squid_cli::test_harness::{AbiValue, BuildOptions, BuildResult, GuestInstance, compile_source};
use squid_cli::wasm_abi::GuestError;
use wtime_runtime::{External, Memory, RunOutcome, Value};

pub fn no_prelude() -> BuildOptions {
    BuildOptions {
        prelude: None,
        ..BuildOptions::default()
    }
}

#[track_caller]
pub fn build(source: &str, options: &BuildOptions) -> BuildResult {
    let result = compile_source(source, options).expect("compiler execution failed");
    result.assert_ok().assert_no_memory_leak();
    result
}

#[track_caller]
pub fn instantiate(result: &BuildResult) -> GuestInstance {
    GuestInstance::new(result.wasm()).expect("validated Wasm must instantiate")
}

#[track_caller]
pub fn run(source: &str) -> GuestInstance {
    run_with(source, &BuildOptions::default())
}

#[track_caller]
pub fn run_with(source: &str, options: &BuildOptions) -> GuestInstance {
    instantiate(&build(source, options))
}

#[track_caller]
pub fn reject(source: &str, code: &str) {
    reject_with(source, code, None, &BuildOptions::default());
}

#[track_caller]
pub fn reject_with(source: &str, code: &str, message: Option<&str>, options: &BuildOptions) {
    let result = compile_source(source, options).expect("compiler execution failed");
    assert_rejection(&result, code, message);
}

#[track_caller]
pub fn assert_rejection(result: &BuildResult, code: &str, message: Option<&str>) {
    assert!(
        !result.ok && result.wasm.is_none(),
        "expected {code}: {result:?}"
    );
    let diagnostic = result.diagnostics.first().expect("expected a diagnostic");
    assert_eq!(diagnostic.code, code, "{diagnostic:?}");
    if let Some(message) = message {
        assert_eq!(diagnostic.message, message);
    }
    result.assert_no_memory_leak();
}

#[track_caller]
pub fn reject_at(source: &str, code: &str, message: Option<&str>, start: usize, case: &str) {
    let result =
        compile_source(source, &BuildOptions::default()).expect("compiler execution failed");
    let end = start
        + source[start..]
            .find('\n')
            .expect("statement ends on this line");
    assert_rejection(&result, code, message);
    let diagnostic = &result.diagnostics[0];
    assert_eq!((diagnostic.start, diagnostic.end), (start, end), "{case}");
}

#[track_caller]
pub fn call(guest: &mut GuestInstance, name: &str, arg: AbiValue, expected: AbiValue) {
    let actual = guest
        .call(name, &arg)
        .unwrap_or_else(|error| panic!("{name}({arg:?}): {error}"));
    match (&actual, &expected) {
        (AbiValue::F32(a), AbiValue::F32(b)) => {
            assert!(
                a.to_bits() == b.to_bits() || (a.is_nan() && b.is_nan()),
                "{name}({arg:?}): expected {b:?}, got {a:?}"
            );
        }
        _ => assert_eq!(actual, expected, "{name}({arg:?})"),
    }
}

pub fn words(items: impl IntoIterator<Item = u32>) -> AbiValue {
    AbiValue::Array(items.into_iter().map(AbiValue::U32).collect())
}

#[track_caller]
pub fn assert_float_array(actual: AbiValue, expected: &[f32]) {
    let AbiValue::Array(actual) = actual else {
        panic!("expected F32 array, got {actual:?}")
    };
    assert_eq!(actual.len(), expected.len());
    for (index, (actual, expected)) in actual.into_iter().zip(expected).enumerate() {
        let AbiValue::F32(actual) = actual else {
            panic!("expected F32 at {index}, got {actual:?}")
        };
        assert_eq!(
            actual.to_bits(),
            expected.to_bits(),
            "at {index}: {actual:?} vs {expected:?}"
        );
    }
}

#[track_caller]
pub fn assert_callback_panic(result: Result<AbiValue, GuestError>, expected: &str) {
    use squid_cli::wasm_abi::TrapKind;

    let Err(GuestError::Trap {
        message,
        trap: Some(site),
    }) = result
    else {
        panic!("expected callback invocation to trap with {expected:?}, got {result:?}");
    };
    assert_eq!(site.kind, TrapKind::Panic);
    assert_eq!(site.message, expected);
    assert!(
        message.starts_with(&format!("panic: {expected}")),
        "{message}"
    );
}

pub fn memory(guest: &GuestInstance) -> Memory {
    let runtime = &guest.runtime;
    let External::Memory(memory) = runtime
        .instance
        .export(&runtime.store, "squid:memory")
        .unwrap()
    else {
        panic!("expected exported linear memory")
    };
    memory
}

pub fn memory_bytes(guest: &GuestInstance) -> u64 {
    const PAGE: u64 = 65_536;
    let memory = memory(guest);
    let store = &guest.runtime.store;
    // The pinned wtime API exposes bounds-checked reads; probe one byte per
    // candidate page to find the first page outside the current allocation.
    let present = |page| store.read_memory(memory, page * PAGE, 1).is_ok();
    let mut upper = 1;
    while present(upper - 1) {
        upper *= 2;
    }
    let mut lower = upper / 2;
    while lower < upper {
        let middle = lower + (upper - lower) / 2;
        if present(middle) {
            lower = middle + 1;
        } else {
            upper = middle;
        }
    }
    lower * PAGE
}

#[track_caller]
pub fn raw_call(guest: &mut GuestInstance, name: &str, args: &[Value]) -> Vec<Value> {
    match guest.runtime.invoke_raw(name, args).unwrap() {
        RunOutcome::Returned(values) => values,
        other => panic!("expected {name} to return, got {other:?}"),
    }
}

#[track_caller]
pub fn reject_case(case: &str, source: &str, code: &str) {
    let result =
        compile_source(source, &BuildOptions::default()).expect("compiler execution failed");
    assert_eq!(
        result.diagnostics.first().map(|d| d.code.as_str()),
        Some(code),
        "{case}: {:?}",
        result.diagnostics
    );
    assert_rejection(&result, code, None);
}

pub fn record_u32(
    guest: &mut GuestInstance,
    name: &str,
    calls: &std::sync::Arc<std::sync::Mutex<Vec<u32>>>,
) -> Result<AbiValue, GuestError> {
    let calls = std::sync::Arc::clone(calls);
    guest.call_with_callback(name, move |arg| {
        let AbiValue::U32(value) = arg else {
            panic!("expected U32, got {arg:?}")
        };
        calls.lock().unwrap().push(value);
        Ok(arg)
    })
}

#[track_caller]
pub fn startup_trap(wasm: &[u8]) {
    use wtime_runtime::{Config, Engine, ErrorKind, Linker, Store};

    let engine = Engine::new(Config::default()).unwrap();
    let module = engine
        .compile(wasm)
        .expect("startup trap fixture must validate");
    let mut store = Store::new(&engine);
    match Linker::new(&engine).instantiate(&mut store, &module) {
        Err(error) => assert_eq!(error.kind, ErrorKind::Trap, "{error}"),
        Ok(_) => panic!("expected the Wasm start function to trap"),
    }
}

#[track_caller]
pub fn format_source(source: &str) -> String {
    use squid_cli::test_harness::squid_command;
    use std::{io::Write, process::Stdio};

    let mut cmd = squid_command()
        .args(["fmt", "--stdin"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    cmd.stdin
        .take()
        .unwrap()
        .write_all(source.as_bytes())
        .unwrap();
    let output = cmd.wait_with_output().unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout).unwrap()
}

pub fn read_uleb(bytes: &mut &[u8]) -> u32 {
    let mut value = 0;
    for shift in (0..32).step_by(7) {
        let (byte, rest) = bytes.split_first().expect("truncated ULEB128");
        *bytes = rest;
        let part = u32::from(byte & 0x7f);
        assert!(shift < 28 || part <= 0xf, "oversized Wasm u32");
        value |= part << shift;
        if byte & 0x80 == 0 {
            return value;
        }
    }
    panic!("invalid Wasm u32")
}

pub fn sections(wasm: &[u8]) -> impl Iterator<Item = (u8, &[u8])> {
    let mut bytes = wasm
        .strip_prefix(b"\0asm\x01\0\0\0")
        .expect("expected Wasm header");
    std::iter::from_fn(move || {
        let (&id, rest) = bytes.split_first()?;
        bytes = rest;
        let size = read_uleb(&mut bytes) as usize;
        let (payload, rest) = bytes.split_at(size);
        bytes = rest;
        Some((id, payload))
    })
}

pub fn assert_no_imports(wasm: &[u8]) {
    if let Some((_, mut payload)) = sections(wasm).find(|(id, _)| *id == 2) {
        assert_eq!(read_uleb(&mut payload), 0);
    }
}

pub fn memory_limits_flag(wasm: &[u8]) -> u32 {
    let (_, mut payload) = sections(wasm)
        .find(|(id, _)| *id == 5)
        .expect("memory section");
    assert!(read_uleb(&mut payload) > 0, "no defined memories");
    read_uleb(&mut payload)
}

pub fn named_function(guest: &GuestInstance, target: &str) -> wtime_runtime::Func {
    let sections = guest.custom_sections("name").unwrap();
    let [mut names] = sections
        .as_slice()
        .try_into()
        .expect("expected one Wasm name section");
    while let Some((&id, rest)) = names.split_first() {
        names = rest;
        let size = read_uleb(&mut names) as usize;
        let (mut subsection, rest) = names.split_at(size);
        names = rest;
        if id != 1 {
            continue;
        }
        for _ in 0..read_uleb(&mut subsection) {
            let index = read_uleb(&mut subsection);
            let len = read_uleb(&mut subsection) as usize;
            let (name, rest) = subsection.split_at(len);
            subsection = rest;
            let name = std::str::from_utf8(name).unwrap();
            if name.split('#').next() == Some(target) {
                let runtime = &guest.runtime;
                return runtime.instance.function(&runtime.store, index).unwrap();
            }
        }
    }
    panic!("missing internal Wasm function {target}");
}
