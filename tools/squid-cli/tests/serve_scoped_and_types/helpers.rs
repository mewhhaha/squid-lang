pub(super) use squid_cli::test_harness::{
    AbiValue, BuildOptions, BuildResult, CompilerMode, GuestInstance, ProjectClient, TempProject,
};
use squid_cli::test_harness::{compile_source_with, validate_wasm};

pub(super) fn without_prelude() -> BuildOptions {
    BuildOptions {
        prelude: None,
        ..BuildOptions::default()
    }
}

#[track_caller]
pub(super) fn build(source: &str, options: &BuildOptions, mode: CompilerMode) -> BuildResult {
    let result = compile_source_with(source, options, mode).unwrap();
    result.assert_ok();
    if mode == CompilerMode::Cli {
        result.assert_no_memory_leak();
    }
    result
}

#[track_caller]
pub(super) fn instantiate(result: &BuildResult) -> GuestInstance {
    validate_wasm(result.wasm()).unwrap();
    GuestInstance::new(result.wasm()).unwrap()
}

#[track_caller]
pub(super) fn cli(source: &str, options: &BuildOptions) -> GuestInstance {
    instantiate(&build(source, options, CompilerMode::Cli))
}

#[track_caller]
pub(super) fn session(source: &str, options: &BuildOptions) -> GuestInstance {
    instantiate(&build(source, options, CompilerMode::Session))
}

#[track_caller]
pub(super) fn reject(source: &str, code: &str, options: &BuildOptions) {
    let result = compile_source_with(source, options, CompilerMode::Cli).unwrap();
    assert_eq!(
        result.diagnostics.first().map(|d| d.code.as_str()),
        Some(code),
        "{result:?}"
    );
    assert!(!result.ok && result.wasm.is_none());
    assert_eq!(
        result.raw_response.get("success").and_then(|v| v.as_bool()),
        Some(false)
    );
    result.assert_no_memory_leak();
}

#[track_caller]
pub(super) fn call(guest: &mut GuestInstance, name: &str, input: impl IntoAbi) -> AbiValue {
    guest
        .call(name, input.into_abi())
        .unwrap_or_else(|e| panic!("{name}: {e}"))
}

#[track_caller]
pub(super) fn check(
    guest: &mut GuestInstance,
    name: &str,
    input: impl IntoAbi,
    output: impl IntoAbi,
) {
    assert_eq!(call(guest, name, input), output.into_abi(), "{name}");
}

#[track_caller]
pub(super) fn trap(guest: &mut GuestInstance, name: &str, input: impl IntoAbi) -> String {
    guest.call_expect_trap(name, input.into_abi()).message
}

pub(super) fn words(values: impl IntoIterator<Item = u32>) -> AbiValue {
    AbiValue::Array(values.into_iter().map(AbiValue::U32).collect())
}

pub(super) fn word_bits(value: AbiValue) -> Vec<u32> {
    let AbiValue::Array(values) = value else {
        panic!("expected array, got {value:?}")
    };
    values
        .into_iter()
        .map(|value| match value {
            AbiValue::U32(value) => value,
            AbiValue::F32(value) => value.to_bits(),
            other => panic!("expected U32 or F32, got {other:?}"),
        })
        .collect()
}

#[track_caller]
pub(super) fn check_floats(
    guest: &mut GuestInstance,
    name: &str,
    input: impl IntoAbi,
    expected: impl IntoIterator<Item = f32>,
) {
    let AbiValue::Array(actual) = call(guest, name, input) else {
        panic!("expected F32 array from {name}")
    };
    let expected: Vec<_> = expected.into_iter().collect();
    assert_eq!(actual.len(), expected.len(), "{name}");
    for (i, (actual, expected)) in actual.into_iter().zip(expected).enumerate() {
        let AbiValue::F32(actual) = actual else {
            panic!("expected F32 from {name}")
        };
        assert_float(actual, expected, &format!("{name}[{i}]"));
    }
}

#[track_caller]
pub(super) fn assert_float(actual: f32, expected: f32, context: &str) {
    assert!(
        (actual.is_nan() && expected.is_nan()) || actual.to_bits() == expected.to_bits(),
        "{context}: {actual:?} ({:#x}) != {expected:?} ({:#x})",
        actual.to_bits(),
        expected.to_bits()
    );
}

pub(super) fn project(
    options: BuildOptions,
    files: &[(&str, &str)],
) -> (TempProject, ProjectClient) {
    let temp = TempProject::new().unwrap();
    for (path, source) in files {
        temp.write(path, source).unwrap();
    }
    let client = temp.open("main.sq", options).unwrap();
    (temp, client)
}

