use squid_cli::test_harness::{
    BuildOptions, BuildResult, GuestInstance, compile_expected_failure, compile_project,
    compile_source, validate_wasm,
};
use squid_cli::wasm_abi::extract_custom_sections;
use std::collections::{BTreeMap, BTreeSet};
use wtime_runtime::{
    Config, Engine, Error, ErrorKind, External, ExternalKind, Instance, Linker, Memory, Module,
    RunOutcome, Store, Value,
};

pub(super) use squid_cli::test_harness::AbiValue::{
    self, Array, Bool, Bytes, F32, F64, I32, I64, Text, U8, U32, U64, Unit,
};

#[track_caller]
pub(super) fn build(source: &str) -> BuildResult {
    build_with(source, &BuildOptions::default())
}

#[track_caller]
pub(super) fn build_with(source: &str, options: &BuildOptions) -> BuildResult {
    checked(compile_source(source, options).unwrap())
}

#[track_caller]
pub(super) fn build_project(files: &[(&str, &str)], options: &BuildOptions) -> BuildResult {
    checked(compile_project(files.iter().copied(), "main.sq", options).unwrap())
}

#[track_caller]
pub(super) fn checked(result: BuildResult) -> BuildResult {
    result.assert_ok().assert_no_memory_leak();
    validate_wasm(result.wasm()).unwrap();
    result
}

#[track_caller]
pub(super) fn reject(source: &str, code: &str) {
    let result = compile_expected_failure(source, code);
    assert_eq!(result.diagnostics[0].code, code, "{:?}", result.diagnostics);
    result.assert_no_memory_leak();
}

#[track_caller]
pub(super) fn guest(result: &BuildResult) -> GuestInstance {
    GuestInstance::new(result.wasm()).unwrap()
}

#[track_caller]
pub(super) fn compile(source: &str) -> GuestInstance {
    guest(&build(source))
}

#[track_caller]
pub(super) fn check(guest: &mut GuestInstance, name: &str, input: AbiValue, expected: AbiValue) {
    let actual = guest
        .call(name, &input)
        .unwrap_or_else(|error| panic!("{name}({input:?}): {error}"));
    assert_value(&actual, &expected, name);
}

#[track_caller]
pub(super) fn check_constant(guest: &GuestInstance, name: &str, expected: AbiValue) {
    assert_value(&guest.read_constant(name).unwrap(), &expected, name);
}

#[track_caller]
fn assert_value(actual: &AbiValue, expected: &AbiValue, name: &str) {
    match (actual, expected) {
        (F32(a), F32(b)) if a.is_nan() && b.is_nan() => {}
        (F32(a), F32(b)) => assert_eq!(a.to_bits(), b.to_bits(), "{name}: {a:?} vs {b:?}"),
        (Array(a), Array(b)) => {
            assert_eq!(a.len(), b.len(), "{name}");
            for (a, b) in a.iter().zip(b) {
                assert_value(a, b, name);
            }
        }
        _ => assert_eq!(actual, expected, "{name}"),
    }
}

pub(super) fn words(values: impl IntoIterator<Item = u32>) -> AbiValue {
    Array(values.into_iter().map(U32).collect())
}

pub(super) fn floats(values: impl IntoIterator<Item = f32>) -> AbiValue {
    Array(values.into_iter().map(F32).collect())
}

pub(super) fn bytes(values: impl AsRef<[u8]>) -> AbiValue {
    Bytes(values.as_ref().to_vec())
}

pub(super) const PAGE: u64 = 65_536;

pub(super) fn memory(store: &Store, instance: Instance) -> Memory {
    for name in ["squid:memory", "memory"] {
        if let Ok(External::Memory(memory)) = instance.export(store, name) {
            return memory;
        }
    }
    panic!("expected exported Wasm memory");
}

pub(super) fn memory_bytes(store: &Store, instance: Instance) -> u64 {
    let mem = memory(store, instance);
    // Probe individual pages through the runtime rather than copying the
    // resident memory into Rust.
    let has_page = |page| store.read_memory(mem, page * PAGE, 1).is_ok();
    let mut end = 1;
    while has_page(end) {
        end *= 2;
    }
    let mut start = 0;
    while start < end {
        let mid = start + (end - start) / 2;
        if has_page(mid) {
            start = mid + 1;
        } else {
            end = mid;
        }
    }
    start * PAGE
}

