use std::{path::Path, process::Command};

use squid_cli::{
    diag::JsonValue,
    project_client::{BuildOptions, BuildResult, ProjectClient},
    test_harness::{AbiValue, GuestInstance, TempProject, squidc_bin},
    wasm_abi::GuestError,
};

pub(super) fn bare() -> BuildOptions {
    BuildOptions {
        prelude: None,
        ..BuildOptions::default()
    }
}

pub(super) fn project(options: BuildOptions) -> (TempProject, ProjectClient) {
    let dir = TempProject::new().unwrap();
    let client = ProjectClient::open(dir.path().join("main.sq"), options).unwrap();
    (dir, client)
}

pub(super) fn edit(client: &mut ProjectClient, source: impl Into<String>) -> BuildResult {
    client.update("main.sq", source);
    client.build().unwrap()
}

pub(super) fn fresh(client: &ProjectClient, mut options: BuildOptions) -> BuildResult {
    options.files = client.files().clone();
    ProjectClient::open(client.entry(), options)
        .unwrap()
        .build()
        .unwrap()
}

#[track_caller]
pub(super) fn guest(result: &BuildResult) -> GuestInstance {
    let guest = GuestInstance::new(result.assert_ok().wasm()).unwrap();
    assert_eq!(guest.abi().unwrap().version, 8);
    guest
}

pub(super) fn run(source: &str, options: BuildOptions) -> GuestInstance {
    let (_dir, mut client) = project(options);
    guest(&edit(&mut client, source))
}

// The CLI fixtures also require a published allocation record and validate
// their output through wtime before invoking any exports.
pub(super) fn with_cli_guest(source: &str, run: impl FnOnce(&mut GuestInstance)) {
    use squid_cli::test_harness::compile_source;
    let result = compile_source(source, &BuildOptions::default()).unwrap();
    result.assert_ok().assert_no_memory_leak();
    assert_eq!(
        result
            .raw_response
            .get("success")
            .and_then(JsonValue::as_bool),
        Some(true)
    );
    run(&mut guest(&result));
}

pub(super) fn reject_cli(source: &str, code: &str) {
    use squid_cli::test_harness::compile_expected_failure;
    let result = compile_expected_failure(source, code);
    assert_eq!(result.diagnostics[0].code, code);
    assert_eq!(
        result
            .raw_response
            .get("success")
            .and_then(JsonValue::as_bool),
        Some(false)
    );
    result.assert_no_memory_leak();
}

pub(super) fn words(values: impl IntoIterator<Item = u32>) -> AbiValue {
    AbiValue::Array(values.into_iter().map(AbiValue::U32).collect())
}

pub(super) fn floats(values: impl IntoIterator<Item = f32>) -> AbiValue {
    AbiValue::Array(values.into_iter().map(AbiValue::F32).collect())
}

#[track_caller]
pub(super) fn unpack_words(value: AbiValue) -> Vec<u32> {
    let AbiValue::Array(values) = value else {
        panic!("expected U32 array, got {value:?}")
    };
    values
        .into_iter()
        .map(|value| {
            let AbiValue::U32(word) = value else {
                panic!("expected U32, got {value:?}")
            };
            word
        })
        .collect()
}

#[track_caller]
pub(super) fn call(guest: &mut GuestInstance, name: &str, arg: AbiValue) -> AbiValue {
    guest
        .call(name, arg)
        .unwrap_or_else(|error| panic!("{name}: {error}"))
}

#[track_caller]
pub(super) fn number(guest: &mut GuestInstance, name: &str, arg: AbiValue) -> u32 {
    let value = call(guest, name, arg);
    let AbiValue::U32(word) = value else {
        panic!("{name}: expected U32, got {value:?}")
    };
    word
}

pub(super) fn lane_bits(value: AbiValue) -> Vec<u32> {
    let AbiValue::Array(lanes) = value else {
        panic!("expected lane array, got {value:?}")
    };
    lanes
        .into_iter()
        .map(|lane| match lane {
            AbiValue::U32(n) => n,
            AbiValue::F32(n) => n.to_bits(),
            other => panic!("unexpected lane: {other:?}"),
        })
        .collect()
}

#[track_caller]
pub(super) fn float_bits(actual: AbiValue, expected: &[f32]) {
    let AbiValue::Array(values) = actual else {
        panic!("expected F32 array, got {actual:?}")
    };
    assert_eq!(values.len(), expected.len());
    for (index, (value, wanted)) in values.into_iter().zip(expected).enumerate() {
        let AbiValue::F32(value) = value else {
            panic!("lane {index}: {value:?}")
        };
        if wanted.is_nan() {
            assert!(value.is_nan(), "lane {index}: {value:?}");
        } else {
            assert_eq!(value.to_bits(), wanted.to_bits(), "lane {index}");
        }
    }
}