pub(super) trait IntoAbi {
    fn into_abi(self) -> AbiValue;
}

impl IntoAbi for AbiValue {
    fn into_abi(self) -> AbiValue {
        self
    }
}

macro_rules! scalar_abi {
    ($($ty:ty => $variant:ident),+) => {
        $(impl IntoAbi for $ty {
            fn into_abi(self) -> AbiValue { AbiValue::$variant(self) }
        })+
    };
}

scalar_abi!(u32 => U32, f32 => F32, bool => Bool);

use squid_cli::wasm_abi::extract_custom_sections;
use std::collections::BTreeMap;
use wtime_runtime::{External, Module};

const PAGE: u64 = 65_536;

pub(super) fn memory_bytes(guest: &GuestInstance) -> u64 {
    let store = &guest.runtime.store;
    let instance = guest.runtime.instance;
    let Some(memory) = ["squid:memory", "memory"].into_iter().find_map(|name| {
        if let Ok(External::Memory(memory)) = instance.export(store, name) {
            Some(memory)
        } else {
            None
        }
    }) else {
        return 0;
    };
    let has_page = |page| store.read_memory(memory, page * PAGE, 1).is_ok();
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

struct Reader<'a>(pub &'a [u8]);

impl<'a> Reader<'a> {
    fn take(&mut self, len: usize) -> &'a [u8] {
        let (head, rest) = self.0.split_at(len);
        self.0 = rest;
        head
    }

    fn byte(&mut self) -> u8 {
        self.take(1)[0]
    }

    fn leb(&mut self) -> u64 {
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

    fn sized(&mut self) -> Reader<'a> {
        let size = usize::try_from(self.leb()).unwrap();
        Reader(self.take(size))
    }

    fn name(&mut self) -> &'a str {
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

pub(super) struct Functions<'a> {
    bodies: Vec<&'a [u8]>,
    names: BTreeMap<u32, &'a str>,
    imports: u32,
}

impl<'a> Functions<'a> {
    pub fn new(wasm: &'a [u8], module: &'a Module) -> Self {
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
        for (name, kind, index) in module.exports() {
            if kind == wtime_runtime::ExternalKind::Func {
                names.entry(index).or_insert(name);
            }
        }
        Self {
            bodies,
            names,
            imports: module.function_imports().len().try_into().unwrap(),
        }
    }

    pub fn all(&self) -> impl Iterator<Item = (Option<&str>, Vec<u32>)> + '_ {
        self.bodies.iter().enumerate().map(|(index, body)| {
            let index = self.imports + u32::try_from(index).unwrap();
            (self.names.get(&index).copied(), scan_body(body))
        })
    }
}

// The lowering fixtures use this subset of Wasm instructions. Fail on unknown
// forms so immediate bytes cannot be mistaken for opcodes.
fn scan_body(body: &[u8]) -> Vec<u32> {
    let mut body = Reader(body);
    for _ in 0..body.leb() {
        body.leb();
        body.byte();
    }
    let mut found = Vec::new();
    while !body.0.is_empty() {
        let opcode = body.byte();
        match opcode {
            0 => {}
            0x02..=0x04 | 0x0c | 0x0d | 0x20..=0x26 | 0x3f..=0x42 => {
                body.leb();
            }
            0x10 | 0x12 | 0xd2 => {
                body.leb();
            }
            0x0e => {
                let targets = body.leb();
                for _ in 0..=targets {
                    body.leb();
                }
            }
            0x11 | 0x13 => {
                body.leb();
                body.leb();
            }
            0x1c => {
                let size = body.leb();
                body.take(size as usize);
            }
            0x28..=0x3e => {
                memarg(&mut body);
            }
            0xd0 => {
                body.leb();
            }
            0xd1 => {}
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
                }
                op => panic!("unsupported Wasm 0xfc instruction {op}"),
            },
            0xfd => {
                let sub = body.leb();
                found.push(0xfd00 + u32::try_from(sub).unwrap());
                match sub {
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
                }
            }
            0x01 | 0x05 | 0x0b | 0x0f | 0x1a | 0x1b | 0x45..=0xc4 => {}
            op => panic!("unsupported Wasm instruction {op:#x}"),
        }
        found.push(u32::from(opcode));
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