pub(super) fn guest_memory_bytes(guest: &GuestInstance) -> u64 {
    memory_bytes(&guest.runtime.store, guest.runtime.instance)
}

pub(super) struct RawModule {
    engine: Engine,
    pub module: Module,
}

impl RawModule {
    pub fn new(wasm: &[u8], config: Config) -> Self {
        let engine = Engine::new(config).unwrap();
        let module = engine.compile(wasm).unwrap();
        Self { engine, module }
    }

    pub fn instantiate(&self) -> Result<(Store, Instance), Error> {
        let mut store = Store::new(&self.engine);
        let instance = Linker::new(&self.engine).instantiate(&mut store, &self.module)?;
        Ok((store, instance))
    }
}

pub(super) fn invoke_raw(
    store: &mut Store,
    instance: Instance,
    name: &str,
    args: &[Value],
) -> Result<RunOutcome, Error> {
    let External::Func(func) = instance.export(store, name).unwrap() else {
        panic!("{name} must be a Wasm function");
    };
    store.invoke(func, args)
}

#[track_caller]
pub(super) fn raw_u32(store: &mut Store, instance: Instance, name: &str, args: &[u32]) -> u32 {
    let args: Vec<_> = args.iter().map(|&x| Value::I32(x as i32)).collect();
    let result = invoke_raw(store, instance, name, &args).unwrap();
    let RunOutcome::Returned(values) = result else {
        panic!("{name}: {result:?}")
    };
    let [Value::I32(value)] = values.as_slice() else {
        panic!("{name}: {values:?}")
    };
    *value as u32
}

#[track_caller]
pub(super) fn assert_start_trap(result: &BuildResult) {
    let raw = RawModule::new(result.wasm(), Config::default());
    match raw.instantiate() {
        Err(error) => assert_eq!(error.kind, ErrorKind::Trap, "{error}"),
        Ok(_) => panic!("expected the Wasm start function to trap"),
    }
}

pub(super) struct Reader<'a>(pub &'a [u8]);

impl<'a> Reader<'a> {
    pub fn take(&mut self, len: usize) -> &'a [u8] {
        let (head, rest) = self.0.split_at(len);
        self.0 = rest;
        head
    }

    pub fn byte(&mut self) -> u8 {
        self.take(1)[0]
    }

    pub fn leb(&mut self) -> u64 {
        let mut value = 0;
        for shift in (0..64).step_by(7) {
            let byte = self.byte();
            value |= u64::from(byte & 0x7f) << shift;
            if byte & 0x80 == 0 {
                return value;
            }
        }
        panic!("unterminated Wasm LEB128")
    }

    pub fn sized(&mut self) -> Reader<'a> {
        let size = usize::try_from(self.leb()).unwrap();
        Reader(self.take(size))
    }

    pub fn name(&mut self) -> &'a str {
        std::str::from_utf8(self.sized().0).unwrap()
    }
}

fn section(wasm: &[u8], target: u8) -> Reader<'_> {
    assert_eq!(&wasm[..8], b"\0asm\x01\0\0\0");
    let mut file = Reader(&wasm[8..]);
    while !file.0.is_empty() {
        let id = file.byte();
        let payload = file.sized();
        if id == target {
            return payload;
        }
    }
    panic!("missing Wasm section {target}");
}

pub(super) fn memory_maximum(wasm: &[u8]) -> u64 {
    let mut memory = section(wasm, 5);
    assert!(memory.leb() > 0);
    let flags = memory.leb();
    assert_ne!(flags & 1, 0, "expected declared maximum");
    memory.leb(); // minimum
    memory.leb()
}

pub(super) struct Functions<'a> {
    bodies: Vec<&'a [u8]>,
    pub names: BTreeMap<u32, &'a str>,
    imports: u32,
}

