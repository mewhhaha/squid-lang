use squid_cli::diag::JsonValue;
use squid_cli::project_client::{BuildOptions, BuildResult, Diagnostic, ProjectClient};
use squid_cli::test_harness::{
    AbiValue, CompilerMode, GuestInstance, TempProject, compile_source_with, validate_wasm,
};
use std::sync::{Arc, Mutex};
use wtime_runtime::{ErrorKind, External};

pub(super) fn no_prelude() -> BuildOptions {
    BuildOptions {
        prelude: None,
        std_root: None,
        ..BuildOptions::default()
    }
}

pub(super) fn open(project: &TempProject, options: BuildOptions) -> ProjectClient {
    project.open("main.sq", options).unwrap()
}

pub(super) fn build(client: &mut ProjectClient) -> BuildResult {
    let result = client.build().unwrap();
    result.assert_ok();
    result
}

pub(super) fn session(source: &str, options: &BuildOptions) -> BuildResult {
    compile_source_with(source, options, CompilerMode::Session).unwrap()
}

pub(super) fn guest(result: &BuildResult) -> GuestInstance {
    let wasm = result.wasm();
    validate_wasm(wasm).unwrap();
    GuestInstance::new(wasm).unwrap()
}

pub(super) fn run(source: &str) -> GuestInstance {
    guest(&session(source, &BuildOptions::default()))
}

#[track_caller]
pub(super) fn reject(source: &str, label: &str, codes: &[&str]) -> Vec<Diagnostic> {
    let result = session(source, &BuildOptions::default());
    assert!(
        !result.ok && result.wasm.is_none(),
        "expected rejection for {label}"
    );
    assert!(
        !result.diagnostics.is_empty(),
        "expected diagnostic for {label}"
    );
    assert!(
        codes.is_empty()
            || result
                .diagnostics
                .iter()
                .any(|d| codes.contains(&d.code.as_str())),
        "{label}: expected {codes:?}, got {:?}",
        result.diagnostics
    );
    result.diagnostics
}

pub(super) fn array(values: impl IntoIterator<Item = u32>) -> AbiValue {
    AbiValue::Array(values.into_iter().map(AbiValue::U32).collect())
}

pub(super) fn words(value: AbiValue) -> Vec<u32> {
    let AbiValue::Array(values) = value else {
        panic!("expected array, got {value:?}")
    };
    values
        .into_iter()
        .map(|value| match value {
            AbiValue::U32(n) => n,
            AbiValue::F32(f) => f.to_bits(),
            other => panic!("expected U32 or F32 lane, got {other:?}"),
        })
        .collect()
}

pub(super) trait Argument {
    fn abi(self) -> AbiValue;
}

impl Argument for () {
    fn abi(self) -> AbiValue {
        AbiValue::Unit
    }
}

impl Argument for u32 {
    fn abi(self) -> AbiValue {
        AbiValue::U32(self)
    }
}

impl Argument for f32 {
    fn abi(self) -> AbiValue {
        AbiValue::F32(self)
    }
}

impl<const N: usize> Argument for [u32; N] {
    fn abi(self) -> AbiValue {
        array(self)
    }
}

impl Argument for AbiValue {
    fn abi(self) -> AbiValue {
        self
    }
}

#[track_caller]
pub(super) fn call(guest: &mut GuestInstance, name: &str, arg: impl Argument) -> AbiValue {
    guest
        .call(name, arg.abi())
        .unwrap_or_else(|error| panic!("{name}: {error}"))
}

#[track_caller]
pub(super) fn scalar(guest: &mut GuestInstance, name: &str, arg: impl Argument) -> u32 {
    let value = call(guest, name, arg);
    let AbiValue::U32(value) = value else {
        panic!("{name}: expected U32, got {value:?}")
    };
    value
}

#[track_caller]
pub(super) fn lanes(guest: &mut GuestInstance, name: &str, arg: impl Argument) -> Vec<u32> {
    words(call(guest, name, arg))
}