pub(super) fn assert_opcode(wasm: &[u8], opcode: u32) {
    let module = validate_wasm(wasm).unwrap();
    let functions = Functions::new(wasm, &module);
    assert!(
        functions.all().any(|(_, ops)| ops.contains(&opcode)),
        "missing Wasm opcode {opcode:#x}"
    );
}

pub(super) use squid_cli::diag::{JsonValue, parse_json};
use squid_cli::project_client::{Frame, encode_frame, read_frame};
use squid_cli::test_harness::squidc_bin;
use std::io::{BufReader, Read, Write};
use std::path::PathBuf;
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};

pub(super) fn json(source: &str) -> JsonValue {
    parse_json(source).unwrap()
}

pub(super) fn object<const N: usize>(fields: [(&str, JsonValue); N]) -> JsonValue {
    JsonValue::Object(
        fields
            .into_iter()
            .map(|(key, value)| (key.into(), value))
            .collect(),
    )
}

pub(super) trait JsonFields {
    fn field(&self, name: &str) -> &JsonValue;
    fn put(&mut self, name: &str, value: impl Into<JsonValue>);
    fn number(&self, name: &str) -> u64;
    fn string(&self, name: &str) -> &str;
    fn array(&self, name: &str) -> &[JsonValue];
}

impl JsonFields for JsonValue {
    fn field(&self, name: &str) -> &JsonValue {
        self.get(name)
            .unwrap_or_else(|| panic!("missing {name}: {self:?}"))
    }

    fn put(&mut self, name: &str, value: impl Into<JsonValue>) {
        let Self::Object(fields) = self else {
            panic!("expected object")
        };
        fields.insert(name.into(), value.into());
    }

    fn number(&self, name: &str) -> u64 {
        self.field(name).as_u64().unwrap()
    }
    fn string(&self, name: &str) -> &str {
        self.field(name).as_str().unwrap()
    }
    fn array(&self, name: &str) -> &[JsonValue] {
        self.field(name).as_array().unwrap()
    }
}

/// An independent request driver for real serve-project framing tests.
pub(super) struct WirePeer {
    child: Child,
    input: ChildStdin,
    output: BufReader<ChildStdout>,
    stderr: PathBuf,
    pub temp: TempProject,
    pub entry: String,
    next_id: u64,
    revision: u64,
}

pub(super) type WireInput<'a> = (&'a str, Option<&'a [u8]>);

impl WirePeer {
    pub fn spawn() -> Self {
        let temp = TempProject::new().unwrap();
        let entry = temp
            .write("main.sq", "io const answer = 42\n")
            .unwrap()
            .into_os_string()
            .into_string()
            .unwrap();
        let stderr = temp.path().join("stderr");
        let mut child = Command::new(squidc_bin())
            .arg("serve-project")
            .env_clear()
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(std::fs::File::create(&stderr).unwrap())
            .spawn()
            .unwrap();
        let input = child.stdin.take().unwrap();
        let output = BufReader::new(child.stdout.take().unwrap());
        let mut peer = Self {
            child,
            input,
            output,
            stderr,
            temp,
            entry,
            next_id: 1,
            revision: 0,
        };
        let hello = peer.receive();
        let metadata = hello.metadata;
        assert_eq!(metadata.string("kind"), "hello");
        assert_eq!(metadata.string("protocol"), "squid-project");
        assert_eq!(metadata.number("version"), 1);
        assert_eq!(metadata.number("maxFrameBytes"), 67_108_864);
        assert!(
            metadata
                .array("capabilities")
                .contains(&"native-assets-v1".into())
        );
        assert!(hello.payload.is_empty());
        peer
    }

    pub fn path(&self, name: &str) -> String {
        self.temp
            .path()
            .join(name)
            .into_os_string()
            .into_string()
            .unwrap()
    }

    pub fn write(&self, name: &str, bytes: impl AsRef<[u8]>) -> String {
        self.temp
            .write(name, bytes)
            .unwrap()
            .into_os_string()
            .into_string()
            .unwrap()
    }

    fn receive(&mut self) -> Frame {
        let mut header = [0; 8];
        self.output.read_exact(&mut header).unwrap_or_else(|error| {
            panic!(
                "{error}\n{}",
                std::fs::read_to_string(&self.stderr).unwrap()
            )
        });
        let metadata_len = u32::from_le_bytes(header[..4].try_into().unwrap());
        assert!((1..=1_048_576).contains(&metadata_len));
        read_frame(&mut header.as_slice().chain(&mut self.output)).unwrap()
    }

    fn send(&mut self, request: &JsonValue, payload: &[u8]) {
        let frame = encode_frame(request.to_json().as_bytes(), payload).unwrap();
        self.input.write_all(&frame).unwrap();
    }