impl<'a> Functions<'a> {
    pub fn new(wasm: &'a [u8], module: &Module) -> Self {
        let mut code = section(wasm, 10);
        let bodies = (0..code.leb()).map(|_| code.sized().0).collect();
        assert!(code.0.is_empty());
        let mut names = BTreeMap::new();
        for payload in extract_custom_sections(wasm, "name").unwrap() {
            let mut reader = Reader(payload);
            while !reader.0.is_empty() {
                let id = reader.byte();
                let mut subsection = reader.sized();
                if id == 1 {
                    for _ in 0..subsection.leb() {
                        let index = subsection.leb().try_into().unwrap();
                        names.insert(index, subsection.name());
                    }
                    assert!(subsection.0.is_empty());
                }
            }
        }
        Self {
            bodies,
            names,
            imports: module.function_imports().len().try_into().unwrap(),
        }
    }

    pub fn export(module: &Module, name: &str) -> u32 {
        module
            .exports()
            .into_iter()
            .find(|&(n, kind, _)| n == name && kind == ExternalKind::Func)
            .unwrap_or_else(|| panic!("missing function export {name}"))
            .2
    }

    pub fn instructions(&self, index: u32) -> Option<Instructions> {
        let index = index.checked_sub(self.imports)? as usize;
        self.bodies.get(index).map(|body| scan_body(body))
    }
}

#[derive(Default)]
pub(super) struct Instructions {
    pub calls: BTreeSet<u32>,
    pub unreachable: usize,
    pub memory_fill: bool,
    pub i32_loads: BTreeSet<(u64, u64)>,
    pub i32_stores: BTreeSet<(u64, u64)>,
}

// The lowering fixtures use this subset of Wasm instructions. Fail on unknown
// forms so immediate bytes cannot be mistaken for opcodes.
fn scan_body(body: &[u8]) -> Instructions {
    let mut body = Reader(body);
    for _ in 0..body.leb() {
        body.leb();
        body.byte();
    }
    let mut found = Instructions::default();
    while !body.0.is_empty() {
        match body.byte() {
            0 => found.unreachable += 1,
            0x02..=0x04 | 0x0c | 0x0d | 0x20..=0x26 | 0x3f..=0x42 => {
                body.leb();
            }
            0x10 => {
                found.calls.insert(body.leb().try_into().unwrap());
            }
            op @ 0x28..=0x3e => {
                let (alignment, offset) = memarg(&mut body);
                if op == 0x28 {
                    found.i32_loads.insert((alignment, offset));
                }
                if op == 0x36 {
                    found.i32_stores.insert((alignment, offset));
                }
            }
            0x43 => {
                body.take(4);
            }
            0x44 => {
                body.take(8);
            }
            0xfc => match body.leb() {
                0..=7 => {}
                10 => {
                    body.leb();
                    body.leb();
                }
                11 => {
                    body.leb();
                    found.memory_fill = true;
                }
                op => panic!("unsupported Wasm 0xfc instruction {op}"),
            },
            0xfd => match body.leb() {
                0..=11 | 92 | 93 => {
                    memarg(&mut body);
                }
                12 | 13 => {
                    body.take(16);
                }
                21..=34 => {
                    body.byte();
                }
                84..=91 => {
                    memarg(&mut body);
                    body.byte();
                }
                14..=20 | 35..=83 | 94..=275 => {}
                op => panic!("unsupported Wasm SIMD instruction {op}"),
            },
            0x01 | 0x05 | 0x0b | 0x0f | 0x1a | 0x1b | 0x45..=0xc4 => {}
            op => panic!("unsupported Wasm instruction {op:#x}"),
        }
    }
    found
}

fn memarg(body: &mut Reader<'_>) -> (u64, u64) {
    let alignment = body.leb();
    if alignment & 64 != 0 {
        body.leb(); // explicit memory index
    }
    (alignment, body.leb())
}

pub(super) fn assert_word_schema(reader: &mut Reader<'_>, wire_tag: u8) {
    assert_eq!(reader.byte(), 1, "FlatFixed schema");
    assert_eq!(reader.byte(), wire_tag);
    assert_eq!(reader.leb(), 1, "one word per item");
    assert_eq!(reader.byte(), 1, "U32 word");
    reader.take(8); // schema hash
}
