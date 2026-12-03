use squid_cli::test_harness::{
    AbiValue, BuildOptions, BuildResult, GuestInstance, compile_expected_failure_with,
    compile_source,
};
use squid_cli::wasm_abi::parse_abi_manifest;
use wtime_runtime::{Config, Engine, ErrorKind, External, Linker, Store, TrapCode};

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
pub fn reject(source: &str, code: &str) -> BuildResult {
    reject_with(source, code, &BuildOptions::default())
}

#[track_caller]
pub fn reject_with(source: &str, code: &str, options: &BuildOptions) -> BuildResult {
    let result = compile_expected_failure_with(source, code, options);
    result.assert_no_memory_leak();
    assert_eq!(
        result
            .raw_response
            .get("success")
            .and_then(|value| value.as_bool()),
        Some(false),
        "{}",
        result.stdout
    );
    let diagnostic = result
        .diagnostics
        .first()
        .expect("missing compiler diagnostic");
    assert_eq!(diagnostic.code, code, "{diagnostic:?}");
    result
}

#[track_caller]
pub fn instantiate(result: &BuildResult) -> GuestInstance {
    // GuestInstance validates the Wasm during compilation.
    let guest = GuestInstance::new(result.wasm()).expect("guest instantiation failed");
    assert_eq!(guest.abi().expect("missing squid:abi").version, 8);
    guest
}

#[track_caller]
pub fn run(source: &str, test: impl FnOnce(&mut GuestInstance)) {
    run_with(source, &BuildOptions::default(), test);
}

#[track_caller]
pub fn run_with(source: &str, options: &BuildOptions, test: impl FnOnce(&mut GuestInstance)) {
    test(&mut instantiate(&build(source, options)));
}

#[track_caller]
pub fn assert_call(guest: &mut GuestInstance, name: &str, arg: AbiValue, expected: AbiValue) {
    let actual = guest
        .call(name, &arg)
        .unwrap_or_else(|error| panic!("{name}({arg:?}): {error}"));
    assert_eq!(actual, expected, "{name}({arg:?})");
}

#[track_caller]
pub fn assert_read(guest: &GuestInstance, name: &str, expected: AbiValue) {
    assert_eq!(guest.read_constant(name).unwrap(), expected, "{name}");
}

pub fn words(values: impl IntoIterator<Item = u32>) -> AbiValue {
    AbiValue::Array(values.into_iter().map(AbiValue::U32).collect())
}

pub fn floats(values: impl IntoIterator<Item = f32>) -> AbiValue {
    AbiValue::Array(values.into_iter().map(AbiValue::F32).collect())
}

pub fn array(value: AbiValue) -> Vec<AbiValue> {
    let AbiValue::Array(items) = value else {
        panic!("expected array, got {value:?}")
    };
    items
}

pub fn float_bits(value: AbiValue) -> u32 {
    let AbiValue::F32(value) = value else {
        panic!("expected F32, got {value:?}")
    };
    value.to_bits()
}

pub fn memory_bytes(guest: &GuestInstance) -> u64 {
    let runtime = &guest.runtime;
    let External::Memory(memory) = runtime
        .instance
        .export(&runtime.store, "squid:memory")
        .unwrap()
    else {
        panic!("squid:memory must be a Wasm memory")
    };
    // Empty reads succeed through the end of the memory and copy no bytes.
    // These fixtures use 32-bit linear memory.
    let mut low = 0;
    let mut high = 1u64 << 32;
    while low < high {
        let middle = low + (high - low).div_ceil(2);
        match runtime.store.read_memory(memory, middle, 0) {
            Ok(_) => low = middle,
            Err(error) if error.kind == ErrorKind::Trap && error.message == "out of bounds" => {
                high = middle - 1
            }
            Err(error) => panic!("checking squid:memory at {middle}: {error}"),
        }
    }
    low
}

#[track_caller]
pub fn assert_start_trap(source: &str, code: TrapCode) {
    let result = build(source, &BuildOptions::default());
    assert_eq!(
        parse_abi_manifest(result.wasm()).unwrap().unwrap().version,
        8
    );
    let engine = Engine::new(Config::default()).unwrap();
    let module = engine.compile(result.wasm()).expect("invalid Wasm");
    let mut store = Store::new(&engine);
    let error = Linker::new(&engine)
        .instantiate(&mut store, &module)
        .expect_err("expected a start trap");
    assert_eq!(error.kind, ErrorKind::Trap, "{error}");
    assert_eq!(error.trap_code, Some(code), "{error}");
}