    pub fn open_request(&self, native: Option<JsonValue>) -> JsonValue {
        let mut request = object([
            ("kind", "open".into()),
            ("id", 1u64.into()),
            ("version", 1u64.into()),
            ("entry", self.entry.clone().into()),
            ("prelude", JsonValue::Null),
        ]);
        if let Some(native) = native {
            request.put("nativeAssets", native);
        }
        request
    }

    pub fn open(&mut self, native: Option<JsonValue>) {
        self.send(&self.open_request(native), &[]);
        let reply = self.receive();
        assert_eq!(reply.metadata, self.request("open", 0));
        assert!(reply.payload.is_empty());
        self.next_id += 1;
    }

    pub fn request(&self, kind: &str, revision: u64) -> JsonValue {
        object([
            ("kind", kind.into()),
            ("id", self.next_id.into()),
            ("epoch", "1".into()),
            ("revision", revision.into()),
        ])
    }

    pub fn build(&mut self, sources: &[WireInput<'_>], assets: &[WireInput<'_>]) -> Frame {
        let mut payload = Vec::new();
        let mut request = self.request("build", self.revision);
        request.put("sources", Self::ranges(sources, &mut payload));
        request.put("assetSources", Self::ranges(assets, &mut payload));
        self.send(&request, &payload);
        let reply = self.receive();
        self.revision += u64::from(reply.metadata.field("success").as_bool().unwrap());
        let expected = self.request("build", self.revision);
        for name in ["kind", "id", "epoch", "revision"] {
            assert_eq!(reply.metadata.field(name), expected.field(name), "{name}");
        }
        self.next_id += 1;
        reply
    }

    fn ranges(inputs: &[WireInput<'_>], payload: &mut Vec<u8>) -> JsonValue {
        JsonValue::Array(
            inputs
                .iter()
                .map(|(path, bytes)| {
                    let mut range = object([
                        ("path", (*path).into()),
                        ("start", (payload.len() as u64).into()),
                        ("length", (bytes.map_or(0, <[u8]>::len) as u64).into()),
                    ]);
                    if let Some(bytes) = bytes {
                        payload.extend_from_slice(bytes);
                    } else {
                        range.put("deleted", JsonValue::Bool(true));
                    }
                    range
                })
                .collect(),
        )
    }

    pub fn close(&mut self) {
        let request = self.request("close", self.revision);
        self.send(&request, &[]);
        let reply = self.receive();
        assert_eq!(reply.metadata, request);
        assert!(reply.payload.is_empty());
        assert!(self.child.wait().unwrap().success());
        assert_eq!(std::fs::read_to_string(&self.stderr).unwrap(), "");
    }

    pub fn terminal(&mut self, request: &JsonValue, payload: &[u8], error: &str) {
        self.send(request, payload);
        assert_eq!(
            self.output.read(&mut [0]).unwrap(),
            0,
            "unexpected reply bytes"
        );
        assert_eq!(self.child.wait().unwrap().code(), Some(1));
        let stderr = std::fs::read_to_string(&self.stderr).unwrap();
        assert!(stderr.ends_with(&format!("squidc: {error}\n")), "{stderr}");
    }
}

impl Drop for WirePeer {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

pub(super) fn sha256(bytes: &[u8]) -> String {
    let mut child = Command::new("sha256sum")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    child.stdin.take().unwrap().write_all(bytes).unwrap();
    let output = child.wait_with_output().unwrap();
    assert!(output.status.success());
    String::from_utf8(output.stdout)
        .unwrap()
        .split_whitespace()
        .next()
        .unwrap()
        .into()
}

const PROJECT_PEER: &str = r#"
import json
import os
import struct
import sys
import time
from pathlib import Path

mode = MODE
log_path = Path(__file__).with_name("requests.jsonl")
wasm = b"\x00asm\x01\x00\x00\x00"

def log(record):
    with log_path.open("a", encoding="utf-8") as file:
        file.write(json.dumps(record) + "\n")

def frame(metadata, payload=b""):
    encoded = json.dumps(metadata, separators=(",", ":")).encode("utf-8")
    return struct.pack("<II", len(encoded), len(payload)) + encoded + payload

def write(encoded):
    width = 3 if mode == "fragmented" else len(encoded)
    for offset in range(0, len(encoded), width):
        sys.stdout.buffer.write(encoded[offset:offset + width])
        sys.stdout.buffer.flush()

def read():
    header = sys.stdin.buffer.read(8)
    if not header:
        return None, b""
    metadata_len, payload_len = struct.unpack("<II", header)
    request = json.loads(sys.stdin.buffer.read(metadata_len))
    return request, sys.stdin.buffer.read(payload_len)

log(dict(pid=os.getpid(), command=sys.argv[1], ambient=os.environ.get("PATH")))
hello = dict(kind="hello", protocol="squid-project", version=1,
             compilerIdentity="a" * 64, maxFrameBytes=67108864,
             capabilities=["project-build", "utf8_bytes", "abort-disposes-process",
                           "source-overlays", "editor-completion-v1"])
if mode == "startup-stall":
    sys.stdin.buffer.read(1)
    sys.exit(0)
if mode == "wrong-version":
    hello["version"] = 2
if mode == "no-source-overlays":
    hello["capabilities"].remove("source-overlays")
if mode == "delayed":
    time.sleep(0.1)
hello_frame = frame(hello, b"!" if mode == "hello-payload" else b"")
if mode == "coalesced":
    hello_frame += frame(dict(kind="open", id=1, epoch="epoch", revision=0))
write(hello_frame)

revision = 0
builds = 0
while True:
    request, payload = read()
    if request is None:
        break
    log(request)
    kind = request["kind"]
    reply = dict(kind=kind, id=request["id"], epoch="epoch", revision=revision)
    if kind == "open":
        if mode != "coalesced":
            write(frame(reply))
        continue
    if kind == "close":
        if mode == "close-id":
            reply["id"] += 1
        write(frame(reply))
        break
    if kind == "complete":
        log(dict(kind="completion-input", text=payload.decode("utf-8")))
        if mode == "completion-stall":
            time.sleep(60)
        reply.update(snapshot=request["snapshot"], filename=request["filename"],
                     position=request["position"], success=True,
                     replace=dict(start=request["position"], end=request["position"]),
                     context=None, truncated=False, diagnostics=[],
                     items=[dict(label="value", insertText="value", kind="value",
                                 detail="U32", match="exact")])
        if mode == "completion-revision":
            reply["revision"] += 1
        if mode == "completion-snapshot":
            reply["snapshot"] += 1
        if mode == "completion-kind":
            reply["kind"] = "build"
        if mode == "completion-span":
            reply["replace"]["end"] = 1
        write(frame(reply, wasm if mode == "completion-payload" else b""))
        continue