#[track_caller]
pub(super) fn trap(result: Result<AbiValue, GuestError>) {
    assert!(matches!(result, Err(GuestError::Trap { .. })), "{result:?}");
}

pub(super) fn memory_bytes(guest: &GuestInstance) -> u64 {
    const PAGE_BYTES: u64 = 65_536;
    let runtime = &guest.runtime;
    let Ok(wtime_runtime::External::Memory(memory)) =
        runtime.instance.export(&runtime.store, "squid:memory")
    else {
        panic!("missing guest memory");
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

pub(super) fn stat(result: &BuildResult, key: &str) -> u64 {
    result
        .metrics
        .raw_stats
        .as_ref()
        .and_then(|stats| stats.get(key))
        .and_then(JsonValue::as_u64)
        .unwrap_or_else(|| panic!("missing {key} in {:?}", result.metrics.raw_stats))
}

pub(super) fn compiler(args: &[&str]) -> std::process::Output {
    Command::new(squidc_bin()).args(args).output().unwrap()
}

pub(super) fn bundle(entry: &Path, output: &Path, extra: &[&str]) {
    let result = compiler(
        &[
            "dependencies",
            entry.to_str().unwrap(),
            output.to_str().unwrap(),
        ]
        .into_iter()
        .chain(extra.iter().copied())
        .collect::<Vec<_>>(),
    );
    assert!(
        result.status.success(),
        "{}\n{}",
        String::from_utf8_lossy(&result.stdout),
        String::from_utf8_lossy(&result.stderr)
    );
}

pub(super) fn instantiate_traps(result: &BuildResult) {
    use wtime_runtime::{Config, Engine, ErrorKind, Linker, Store};
    let engine = Engine::new(Config::default()).unwrap();
    let module = engine.compile(result.assert_ok().wasm()).unwrap();
    let mut store = Store::new(&engine);
    match Linker::new(&engine).instantiate(&mut store, &module) {
        Err(error) => assert_eq!(error.kind, ErrorKind::Trap, "{error}"),
        Ok(_) => panic!("expected Wasm start to trap"),
    }
}

struct WasmReader<'a>(&'a [u8]);

impl<'a> WasmReader<'a> {
    fn take(&mut self, len: usize) -> &'a [u8] {
        let (head, tail) = self.0.split_at(len);
        self.0 = tail;
        head
    }

    fn byte(&mut self) -> u8 {
        self.take(1)[0]
    }

    fn leb(&mut self) -> u64 {
        let mut value = 0;
        for shift in (0..64).step_by(7) {
            let byte = self.byte();
            value |= u64::from(byte & 127) << shift;
            if byte < 128 {
                return value;
            }
        }
        panic!("unterminated Wasm LEB128")
    }

    fn sized(&mut self) -> Self {
        let len = self.leb() as usize;
        Self(self.take(len))
    }

    fn memarg(&mut self) {
        if self.leb() & 64 != 0 {
            self.leb();
        }
        self.leb();
    }
}

pub(super) fn contains_simd(wasm: &[u8]) -> bool {
    assert_eq!(&wasm[..8], b"\0asm\x01\0\0\0");
    let mut file = WasmReader(&wasm[8..]);
    while !file.0.is_empty() {
        let id = file.byte();
        let mut section = file.sized();
        if id == 10 {
            return (0..section.leb()).any(|_| body_has_simd(section.sized()));
        }
    }
    false
}

// Walk instruction boundaries to avoid accepting 0xfd in constants, locals,
// section metadata or custom-section strings.
fn body_has_simd(mut body: WasmReader<'_>) -> bool {
    for _ in 0..body.leb() {
        body.leb();
        body.byte();
    }
    while !body.0.is_empty() {
        match body.byte() {
            0xfd => return true,
            0x02..=0x04
            | 0x0c
            | 0x0d
            | 0x10
            | 0x12
            | 0x14
            | 0x15
            | 0x20..=0x26
            | 0x3f..=0x42
            | 0xd0
            | 0xd2
            | 0xd4..=0xd6 => {
                body.leb();
            }
            0x11 | 0x13 => {
                body.leb();
                body.leb();
            }
            0x0e => {
                for _ in 0..=body.leb() {
                    body.leb();
                }
            }
            0x1c => {
                body.sized();
            }
            0x28..=0x3e => body.memarg(),
            0x43 => {
                body.take(4);
            }
            0x44 => {
                body.take(8);
            }
            0xfc => match body.leb() {
                0..=7 => {}
                8 | 10 | 12 | 14 => {
                    body.leb();
                    body.leb();
                }
                9 | 11 | 13 | 15..=17 => {
                    body.leb();
                }
                op => panic!("unsupported Wasm 0xfc instruction {op}"),
            },
            0x00 | 0x01 | 0x05 | 0x0b | 0x0f | 0x1a | 0x1b | 0x45..=0xc4 | 0xd1 | 0xd3 => {}
            op => panic!("unsupported Wasm instruction {op:#x}"),
        }
    }
    false
}