pub(super) fn memory_bytes(guest: &GuestInstance) -> u64 {
    let runtime = &guest.runtime;
    let External::Memory(memory) = runtime
        .instance
        .export(&runtime.store, "squid:memory")
        .unwrap()
    else {
        panic!("missing guest memory");
    };
    let mut low = 0;
    let mut high = 1u64 << 32;
    while low < high {
        let middle = low + (high - low).div_ceil(2);
        match runtime.store.read_memory(memory, middle, 0) {
            Ok(_) => low = middle,
            Err(error) if error.kind == ErrorKind::Trap && error.message == "out of bounds" => {
                high = middle - 1
            }
            Err(error) => panic!("reading guest memory: {error}"),
        }
    }
    low
}

pub(super) fn logged_callback(
    guest: &mut GuestInstance,
    name: &str,
    respond: impl Fn(AbiValue) -> AbiValue + Send + Sync + 'static,
) -> (
    Result<AbiValue, squid_cli::wasm_abi::GuestError>,
    Vec<AbiValue>,
) {
    let calls = Arc::new(Mutex::new(Vec::new()));
    let log = Arc::clone(&calls);
    let result = guest.call_with_callback(name, move |arg| {
        log.lock().unwrap().push(arg.clone());
        Ok(respond(arg))
    });
    let calls = std::mem::take(&mut *calls.lock().unwrap());
    (result, calls)
}

pub(super) trait JsonExt {
    fn at(&self, key: &str) -> &JsonValue;
    fn items(&self) -> &[JsonValue];
    fn text(&self) -> &str;
    fn nat(&self) -> u64;
    fn index(&self) -> usize;
}

impl JsonExt for JsonValue {
    fn at(&self, key: &str) -> &JsonValue {
        self.get(key)
            .unwrap_or_else(|| panic!("missing {key} in {self:?}"))
    }

    fn items(&self) -> &[JsonValue] {
        self.as_array().unwrap()
    }
    fn text(&self) -> &str {
        self.as_str().unwrap()
    }
    fn nat(&self) -> u64 {
        self.as_u64().unwrap()
    }
    fn index(&self) -> usize {
        self.nat().try_into().unwrap()
    }
}

pub(super) fn dependency_archive(project: &TempProject) -> BuildOptions {
    let archive = project.path().join("logic.sqdep");
    let output = std::process::Command::new(squid_cli::test_harness::squidc_bin())
        .arg("dependencies")
        .arg(project.path().join("main.sq"))
        .arg(&archive)
        .args(["--prelude", "none"])
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "archive failed: {}{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    BuildOptions {
        dependencies: Some(archive),
        ..no_prelude()
    }
}

pub(super) fn disassemble(wasm: &[u8]) -> String {
    let project = TempProject::new().unwrap();
    let wasm = project.write("kernel.wasm", wasm).unwrap();
    let output = std::process::Command::new("wasm2wat")
        .arg("--enable-all")
        .arg(wasm)
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout).unwrap()
}

pub(super) fn wire_header(metadata: u32, payload: u32) -> [u8; 8] {
    let mut header = [0; 8];
    header[..4].copy_from_slice(&metadata.to_le_bytes());
    header[4..].copy_from_slice(&payload.to_le_bytes());
    header
}

pub(super) fn wire(metadata: &[u8], payload: &[u8]) -> Vec<u8> {
    [
        wire_header(
            metadata.len().try_into().unwrap(),
            payload.len().try_into().unwrap(),
        )
        .as_slice(),
        metadata,
        payload,
    ]
    .concat()
}

pub(super) struct WirePeer {
    pub(super) entry: String,
    child: std::process::Child,
    input: Option<std::process::ChildStdin>,
    frames: std::sync::mpsc::Receiver<Result<squid_cli::project_client::Frame, String>>,
    stderr: Option<std::thread::JoinHandle<String>>,
    _project: TempProject,
}