    builds += 1
    if mode == "hold" and builds == 1:
        time.sleep(0.15)
    if mode == "active-stall":
        time.sleep(60)
    if mode == "stderr":
        sys.stderr.write("X" * 100000 + "STDERR-TAIL\n")
        sys.stderr.flush()
    malformed_frames = {
        "truncated-header": b"\x01\x02",
        "truncated-metadata": struct.pack("<II", 99, 0) + b"{}",
        "truncated-payload": struct.pack("<II", 2, 99) + b"{}",
        "oversized": struct.pack("<II", 2, 67108864) + b"{}",
        "oversized-metadata": struct.pack("<II", 16777217, 0) + b"{}",
        "invalid-json": struct.pack("<II", 2, 0) + b"??",
        "invalid-utf8": struct.pack("<II", 1, 0) + b"\xff",
        "stderr": struct.pack("<II", 2, 0) + b"??",
    }
    if mode == "invalid-json-number":
        bad = b'{"value":01}'
        write(struct.pack("<II", len(bad), 0) + bad)
        break
    if mode in malformed_frames:
        write(malformed_frames[mode])
        break
    if mode == "cross-id":
        reply["id"] += 1
    if mode == "wrong-kind":
        reply["kind"] = "open"
    if mode == "wrong-epoch":
        reply["epoch"] = "another"