pub(super) fn profile_events(stderr: &str) -> Vec<JsonValue> {
    stderr
        .lines()
        .filter_map(|line| line.strip_prefix("SQUID_PROFILE "))
        .filter_map(|line| squid_cli::diag::parse_json(line).ok())
        .collect()
}

#[cfg(unix)]
pub(super) fn trace_peer(dir: &TempProject) -> std::path::PathBuf {
    use std::os::unix::fs::PermissionsExt;
    let path = dir.write("trace-peer", TRACE_PEER).unwrap();
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
    path
}

#[cfg(unix)]
const TRACE_PEER: &str = r#"#!/usr/bin/env python3
import json
import os
from pathlib import Path
import struct
import sys
import time

root = Path(__file__).parent
stdin = sys.stdin.buffer
stdout = sys.stdout.buffer

def frame(**metadata):
    encoded = json.dumps(metadata, separators=(",", ":")).encode()
    stdout.write(struct.pack("<II", len(encoded), 0) + encoded)
    stdout.flush()

def trace(line):
    data = line.encode()
    # Split the prefix across writes to exercise streamed diagnostics.
    os.write(2, data[:11])
    os.write(2, data[11:])

def record(build, kind, space="source", **fields):
    metadata = dict(build=build, kind=kind, space=space, **fields)
    trace("SQUID_PROFILE " + json.dumps(metadata, separators=(",", ":")) + "\n")

def region(build, kind, id, stage, unit, space="source", **fields):
    record(build, kind, space, id=id, thread=1, stage=stage, unit=unit,
           start=0, end=1, at_us=90, **fields)

def reject(id):
    frame(kind="build", id=id, epoch="trace", revision=0, success=False,
          diagnostics=[dict(filename="main.sq", stage="check", code="fixture",
                            message="expected", start=0, end=0, offset_encoding="utf8_bytes")])

frame(kind="hello", protocol="squid-project", version=1, maxFrameBytes=67108864,
      compilerIdentity="a" * 64, capabilities=["project-build", "utf8_bytes",
      "abort-disposes-process", "source-overlays"])

restarted = (root / "third-ready").exists()
first = None
build_count = 0
while header := stdin.read(8):
    metadata_size, payload_size = struct.unpack("<II", header)
    request = json.loads(stdin.read(metadata_size))
    payload = stdin.read(payload_size)
    kind, id = request["kind"], request["id"]
    if kind == "open":
        assert request["profileTrace"] is True and request["profileBackend"] is True
        frame(kind="open", id=id, epoch="trace", revision=0)
    elif kind == "close":
        frame(kind="close", id=id, epoch="trace", revision=0)
        break
    elif kind == "build":
        assert request["revision"] == 0 and request["epoch"] == "trace"
        build_count += 1
        if restarted:
            assert len(request["sources"]) == 1
            source, = request["sources"]
            assert Path(source["path"]) == root / "main.sq"
            assert source["start"] == 0 and source["length"] == len(payload)
            assert not source["deleted"] and payload == b"io const answer = 2\n"
            trace("replayed\n")
            reject(id)
        elif build_count == 1:
            first = id
            record(id, "module", unit=1, filename="build-one.sq", bytes=41)
            reject(id)
        elif build_count == 2:
            record(first, "module", unit=99, filename="late-old.sq", bytes=999)
            region(first, "end", 199, "check.module", 2, us=9000, cpu_us=9000,
                   input_items=0, output_items=0)
            record(id, "module", unit=1, filename="build-two.sq", bytes=42)
            record(id, "module", "core", unit=1, filename="core-two.sq", bytes=0)
            record(id, "phases", active="check", phase_us=[7] * 11, at_us=90)
            region(id, "begin", 200, "long", 2)
            for region_id, space, us, cpu in [(202, "source", 7, 4), (203, "source", 11, 5), (204, "core", 3, 1)]:
                region(id, "end", region_id, "check.module", 1, space, us=us,
                       cpu_us=cpu, input_items=0, output_items=0)
            trace("SQUID_PROFILE {broken json}\n")
            trace("profile metadata complete\n")
            deadline = time.monotonic() + 10
            while not (root / "continue-trace").exists():
                assert time.monotonic() < deadline
                time.sleep(0.005)
            trace("x" * 70000 + "\n")
            for index in range(300):
                record(id, "detail", thread=1, stage="body", unit=2, start=index,
                       end=index+1, items=index, at_us=100+index)
            region(id, "end", 201, "lower", 2, us=12, cpu_us=None,
                   input_items=345, output_items=123)
            reject(id)
        else:
            record(id, "module", unit=3, filename="cancelled.sq", bytes=43)
            ready = root / "ready.tmp"
            ready.write_text(str(id))
            ready.rename(root / "third-ready")
            stdin.read(8)
            break
"#;