impl WirePeer {
    pub(super) fn new() -> Self {
        use std::io::Read;
        use std::process::{Command, Stdio};
        let project = TempProject::new().unwrap();
        let entry = project.write("main.sq", "io const answer = 42\n").unwrap();
        let mut child = Command::new(squid_cli::test_harness::squidc_bin())
            .arg("serve-project")
            .env_clear()
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap();
        let input = child.stdin.take();
        let mut stdout = child.stdout.take().unwrap();
        let mut stderr = child.stderr.take().unwrap();
        let (send, frames) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            loop {
                // A clean EOF is legal only before the first byte of a header.
                let mut header = [0; 8];
                match stdout.read(&mut header[..1]) {
                    Ok(0) => break,
                    Ok(_) => {}
                    Err(error) => {
                        let _ = send.send(Err(error.to_string()));
                        break;
                    }
                }
                let frame = (|| {
                    stdout
                        .read_exact(&mut header[1..])
                        .map_err(|e| e.to_string())?;
                    let metadata_len = u32::from_le_bytes(header[..4].try_into().unwrap()) as usize;
                    let payload_len = u32::from_le_bytes(header[4..].try_into().unwrap()) as usize;
                    if metadata_len == 0
                        || metadata_len > 16_777_216
                        || 8u64 + metadata_len as u64 + payload_len as u64 > 67_108_864
                    {
                        return Err("invalid frame length".to_string());
                    }
                    let mut metadata = vec![0; metadata_len];
                    stdout
                        .read_exact(&mut metadata)
                        .map_err(|e| e.to_string())?;
                    let metadata = squid_cli::diag::parse_json(
                        std::str::from_utf8(&metadata).map_err(|e| e.to_string())?,
                    )?;
                    if metadata.as_object().is_none() {
                        return Err("frame metadata must be an object".into());
                    }
                    let mut payload = vec![0; payload_len];
                    stdout.read_exact(&mut payload).map_err(|e| e.to_string())?;
                    Ok(squid_cli::project_client::Frame { metadata, payload })
                })();
                let failed = frame.is_err();
                if send.send(frame).is_err() || failed {
                    break;
                }
            }
        });
        let stderr = std::thread::spawn(move || {
            let mut text = String::new();
            stderr.read_to_string(&mut text).unwrap();
            text
        });
        Self {
            entry: JsonValue::from(entry.to_str().unwrap()).to_json(),
            child,
            input,
            frames,
            stderr: Some(stderr),
            _project: project,
        }
    }

    pub(super) fn write(&mut self, bytes: &[u8]) {
        use std::io::Write;
        self.input.as_mut().unwrap().write_all(bytes).unwrap();
    }

    pub(super) fn close_input(&mut self) {
        self.input.take();
    }

    pub(super) fn frame(&mut self) -> squid_cli::project_client::Frame {
        self.frames
            .recv_timeout(std::time::Duration::from_secs(10))
            .unwrap()
            .unwrap()
    }

    pub(super) fn send(
        &mut self,
        metadata: &str,
        payload: &[u8],
    ) -> squid_cli::project_client::Frame {
        self.write(&wire(metadata.as_bytes(), payload));
        self.frame()
    }

    pub(super) fn ended(&mut self, code: i32, error: Option<&str>) {
        use std::sync::mpsc::RecvTimeoutError;
        use std::time::{Duration, Instant};
        let frame = self.frames.recv_timeout(Duration::from_secs(10));
        assert!(
            matches!(frame, Err(RecvTimeoutError::Disconnected)),
            "expected terminal EOF, got {frame:?}"
        );
        let limit = Instant::now() + Duration::from_secs(10);
        let status = loop {
            if let Some(status) = self.child.try_wait().unwrap() {
                break status;
            }
            assert!(
                Instant::now() < limit,
                "compiler did not exit after closing stdout"
            );
            std::thread::sleep(Duration::from_millis(10));
        };
        let stderr = self.stderr.take().unwrap().join().unwrap();
        assert_eq!(status.code(), Some(code), "{stderr}");
        if let Some(error) = error {
            assert!(stderr.ends_with(&format!("squidc: {error}\n")), "{stderr}");
        } else {
            assert!(stderr.is_empty(), "{stderr}");
        }
    }

    pub(super) fn kill(&mut self) -> std::process::ExitStatus {
        self.child.kill().unwrap();
        self.child.wait().unwrap()
    }
}

impl Drop for WirePeer {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}