    failure = (mode in ("related-valid", "reject-payload", "failed-revision")
               or mode.startswith("related-") or mode in ("missing-offset", "invalid-hole",
                   "invalid-utf16-range", "invalid-origins", "missing-diagnostics")
               or (mode == "reject-first" and builds == 1))
    reply["success"] = not failure
    if failure:
        related = dict(filename="/library.sq", start=3, end=7, offset_encoding="utf8_bytes",
                       unknown="discarded")
        diagnostic = dict(filename="/fixture.sq", stage="check", code="type_mismatch", start=1,
                          end=2, message="fixture rejection", offset_encoding="utf8_bytes",
                          utf16=dict(start=1, end=2), related=related)
        reply["diagnostics"] = [diagnostic]
        if mode == "missing-offset":
            del diagnostic["offset_encoding"]
        if mode == "invalid-hole":
            diagnostic.update(code="typed_hole", details=dict(hole={}))
        if mode == "invalid-utf16-range":
            diagnostic["utf16"]["end"] = 0
        if mode == "invalid-origins":
            diagnostic["origins"] = [dict(related, kind="forged")]
        if mode == "missing-diagnostics":
            del reply["diagnostics"]
        related_changes = {
            "related-inverted": dict(start=8),
            "related-negative": dict(start=-1),
            "related-fractional": dict(end=3.5),
            "related-encoding": dict(offset_encoding="utf16"),
            "related-filename": dict(filename=42),
            "related-nul": dict(filename="bad\x00name"),
            "related-surrogate": dict(filename="\ud800"),
        }
        related.update(related_changes.get(mode, {}))
        if mode == "related-array":
            diagnostic["related"] = [related]
        if mode == "failed-revision":
            reply["revision"] += 1
        write(frame(reply, wasm if mode == "reject-payload" else b""))
    else:
        stats = dict(emittedFunctions=builds, frontend={}, phaseProfile={},
                     sourceBytes=0, freshModules=0, cachedModules=0, nested=dict(marker=builds))
        if mode == "source-fuel":
            stats["nested"]["extra"] = [{"remaining_steps": 1}]
        if mode == "missing-functions":
            del stats["emittedFunctions"]
        if mode == "fractional-functions":
            stats["emittedFunctions"] = 1.5
        if mode == "invalid-stats-object":
            stats["frontend"] = []
        if mode == "invalid-source-load":
            stats["sourceLoad"] = {"sourceReads": 0}
        reply["stats"] = stats
        if mode != "same-revision":
            reply["revision"] += 1
        write(frame(reply, wasm + b"\x01" if mode == "invalid-wasm" else wasm))
        revision += 1
"#;

pub(super) struct FakePeer {
    temp: TempProject,
    executable: PathBuf,
    pub entry: PathBuf,
}

impl FakePeer {
    pub fn new(mode: &str) -> Self {
        use std::os::unix::fs::PermissionsExt;
        let temp = TempProject::new().unwrap();
        let executable = temp
            .write(
                "peer.py",
                format!(
                    "#!/usr/bin/env python3\n{}",
                    PROJECT_PEER.replace("MODE", &JsonValue::from(mode).to_json())
                ),
            )
            .unwrap();
        std::fs::set_permissions(&executable, std::fs::Permissions::from_mode(0o700)).unwrap();
        let entry = temp.path().join("entry.sq");
        Self {
            temp,
            executable,
            entry,
        }
    }

    pub fn options() -> BuildOptions {
        BuildOptions {
            expected_compiler_identity: Some("a".repeat(64)),
            ..without_prelude()
        }
    }

    pub fn open(&self) -> ProjectClient {
        self.open_with(Self::options(), std::time::Duration::from_secs(2))
            .unwrap()
    }

    pub fn open_with(
        &self,
        options: BuildOptions,
        timeout: std::time::Duration,
    ) -> Result<ProjectClient, String> {
        let start = std::time::Instant::now();
        loop {
            let result = ProjectClient::open_with_timeout(
                &self.executable,
                &self.entry,
                options.clone(),
                timeout,
            );
            // Concurrent forks can briefly hold the descriptor used to write the script.
            if !matches!(&result, Err(error) if error.contains("Text file busy"))
                || start.elapsed() >= timeout
            {
                return result;
            }
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
    }

    pub fn rows(&self) -> Vec<JsonValue> {
        match std::fs::read_to_string(self.temp.path().join("requests.jsonl")) {
            Ok(log) => log.lines().map(json).collect(),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Vec::new(),
            Err(error) => panic!("read peer log: {error}"),
        }
    }

    pub fn requests(&self, kind: &str) -> Vec<JsonValue> {
        self.rows()
            .into_iter()
            .filter(|row| row.get("kind").and_then(JsonValue::as_str) == Some(kind))
            .collect()
    }

    pub fn wait_for(&self, kind: &str) {
        let start = std::time::Instant::now();
        while self.requests(kind).is_empty() {
            assert!(
                start.elapsed() < std::time::Duration::from_secs(2),
                "peer did not receive {kind}"
            );
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
    }

    pub fn assert_reaped(&self) {
        let rows = self.rows();
        let pid = rows[0].number("pid");
        assert!(
            !std::path::Path::new("/proc").join(pid.to_string()).exists(),
            "peer {pid} is still alive"
        );
    }
}
