use squid_cli::diag::JsonValue;
use squid_cli::test_harness::{
    AbiValue, BuildOptions, BuildResult, CompilerMode, GuestInstance, TempProject,
    compile_source_with,
};

pub(crate) fn no_prelude() -> BuildOptions {
    BuildOptions {
        prelude: None,
        ..BuildOptions::default()
    }
}

#[track_caller]
pub(crate) fn build(source: &str, options: &BuildOptions, mode: CompilerMode) -> BuildResult {
    let result = compile_source_with(source, options, mode).unwrap();
    result.assert_ok();
    if mode == CompilerMode::Cli {
        result.assert_no_memory_leak();
    }
    result
}

#[track_caller]
pub(crate) fn guest(source: &str) -> GuestInstance {
    GuestInstance::new(build(source, &BuildOptions::default(), CompilerMode::Cli).wasm()).unwrap()
}

#[track_caller]
pub(crate) fn session_guest(source: &str) -> GuestInstance {
    overlay_guest(source, no_prelude())
}

#[track_caller]
pub(crate) fn overlay_guest(source: &str, options: BuildOptions) -> GuestInstance {
    let project = TempProject::new().unwrap();
    let mut compiler = project.open("main.sq", options).unwrap();
    compiler.update("main.sq", source);
    let result = compiler.build().unwrap();
    let instance = GuestInstance::new(result.assert_ok().wasm()).unwrap();
    assert!(!project.path().join("main.sq").exists());
    compiler.close().unwrap();
    instance
}

pub(crate) fn u32s(values: impl IntoIterator<Item = u32>) -> AbiValue {
    AbiValue::Array(values.into_iter().map(AbiValue::U32).collect())
}

pub(crate) fn f32s(values: impl IntoIterator<Item = f32>) -> AbiValue {
    AbiValue::Array(values.into_iter().map(AbiValue::F32).collect())
}

pub(crate) const WASM_HEADER: &[u8] = b"\0asm\x01\0\0\0";

pub(crate) fn leb(mut number: u32) -> Vec<u8> {
    let mut bytes = Vec::new();
    while number >= 128 {
        bytes.push((number as u8 & 127) | 128);
        number >>= 7;
    }
    bytes.push(number as u8);
    bytes
}

pub(crate) fn name(text: &str) -> Vec<u8> {
    [
        leb(text.len().try_into().unwrap()),
        text.as_bytes().to_vec(),
    ]
    .concat()
}

pub(crate) fn section(id: u8, content: &[u8]) -> Vec<u8> {
    [
        vec![id],
        leb(content.len().try_into().unwrap()),
        content.to_vec(),
    ]
    .concat()
}

pub(crate) fn custom(name_: &str, payload: &[u8]) -> Vec<u8> {
    section(0, &[name(name_), payload.to_vec()].concat())
}

pub(crate) fn with_custom(name: &str, sections: &[&[u8]]) -> Vec<u8> {
    let mut wasm = WASM_HEADER.to_vec();
    for payload in sections {
        wasm.extend(custom(name, payload));
    }
    wasm
}

#[track_caller]
pub(crate) fn field<'a>(value: &'a JsonValue, key: &str) -> &'a JsonValue {
    value
        .get(key)
        .unwrap_or_else(|| panic!("missing {key} in {value:?}"))
}

#[track_caller]
pub(crate) fn string<'a>(value: &'a JsonValue, key: &str) -> &'a str {
    field(value, key).as_str().unwrap()
}

#[track_caller]
pub(crate) fn number(value: &JsonValue, key: &str) -> u64 {
    field(value, key).as_u64().unwrap()
}

#[track_caller]
pub(crate) fn array<'a>(value: &'a JsonValue, key: &str) -> &'a [JsonValue] {
    field(value, key).as_array().unwrap()
}
