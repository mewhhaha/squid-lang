//! Client for the compiler's framed, retained project builder.
//!
//! The checked-in compiler advertises wire version 1. Its protocol exposes
//! open, build, complete and close. The client owns the editable overlay;
//! cancellation terminates the child and restart reopens the same snapshot.

mod validation;

use crate::diag::{JsonValue, parse_json};
use crate::test_harness::{TempProject, squidc_bin, std_root};
use std::collections::BTreeMap;
use std::io::{BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, ExitStatus, Stdio};
use std::sync::{Arc, Mutex, mpsc};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

pub const MAX_FRAME_BYTES: usize = 64 * 1024 * 1024;
pub const MAX_METADATA_BYTES: usize = 16 * 1024 * 1024;

pub type SourceFiles = BTreeMap<PathBuf, Option<String>>;
pub type AssetSources = BTreeMap<PathBuf, Option<Vec<u8>>>;
type Fields = BTreeMap<String, JsonValue>;

fn object<const N: usize>(fields: [(&str, JsonValue); N]) -> Fields {
    fields
        .into_iter()
        .map(|(key, value)| (key.into(), value))
        .collect()
}

fn absolute(base: &Path, path: &Path) -> PathBuf {
    let mut result = PathBuf::new();
    for component in base.join(path).components() {
        if component == std::path::Component::ParentDir {
            result.pop();
        } else {
            result.push(component);
        }
    }
    result
}

fn json_path(path: &Path) -> Result<JsonValue, String> {
    path.to_str()
        .filter(|text| !text.is_empty() && !text.contains('\0'))
        .map(|text| text.into())
        .ok_or_else(|| format!("invalid protocol path {}", path.display()))
}

#[derive(Clone, Debug)]
pub struct BuildOptions {
    /// Initial virtual files. Relative paths resolve from the entry's directory
    /// after open. Paths passed to compile_project are relative to its root.
    pub files: SourceFiles,
    pub entry: Option<PathBuf>,
    pub std_root: Option<PathBuf>,
    /// None disables the prelude. Defaults to the repo's std/prelude.sq.
    pub prelude: Option<PathBuf>,
    pub dependencies: Option<PathBuf>,
    /// Private cache root for project builds. None forces a cold first build.
    pub cache_dir: Option<PathBuf>,
    pub aliases: BTreeMap<String, PathBuf>,
    pub runtime_index_checks: bool,
    pub require_index_proofs: bool,
    pub single_shot: bool,
    pub memory64: bool,
    pub wasm3: bool,
    pub relaxed_simd: bool,
    pub tail_calls: bool,
    /// The compiler emits the Wasm target. Use squid's CLI for AOT or WASI.
    pub target: Option<String>,
    pub emit_test_metadata: bool,
    pub check_only: bool,
    /// Defaults both worker pools unless a pool is set explicitly.
    pub max_workers: Option<u32>,
    pub frontend_workers: Option<u32>,
    pub semantic_workers: Option<u32>,
    pub inference_budget: Option<u32>,
    pub stack_mb: Option<u32>,
    pub heap_mb: Option<u32>,
    pub transport_mb: Option<u32>,
    pub profile_backend: bool,
    pub profile_trace: bool,
    pub input_mode: Option<String>,
    pub storage: Option<JsonValue>,
    pub native_assets: Option<JsonValue>,
    pub expected_compiler_identity: Option<String>,
    /// Additional process flags for compiler-specific test cases.
    pub extra_args: Vec<String>,
}

impl Default for BuildOptions {
    fn default() -> Self {
        let std = std_root();
        Self {
            files: BTreeMap::new(),
            entry: None,
            prelude: Some(std.join("prelude.sq")),
            std_root: Some(std),
            dependencies: None,
            cache_dir: std::env::var_os("SQUID_CACHE_DIR")
                .or_else(|| std::env::var_os("XDG_CACHE_HOME"))
                .map(PathBuf::from)
                .or_else(|| std::env::home_dir().map(|home| home.join(".cache"))),
            aliases: BTreeMap::new(),
            runtime_index_checks: false,
            require_index_proofs: false,
            single_shot: false,
            memory64: false,
            wasm3: false,
            relaxed_simd: false,
            tail_calls: false,
            target: None,
            emit_test_metadata: false,
            check_only: false,
            max_workers: None,
            frontend_workers: None,
            semantic_workers: None,
            inference_budget: None,
            stack_mb: None,
            heap_mb: None,
            transport_mb: None,
            profile_backend: false,
            profile_trace: false,
            input_mode: None,
            storage: None,
            native_assets: None,
            expected_compiler_identity: None,
            extra_args: Vec::new(),
        }
    }
}

impl BuildOptions {
    fn validate_target(&self) -> Result<(), String> {
        match self.target.as_deref() {
            None | Some("wasm" | "wasm64") => Ok(()),
            Some("wasm32") if !self.memory64 => Ok(()),
            Some("wasm32") => Err("wasm32 target conflicts with memory64".into()),
            Some(target) => Err(format!("unsupported compiler target {target}")),
        }
    }

    fn flags(&self, build: bool, project: bool) -> Vec<String> {
        let mut args = Vec::new();
        if build {
            for (enabled, flag) in [
                (self.single_shot, "--single-shot"),
                (
                    self.memory64 || self.target.as_deref() == Some("wasm64"),
                    "--memory64",
                ),
                (self.wasm3, "--wasm3"),
                (self.relaxed_simd, "--relaxed-simd"),
                (self.tail_calls, "--tail-calls"),
                (self.emit_test_metadata, "--test"),
            ] {
                if enabled {
                    args.push(flag.into());
                }
            }
        }
        for (value, flag) in [
            (self.inference_budget, "--inference-budget"),
            (
                self.frontend_workers
                    .or(self.max_workers)
                    .filter(|_| build || project),
                "--frontend-workers",
            ),
            (
                self.semantic_workers.or(self.max_workers).filter(|_| build),
                "--semantic-workers",
            ),
            (self.stack_mb.filter(|_| build), "--stack-mb"),
            (self.heap_mb.filter(|_| build), "--heap-mb"),
            (self.transport_mb.filter(|_| build), "--transport-mb"),
        ] {
            if let Some(value) = value {
                args.extend([flag.into(), value.to_string()]);
            }
        }
        args
    }

    pub(crate) fn cli_args(&self, command: &str) -> Result<Vec<String>, String> {
        self.validate_target()?;
        let build = matches!(command, "build" | "build-project");
        let mut args = self.flags(build, command.ends_with("-project"));
        if self.runtime_index_checks && (build || command == "dependencies") {
            if self.require_index_proofs || (build && self.dependencies.is_none()) {
                return Err("--runtime-index-checks requires a bundle or serve-project and conflicts with --require-index-proofs".into());
            }
            args.push("--runtime-index-checks".into());
        }
        if self.check_only && command.starts_with("check") {
            args.push("--check-only".into());
        }
        if self.profile_backend && build {
            args.push("--profile".into());
        }
        if self.require_index_proofs && (build || command.starts_with("check")) {
            args.push("--require-index-proofs".into());
        }
        args.extend([
            "--prelude".into(),
            self.prelude
                .as_deref()
                .map_or_else(|| "none".into(), |path| path.to_string_lossy().into_owned()),
        ]);
        for (flag, path) in [
            ("--std-root", &self.std_root),
            ("--dependencies", &self.dependencies),
        ] {
            if let Some(path) = path {
                if flag == "--dependencies" && !build {
                    continue;
                }
                args.extend([flag.into(), path.to_string_lossy().into_owned()]);
            }
        }
        for (prefix, dir) in &self.aliases {
            args.extend(["--alias".into(), format!("{prefix}={}", dir.display())]);
        }
        if let Some(mode) = &self.input_mode {
            args.extend(["--input-mode".into(), mode.clone()]);
        }
        args.extend(self.extra_args.iter().cloned());
        Ok(args)
    }

    /// Convert native squid project flags to the corresponding session options.
    /// The caller can use this when a project requires runtime index checks.
    pub fn from_project_flags(args: &[String]) -> Result<Self, String> {
        let mut opts = Self::default();
        let mut args = args.iter().map(String::as_str);
        while let Some(flag) = args.next() {
            match flag {
                "--runtime-index-checks" => opts.runtime_index_checks = true,
                "--require-index-proofs" => opts.require_index_proofs = true,
                "--single-shot" => opts.single_shot = true,
                "--memory64" => opts.memory64 = true,
                "--wasm3" => opts.wasm3 = true,
                "--relaxed-simd" => opts.relaxed_simd = true,
                "--tail-calls" => opts.tail_calls = true,
                "--test" => opts.emit_test_metadata = true,
                "--profile" => opts.profile_backend = true,
                _ => {
                    let value = args
                        .next()
                        .ok_or_else(|| format!("{flag} requires a value"))?;
                    let number = || {
                        value
                            .parse::<u32>()
                            .map(Some)
                            .map_err(|_| format!("invalid {flag} value {value}"))
                    };
                    match flag {
                        "--prelude" => opts.prelude = (value != "none").then(|| value.into()),
                        "--std-root" => opts.std_root = Some(value.into()),
                        "--dependencies" => opts.dependencies = Some(value.into()),
                        "--input-mode" => opts.input_mode = Some(value.into()),
                        "--frontend-workers" => opts.frontend_workers = number()?,
                        "--semantic-workers" => opts.semantic_workers = number()?,
                        "--inference-budget" => opts.inference_budget = number()?,
                        "--stack-mb" => opts.stack_mb = number()?,
                        "--heap-mb" => opts.heap_mb = number()?,
                        "--transport-mb" => opts.transport_mb = number()?,
                        "--alias" => {
                            let (prefix, root) =
                                value.split_once('=').ok_or("expected --alias PREFIX=DIR")?;
                            opts.aliases.insert(prefix.into(), root.into());
                        }
                        _ => return Err(format!("unsupported session option {flag}")),
                    }
                }
            }
        }
        Ok(opts)
    }
}

#[derive(Clone, Debug)]
pub struct Diagnostic {
    pub code: String,
    pub filename: String,
    pub stage: String,
    pub start: usize,
    pub end: usize,
    pub message: String,
    /// Includes UTF-16 locations, related spans, origins and details when emitted.
    pub raw: JsonValue,
}

impl Diagnostic {
    fn from_json(raw: &JsonValue) -> Result<Self, String> {
        let string = |key| {
            raw.get(key)
                .and_then(JsonValue::as_str)
                .map(str::to_owned)
                .ok_or_else(|| format!("diagnostic missing {key}: {raw:?}"))
        };
        let offset = |key| {
            raw.get(key)
                .and_then(JsonValue::as_u64)
                .and_then(|n| usize::try_from(n).ok())
                .ok_or_else(|| format!("invalid diagnostic {key}: {raw:?}"))
        };
        let start = offset("start")?;
        let end = offset("end")?;
        if end < start {
            return Err(format!("reversed diagnostic span: {raw:?}"));
        }
        Ok(Self {
            code: string("code")?,
            filename: string("filename")?,
            stage: string("stage")?,
            start,
            end,
            message: string("message")?,
            raw: raw.clone(),
        })
    }
}

#[derive(Clone, Debug, Default)]
pub struct BuildMetrics {
    pub memory_live_bytes: Option<u64>,
    pub memory_coverage: Option<String>,
    pub timings_us: BTreeMap<String, u64>,
    pub cache_hits: Option<u64>,
    pub cache_misses: Option<u64>,
    pub raw_stats: Option<JsonValue>,
}

impl BuildMetrics {
    fn from_json(raw: &JsonValue) -> Self {
        let stats = raw.get("stats").unwrap_or(raw);
        let memory = raw.get("memory").or_else(|| stats.get("memory"));
        let mut timings_us = BTreeMap::new();
        if let Some(fields) = raw.as_object() {
            for (key, value) in fields {
                if let Some(us) = key.strip_suffix("_us").and_then(|_| value.as_u64()) {
                    timings_us.insert(key.clone(), us);
                }
            }
        }
        let phase_profile = stats
            .get("phaseProfile")
            .or_else(|| raw.get("phase_profile"));
        if let Some(profile) = phase_profile {
            if let Some(total) = profile.get("total_us").and_then(JsonValue::as_u64) {
                timings_us.entry("total_us".into()).or_insert(total);
            }
            if let Some(phases) = profile.get("phases").and_then(JsonValue::as_object) {
                for (phase, value) in phases {
                    if let Some(us) = value.get("us").and_then(JsonValue::as_u64) {
                        timings_us.insert(format!("phase.{phase}"), us);
                    }
                }
            }
        }
        let counter = |key| stats.get(key).and_then(JsonValue::as_u64);
        Self {
            memory_live_bytes: memory
                .and_then(|m| m.get("live_bytes"))
                .and_then(JsonValue::as_u64),
            memory_coverage: memory
                .and_then(|m| m.get("coverage"))
                .and_then(JsonValue::as_str)
                .map(str::to_owned),
            timings_us,
            cache_hits: counter("cachedModules"),
            cache_misses: counter("freshModules"),
            raw_stats: raw.get("stats").cloned().or_else(|| {
                (raw.get("kind").and_then(JsonValue::as_str) == Some("compilation"))
                    .then(|| raw.clone())
            }),
        }
    }
}

#[derive(Debug)]
pub struct BuildResult {
    pub ok: bool,
    pub wasm: Option<Vec<u8>>,
    pub diagnostics: Vec<Diagnostic>,
    pub raw_response: JsonValue,
    pub metrics: BuildMetrics,
    /// All JSON-lines records from a CLI invocation (including doc/parse records).
    pub records: Vec<JsonValue>,
    pub stdout: String,
    pub stderr: String,
    pub status: Option<ExitStatus>,
    /// Bytes after the Wasm in native-asset responses. Asset ranges are in raw_response.
    pub asset_payload: Vec<u8>,
}

impl BuildResult {
    pub(crate) fn from_cli(output: std::process::Output) -> Result<Self, String> {
        let stdout = String::from_utf8_lossy(&output.stdout).into_owned();
        let stderr = String::from_utf8_lossy(&output.stderr).into_owned();
        let records = stdout
            .lines()
            .filter(|line| !line.trim().is_empty())
            .map(parse_json)
            .collect::<Result<Vec<_>, _>>()
            .map_err(|error| format!("invalid compiler output: {error}\n{stdout}\n{stderr}"))?;
        let mut diagnostics = Vec::new();
        let mut raw_response = JsonValue::Null;
        for record in &records {
            match record.get("kind").and_then(JsonValue::as_str) {
                Some("diagnostic") => diagnostics.push(Diagnostic::from_json(record)?),
                Some("compilation") => raw_response = record.clone(),
                _ => {}
            }
        }
        let ok = output.status.success();
        if output.status.code().is_none() {
            return Err(format!(
                "compiler crashed ({}):\n{stdout}\n{stderr}",
                output.status
            ));
        }
        if let Some(reported) = raw_response.get("success").and_then(JsonValue::as_bool)
            && reported != ok
        {
            return Err(format!(
                "compiler status disagrees with its compilation record:\n{stdout}\n{stderr}"
            ));
        }
        Ok(Self {
            ok,
            wasm: None,
            diagnostics,
            metrics: BuildMetrics::from_json(&raw_response),
            raw_response,
            records,
            stdout,
            stderr,
            status: Some(output.status),
            asset_payload: Vec::new(),
        })
    }

    #[track_caller]
    pub fn assert_ok(&self) -> &Self {
        assert!(
            self.ok,
            "compilation failed: {:?}\n{}",
            self.diagnostics, self.stderr
        );
        self
    }

    #[track_caller]
    pub fn assert_fails_with_code(&self, code: &str) -> &Diagnostic {
        assert!(!self.ok, "expected rejection {code}, compilation succeeded");
        self.diagnostics
            .iter()
            .find(|diag| diag.code == code)
            .unwrap_or_else(|| {
                panic!(
                    "expected rejection {code}, got {:?}\n{}",
                    self.diagnostics, self.stderr
                )
            })
    }

    /// Checks the compiler's published allocation record. Missing session
    /// metrics fail this assertion. CLI builds can report unavailable coverage.
    #[track_caller]
    pub fn assert_no_memory_leak(&self) -> &Self {
        if self.metrics.memory_coverage.as_deref() == Some("unavailable") {
            assert_eq!(self.metrics.memory_live_bytes, None);
        } else {
            assert_eq!(
                self.metrics.memory_live_bytes,
                Some(0),
                "compiler live allocation record: {:?}",
                self.metrics
            );
        }
        self
    }

    #[track_caller]
    pub fn wasm(&self) -> &[u8] {
        self.assert_ok();
        self.wasm
            .as_deref()
            .expect("compiler result has no Wasm payload")
    }
}

#[derive(Debug)]
pub struct Frame {
    pub metadata: JsonValue,
    pub payload: Vec<u8>,
}

fn check_lengths(meta: usize, payload: usize) -> Result<(), String> {
    if meta == 0 || meta > MAX_METADATA_BYTES || payload > MAX_FRAME_BYTES - 8 - meta {
        return Err(format!(
            "invalid project frame lengths: metadata {meta}, payload {payload}"
        ));
    }
    Ok(())
}

pub fn read_frame(reader: &mut impl Read) -> Result<Frame, String> {
    let mut header = [0; 8];
    reader
        .read_exact(&mut header)
        .map_err(|e| format!("project frame header: {e}"))?;
    let meta = u32::from_le_bytes(header[..4].try_into().unwrap()) as usize;
    let payload = u32::from_le_bytes(header[4..].try_into().unwrap()) as usize;
    check_lengths(meta, payload)?;
    let mut bytes = vec![0; meta];
    reader
        .read_exact(&mut bytes)
        .map_err(|e| format!("project frame metadata: {e}"))?;
    let metadata = parse_json(std::str::from_utf8(&bytes).map_err(|e| e.to_string())?)?;
    if metadata.as_object().is_none() {
        return Err("project frame metadata must be an object".into());
    }
    let mut bytes = vec![0; payload];
    reader
        .read_exact(&mut bytes)
        .map_err(|e| format!("project frame payload: {e}"))?;
    Ok(Frame {
        metadata,
        payload: bytes,
    })
}

/// Encode a frame, including intentionally invalid JSON for protocol tests.
pub fn encode_frame(metadata: &[u8], payload: &[u8]) -> Result<Vec<u8>, String> {
    check_lengths(metadata.len(), payload.len())?;
    let mut bytes = Vec::with_capacity(8 + metadata.len() + payload.len());
    bytes.extend_from_slice(&(metadata.len() as u32).to_le_bytes());
    bytes.extend_from_slice(&(payload.len() as u32).to_le_bytes());
    bytes.extend_from_slice(metadata);
    bytes.extend_from_slice(payload);
    Ok(bytes)
}

struct Process {
    child: Child,
    input: Option<mpsc::Sender<Vec<u8>>>,
    output: Option<mpsc::Receiver<Result<Frame, String>>>,
    stderr: Arc<Mutex<Vec<u8>>>,
    threads: Vec<JoinHandle<()>>,
}

impl Process {
    fn spawn(bin: &Path, args: &[String], cache: Option<&Path>) -> Result<Self, String> {
        // As in Pen, expose only the cache root to the compiler process.
        let mut command = Command::new(bin);
        command.env_clear();
        if let Some(root) = cache.filter(|path| path.is_absolute()) {
            command.env("SQUID_CACHE_DIR", root);
        }
        let mut child = command
            .arg("serve-project")
            .args(args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| format!("launching {} serve-project: {e}", bin.display()))?;
        let mut stdin = child.stdin.take().unwrap();
        let mut stdout = BufReader::new(child.stdout.take().unwrap());
        let mut errors = child.stderr.take().unwrap();
        let (input, writes) = mpsc::channel::<Vec<u8>>();
        let (frames, output) = mpsc::sync_channel(1);
        let stderr = Arc::new(Mutex::new(Vec::new()));
        let log = Arc::clone(&stderr);
        let threads = vec![
            thread::spawn(move || {
                for bytes in writes {
                    if stdin.write_all(&bytes).is_err() {
                        break;
                    }
                }
            }),
            thread::spawn(move || {
                loop {
                    let frame = read_frame(&mut stdout);
                    let failed = frame.is_err();
                    if frames.send(frame).is_err() || failed {
                        break;
                    }
                }
            }),
            thread::spawn(move || {
                const LIMIT: usize = 64 * 1024;
                let mut chunk = [0; 4096];
                while let Ok(n @ 1..) = errors.read(&mut chunk) {
                    let mut log = log.lock().unwrap();
                    let discard = (log.len() + n).saturating_sub(LIMIT);
                    log.drain(..discard);
                    log.extend_from_slice(&chunk[..n]);
                }
            }),
        ];
        Ok(Self {
            child,
            input: Some(input),
            output: Some(output),
            stderr,
            threads,
        })
    }

    fn send(&self, bytes: Vec<u8>) -> Result<(), String> {
        self.input
            .as_ref()
            .ok_or("compiler stdin is closed")?
            .send(bytes)
            .map_err(|_| "compiler stdin disconnected".into())
    }

    fn receive(&self, timeout: Duration) -> Result<Frame, String> {
        self.output
            .as_ref()
            .ok_or("compiler stdout is closed")?
            .recv_timeout(timeout)
            .map_err(|e| format!("waiting for compiler frame: {e}"))?
    }

    fn wait(&mut self, timeout: Duration) -> Result<ExitStatus, String> {
        let start = Instant::now();
        loop {
            if let Some(status) = self.child.try_wait().map_err(|e| e.to_string())? {
                return Ok(status);
            }
            if start.elapsed() >= timeout {
                return Err("timed out waiting for compiler to exit".into());
            }
            thread::sleep(Duration::from_millis(5));
        }
    }

    fn stop(&mut self) -> std::io::Result<ExitStatus> {
        self.input.take();
        self.output.take();
        if self.child.try_wait()?.is_none() {
            let _ = self.child.kill();
        }
        let status = self.child.wait();
        for thread in self.threads.drain(..) {
            let _ = thread.join();
        }
        status
    }

    fn stderr(&self) -> String {
        String::from_utf8_lossy(&self.stderr.lock().unwrap()).into_owned()
    }
}

impl Drop for Process {
    fn drop(&mut self) {
        let _ = self.stop();
    }
}

/// A retained compiler process and the source overlays to replay after restart.
pub struct ProjectClient {
    compiler: PathBuf,
    entry: PathBuf,
    options: BuildOptions,
    files: SourceFiles,
    assets: AssetSources,
    process: Option<Process>,
    hello: JsonValue,
    epoch: String,
    revision: u64,
    next_id: u32,
    pending_build: Option<u32>,
    timeout: Duration,
    last_stderr: String,
}

impl ProjectClient {
    pub fn open(entry: impl AsRef<Path>, options: BuildOptions) -> Result<Self, String> {
        Self::open_with_compiler(squidc_bin(), entry, options)
    }

    pub fn open_with_compiler(
        compiler: impl Into<PathBuf>,
        entry: impl AsRef<Path>,
        options: BuildOptions,
    ) -> Result<Self, String> {
        Self::open_with_timeout(compiler, entry, options, Duration::from_secs(30))
    }

    pub fn open_with_timeout(
        compiler: impl Into<PathBuf>,
        entry: impl AsRef<Path>,
        options: BuildOptions,
        timeout: Duration,
    ) -> Result<Self, String> {
        let cwd = std::env::current_dir().map_err(|e| e.to_string())?;
        let entry = absolute(&cwd, entry.as_ref());
        let mut client = Self {
            compiler: compiler.into(),
            entry,
            files: BTreeMap::new(),
            assets: BTreeMap::new(),
            options,
            process: None,
            hello: JsonValue::Null,
            epoch: String::new(),
            revision: 0,
            next_id: 1,
            pending_build: None,
            timeout,
            last_stderr: String::new(),
        };
        let files = std::mem::take(&mut client.options.files);
        client.set_files(files);
        client.restart()?;
        Ok(client)
    }

    pub fn restart(&mut self) -> Result<(), String> {
        self.dispose()?;
        self.options.validate_target()?;
        if self.options.require_index_proofs
            || self
                .options
                .input_mode
                .as_deref()
                .is_some_and(|mode| mode != "project")
        {
            return Err(
                "serve-project supports project input mode with its own index-proof policy".into(),
            );
        }
        self.pending_build = None;
        self.next_id = 1;
        self.revision = 0;
        self.epoch.clear();
        let cwd = std::env::current_dir().map_err(|e| e.to_string())?;
        let path = |value: &Option<PathBuf>| match value {
            Some(path) => json_path(&absolute(&cwd, path)),
            None => Ok(JsonValue::Null),
        };
        let mut imports = Vec::new();
        for (prefix, root) in &self.options.aliases {
            let prefix = if prefix.ends_with('/') {
                prefix.clone()
            } else {
                format!("{prefix}/")
            };
            imports.push(JsonValue::Object(object([
                ("prefix", prefix.into()),
                ("root", json_path(&absolute(&cwd, root))?),
            ])));
        }
        let mut metadata = object([
            ("entry", json_path(&self.entry)?),
            ("prelude", path(&self.options.prelude)?),
            ("stdRoot", path(&self.options.std_root)?),
            ("dependencies", path(&self.options.dependencies)?),
            ("imports", JsonValue::Array(imports)),
            (
                "profileBackend",
                JsonValue::Bool(self.options.profile_backend),
            ),
            ("profileTrace", JsonValue::Bool(self.options.profile_trace)),
        ]);
        if let Some(storage) = &self.options.storage {
            metadata.insert("storage".into(), storage.clone());
        }
        if let Some(assets) = &self.options.native_assets {
            metadata.insert("nativeAssets".into(), assets.clone());
        }
        let mut args = self.options.flags(true, true);
        if self.options.runtime_index_checks {
            args.push("--runtime-index-checks".into());
        }
        args.extend(self.options.extra_args.iter().cloned());
        self.process = Some(Process::spawn(
            &self.compiler,
            &args,
            self.options.cache_dir.as_deref(),
        )?);
        self.last_stderr.clear();
        let frame = self.receive_frame()?;
        let hello = &frame.metadata;
        let version = hello.get("version").and_then(JsonValue::as_u64);
        let valid_identity = hello
            .get("compilerIdentity")
            .and_then(JsonValue::as_str)
            .is_some_and(|id| {
                id.len() == 64
                    && id
                        .bytes()
                        .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
                    && self
                        .options
                        .expected_compiler_identity
                        .as_deref()
                        .is_none_or(|expected| id == expected)
            });
        if !frame.payload.is_empty()
            || hello.get("kind").and_then(JsonValue::as_str) != Some("hello")
            || hello.get("protocol").and_then(JsonValue::as_str) != Some("squid-project")
            || version != Some(1)
            || !valid_identity
            || hello.get("maxFrameBytes").and_then(JsonValue::as_u64)
                != Some(MAX_FRAME_BYTES as u64)
        {
            return Err(self.fail(format!("invalid serve-project hello: {hello:?}")));
        }
        self.hello = frame.metadata;
        let required = [
            "project-build",
            "utf8_bytes",
            "abort-disposes-process",
            "source-overlays",
        ];
        if required.into_iter().any(|name| !self.supports(name))
            || self.options.native_assets.is_some() && !self.supports("native-assets-v1")
        {
            return Err(self.fail("compiler is missing project capabilities".into()));
        }
        metadata.insert("version".into(), version.unwrap().into());
        let id = self.send_request("open", metadata, &[])?;
        let reply = self.response("open", id)?;
        let epoch = reply.metadata.get("epoch").and_then(JsonValue::as_str);
        if !reply.payload.is_empty()
            || epoch.is_none_or(str::is_empty)
            || reply.metadata.get("revision").and_then(JsonValue::as_u64) != Some(0)
        {
            return Err(self.fail(format!("invalid open reply: {:?}", reply.metadata)));
        }
        self.epoch = epoch.unwrap().into();
        Ok(())
    }

    pub fn pid(&self) -> Option<u32> {
        self.process.as_ref().map(|p| p.child.id())
    }
    pub fn entry(&self) -> &Path {
        &self.entry
    }
    pub fn hello(&self) -> &JsonValue {
        &self.hello
    }
    pub fn compiler_identity(&self) -> &str {
        self.hello
            .get("compilerIdentity")
            .and_then(JsonValue::as_str)
            .unwrap_or("")
    }
    pub fn revision(&self) -> u64 {
        self.revision
    }
    pub fn supports(&self, capability: &str) -> bool {
        self.hello
            .get("capabilities")
            .and_then(JsonValue::as_array)
            .is_some_and(|caps| caps.iter().any(|c| c.as_str() == Some(capability)))
    }

    pub fn files(&self) -> &SourceFiles {
        &self.files
    }

    fn project_path(&self, path: &Path) -> PathBuf {
        absolute(self.entry.parent().unwrap(), path)
    }

    pub fn update(&mut self, path: impl AsRef<Path>, source: impl Into<String>) {
        self.files
            .insert(self.project_path(path.as_ref()), Some(source.into()));
    }

    pub fn delete(&mut self, path: impl AsRef<Path>) {
        self.files.insert(self.project_path(path.as_ref()), None);
    }

    /// Remove an overlay so subsequent builds read this path from disk again.
    pub fn revert(&mut self, path: impl AsRef<Path>) {
        self.files.remove(&self.project_path(path.as_ref()));
    }

    pub fn set_files(&mut self, files: SourceFiles) {
        self.files = files
            .into_iter()
            .map(|(path, source)| (self.project_path(&path), source))
            .collect();
    }

    pub fn rename(&mut self, from: impl AsRef<Path>, to: impl AsRef<Path>) -> Result<(), String> {
        let from = self.project_path(from.as_ref());
        let to = self.project_path(to.as_ref());
        let source = match self.files.get(&from) {
            Some(Some(source)) => source.clone(),
            Some(None) => return Err(format!("{} is deleted", from.display())),
            None => std::fs::read_to_string(&from)
                .map_err(|e| format!("reading {}: {e}", from.display()))?,
        };
        if from != to {
            self.files.insert(from, None);
            self.files.insert(to, Some(source));
        }
        Ok(())
    }

    pub fn set_asset_sources(&mut self, assets: AssetSources) {
        self.assets = assets
            .into_iter()
            .map(|(path, source)| (self.project_path(&path), source))
            .collect();
    }

    fn ranges<'a>(
        files: impl ExactSizeIterator<Item = (&'a PathBuf, Option<&'a [u8]>)>,
        payload: &mut Vec<u8>,
    ) -> Result<JsonValue, String> {
        if files.len() > 4096 {
            return Err("too many overlay files (limit is 4096)".into());
        }
        let mut ranges = Vec::with_capacity(files.len());
        for (path, contents) in files {
            let bytes = contents.unwrap_or_default();
            if bytes.len() > MAX_METADATA_BYTES || payload.len() + bytes.len() > MAX_FRAME_BYTES - 8
            {
                return Err(format!(
                    "overlay exceeds protocol limit: {}",
                    path.display()
                ));
            }
            ranges.push(JsonValue::Object(object([
                ("path", json_path(path)?),
                ("start", (payload.len() as u64).into()),
                ("length", (bytes.len() as u64).into()),
                ("deleted", JsonValue::Bool(contents.is_none())),
            ])));
            payload.extend_from_slice(bytes);
        }
        Ok(JsonValue::Array(ranges))
    }

    fn send_request(
        &mut self,
        kind: &str,
        mut fields: Fields,
        payload: &[u8],
    ) -> Result<u32, String> {
        let id = self.next_id;
        let next = id.checked_add(1).ok_or("project request IDs exhausted")?;
        fields.insert("kind".into(), kind.into());
        fields.insert("id".into(), u64::from(id).into());
        if kind != "open" {
            fields.insert("epoch".into(), self.epoch.clone().into());
            fields.insert("revision".into(), self.revision.into());
        }
        let encoded = encode_frame(JsonValue::Object(fields).to_json().as_bytes(), payload)?;
        self.send_bytes(encoded)?;
        self.next_id = next;
        Ok(id)
    }

    fn response(&mut self, kind: &str, id: u32) -> Result<Frame, String> {
        let frame = self.receive_frame()?;
        let reply = &frame.metadata;
        if reply.get("kind").and_then(JsonValue::as_str) != Some(kind)
            || reply.get("id").and_then(JsonValue::as_u64) != Some(u64::from(id))
            || kind != "open" && reply.get("epoch").and_then(JsonValue::as_str) != Some(&self.epoch)
        {
            return Err(self.fail(format!("unexpected response to {kind} #{id}: {reply:?}")));
        }
        Ok(frame)
    }

    pub fn begin_build(&mut self) -> Result<(), String> {
        self.require_idle()?;
        if self.options.check_only {
            return Err(
                "check_only uses check(), which runs the compiler's check-project command".into(),
            );
        }
        let mut payload = Vec::new();
        let mut fields = object([(
            "sources",
            Self::ranges(
                self.files
                    .iter()
                    .map(|(p, s)| (p, s.as_deref().map(str::as_bytes))),
                &mut payload,
            )?,
        )]);
        if !self.assets.is_empty() {
            if self.options.native_assets.is_none() {
                return Err("asset source overlays require native_assets in BuildOptions".into());
            }
            fields.insert(
                "assetSources".into(),
                Self::ranges(
                    self.assets.iter().map(|(p, s)| (p, s.as_deref())),
                    &mut payload,
                )?,
            );
        }
        self.pending_build = Some(self.send_request("build", fields, &payload)?);
        Ok(())
    }

    pub fn finish_build(&mut self) -> Result<BuildResult, String> {
        let id = self
            .pending_build
            .take()
            .ok_or("no project build pending")?;
        let Frame {
            metadata,
            mut payload,
        } = self.response("build", id)?;
        let parse = || -> Result<_, String> {
            let ok = metadata
                .get("success")
                .and_then(JsonValue::as_bool)
                .ok_or("missing build success")?;
            let revision =
                validation::natural(metadata.get("revision")).ok_or("missing build revision")?;
            if revision != self.revision + u64::from(ok) {
                return Err(format!(
                    "invalid build revision {revision} after {}",
                    self.revision
                ));
            }
            let (diagnostics, wasm_size) = if ok {
                validation::build_stats(metadata.get("stats"))?;
                let size = if self.options.native_assets.is_some() {
                    validation::natural(metadata.get("wasmBytes"))
                        .and_then(|n| usize::try_from(n).ok())
                        .ok_or("invalid wasmBytes")?
                } else {
                    if ["wasmBytes", "assets", "assetStats", "assetDependencies"]
                        .into_iter()
                        .any(|key| metadata.get(key).is_some())
                    {
                        return Err("unexpected native asset response".into());
                    }
                    payload.len()
                };
                let bytes = payload.get(..size).ok_or("invalid wasmBytes")?;
                if !bytes.starts_with(b"\0asm\x01\0\0\0") {
                    return Err("invalid Wasm build response".into());
                }
                crate::wasm_abi::execution::validate(bytes)
                    .map_err(|error| format!("invalid Wasm build response: {error}"))?;
                (Vec::new(), size)
            } else {
                let diagnostics = metadata
                    .get("diagnostics")
                    .and_then(JsonValue::as_array)
                    .filter(|items| !items.is_empty())
                    .ok_or("missing rejected build diagnostics")?;
                if !payload.is_empty() {
                    return Err("unexpected rejected build payload".into());
                }
                (
                    diagnostics
                        .iter()
                        .map(validation::diagnostic)
                        .collect::<Result<Vec<_>, _>>()?,
                    0,
                )
            };
            Ok((ok, revision, diagnostics, wasm_size))
        };
        let (ok, revision, diagnostics, wasm_size) = parse().map_err(|error| self.fail(error))?;
        self.revision = revision;
        let asset_payload = payload.split_off(wasm_size);
        Ok(BuildResult {
            ok,
            wasm: ok.then_some(payload),
            diagnostics,
            metrics: BuildMetrics::from_json(&metadata),
            raw_response: metadata,
            records: Vec::new(),
            stdout: String::new(),
            stderr: self.stderr(),
            status: None,
            asset_payload,
        })
    }

    pub fn build(&mut self) -> Result<BuildResult, String> {
        if self.options.check_only {
            return self.check();
        }
        self.begin_build()?;
        self.finish_build()
    }

    pub fn complete(
        &mut self,
        filename: impl AsRef<Path>,
        byte_offset: u32,
        snapshot: u32,
    ) -> Result<JsonValue, String> {
        self.require_idle()?;
        if !self.supports("editor-completion-v1") {
            return Err("compiler does not advertise editor-completion-v1".into());
        }
        let path = self.project_path(filename.as_ref());
        let filename = json_path(&path)?;
        if snapshot == 0 || filename.as_str().is_none_or(|name| name.len() > 4096) {
            return Err("InvalidCompletionRequest: invalid filename or snapshot".into());
        }
        let source = self.files.get(&path).and_then(Option::as_deref);
        if source.is_some_and(|s| !s.is_char_boundary(byte_offset as usize)) {
            return Err("InvalidCompletionRequest: invalid captured completion position".into());
        }
        if self.files.len() > 4096
            || self
                .files
                .values()
                .flatten()
                .any(|s| s.len() > 16 * 1024 * 1024)
        {
            return Err("InvalidCompletionRequest: completion source budget exceeded".into());
        }
        let mut payload = Vec::new();
        let ranges = Self::ranges(
            self.files
                .iter()
                .map(|(p, s)| (p, s.as_deref().map(str::as_bytes))),
            &mut payload,
        )?;
        let fields = object([
            ("filename", filename),
            ("position", u64::from(byte_offset).into()),
            ("snapshot", u64::from(snapshot).into()),
            ("sources", ranges),
        ]);
        let id = self.send_request("complete", fields.clone(), &payload)?;
        let mut frame = self.response("complete", id)?;
        if !frame.payload.is_empty()
            || frame.metadata.get("revision").and_then(JsonValue::as_u64) != Some(self.revision)
            || frame.metadata.get("snapshot").and_then(JsonValue::as_u64)
                != Some(u64::from(snapshot))
        {
            return Err(self.fail(format!("invalid completion reply: {:?}", frame.metadata)));
        }
        validation::completion(
            &mut frame.metadata,
            &fields,
            self.files.get(&path).and_then(Option::as_deref),
        )
        .map_err(|error| self.fail(error))?;
        Ok(frame.metadata)
    }

    /// Run check-project against the current sources, without changing the build revision.
    pub fn check(&self) -> Result<BuildResult, String> {
        self.query("check-project")
    }
    pub fn doc(&self) -> Result<BuildResult, String> {
        self.query("doc-project")
    }
    pub fn inspect(&self) -> Result<BuildResult, String> {
        self.query("parse-project")
    }

    fn query(&self, command: &str) -> Result<BuildResult, String> {
        self.require_idle()?;
        let mut process = Command::new(&self.compiler);
        process.arg(command);
        if self.files.is_empty() {
            return BuildResult::from_cli(
                process
                    .arg(&self.entry)
                    .args(self.options.cli_args(command)?)
                    .output()
                    .map_err(|e| e.to_string())?,
            );
        }
        // The wire has no CLI query verbs. Materialize a shadow tree for CLI
        // queries so files changed in memory are visible without editing disk.
        let temp = TempProject::new().map_err(|e| e.to_string())?;
        let mut root = self.entry.parent().unwrap();
        while self.files.keys().any(|path| !path.starts_with(root)) {
            root = root
                .parent()
                .ok_or("overlay paths do not share a project root")?;
        }
        if root.parent().is_none() {
            return Err(
                "CLI query overlays must share a project directory below the filesystem root"
                    .into(),
            );
        }
        stage_sources(root, root, &self.files, &temp)?;
        for (path, source) in &self.files {
            if let Some(source) = source {
                temp.write(path.strip_prefix(root).unwrap(), source)
                    .map_err(|e| e.to_string())?;
            }
        }
        let cwd = std::env::current_dir().map_err(|e| e.to_string())?;
        let mut options = self.options.clone();
        let relocate = |path: &mut PathBuf| {
            let path_absolute = absolute(&cwd, path);
            if let Ok(rel) = path_absolute.strip_prefix(root) {
                *path = temp.path().join(rel);
            }
        };
        for path in options
            .prelude
            .iter_mut()
            .chain(options.std_root.iter_mut())
            .chain(options.aliases.values_mut())
        {
            relocate(path);
        }
        let entry = temp.path().join(self.entry.strip_prefix(root).unwrap());
        let output = process
            .arg(entry)
            .args(options.cli_args(command)?)
            .output()
            .map_err(|e| e.to_string())?;
        let mut result = BuildResult::from_cli(output)?;
        for record in &mut result.records {
            restore_paths(record, temp.path(), root);
        }
        restore_paths(&mut result.raw_response, temp.path(), root);
        for diagnostic in &mut result.diagnostics {
            restore_paths(&mut diagnostic.raw, temp.path(), root);
            if let Some(filename) = diagnostic.raw.get("filename").and_then(JsonValue::as_str) {
                diagnostic.filename = filename.into();
            }
        }
        Ok(result)
    }

    fn require_idle(&self) -> Result<(), String> {
        if self.pending_build.is_some() {
            return Err("a project build is already pending".into());
        }
        Ok(())
    }

    /// Send a bounded frame with raw JSON bytes. Use send_raw for invalid headers.
    pub fn send_frame(&mut self, metadata: &[u8], payload: &[u8]) -> Result<(), String> {
        self.send_bytes(encode_frame(metadata, payload)?)
    }

    /// Bypass client request bookkeeping. Restart after raw protocol experiments.
    pub fn send_raw(&mut self, bytes: &[u8]) -> Result<(), String> {
        self.send_bytes(bytes.to_vec())
    }

    fn send_bytes(&mut self, bytes: Vec<u8>) -> Result<(), String> {
        let result = self
            .process
            .as_ref()
            .ok_or("project process is not running")?
            .send(bytes);
        result.map_err(|error| self.fail(error))
    }

    pub fn close_input(&mut self) {
        if let Some(process) = &mut self.process {
            process.input.take();
        }
    }

    pub fn receive_frame(&mut self) -> Result<Frame, String> {
        let result = self
            .process
            .as_ref()
            .ok_or("project process is not running")?
            .receive(self.timeout);
        result.map_err(|error| self.fail(error))
    }

    pub fn stderr(&self) -> String {
        self.process
            .as_ref()
            .map_or_else(|| self.last_stderr.clone(), Process::stderr)
    }

    pub fn try_wait(&mut self) -> Result<Option<ExitStatus>, String> {
        self.process
            .as_mut()
            .ok_or("project process is not running")?
            .child
            .try_wait()
            .map_err(|e| e.to_string())
    }

    pub fn wait_for_exit(&mut self) -> Result<ExitStatus, String> {
        let status = self
            .process
            .as_mut()
            .ok_or("project process is not running")?
            .wait(self.timeout)?;
        self.dispose()?;
        Ok(status)
    }

    /// Cancel a pending build by disposing its process. restart() keeps the overlay.
    pub fn cancel(&mut self) -> Result<(), String> {
        self.dispose()
    }
    pub fn kill(&mut self) -> Result<(), String> {
        self.dispose()
    }

    pub fn dispose(&mut self) -> Result<(), String> {
        self.pending_build = None;
        if let Some(mut process) = self.process.take() {
            let status = process.stop();
            self.last_stderr = process.stderr();
            status.map_err(|e| format!("stopping compiler: {e}"))?;
        }
        Ok(())
    }

    pub fn close(&mut self) -> Result<(), String> {
        self.require_idle()?;
        if self.process.is_none() {
            return Ok(());
        }
        let id = self.send_request("close", Fields::new(), &[])?;
        let reply = self.response("close", id)?;
        if !reply.payload.is_empty()
            || reply.metadata.get("revision").and_then(JsonValue::as_u64) != Some(self.revision)
        {
            return Err(self.fail(format!("invalid close reply: {:?}", reply.metadata)));
        }
        self.close_input();
        let status = self.wait_for_exit().map_err(|error| self.fail(error))?;
        if !status.success() {
            return Err(format!(
                "compiler close failed ({status}): {}",
                self.last_stderr
            ));
        }
        Ok(())
    }

    fn fail(&mut self, error: String) -> String {
        let status = self
            .process
            .as_mut()
            .and_then(|p| p.wait(Duration::from_millis(20)).ok());
        let _ = self.dispose();
        format!(
            "serve-project: {error}{}{}",
            status.map_or_else(String::new, |s| format!(" ({s})")),
            if self.last_stderr.is_empty() {
                String::new()
            } else {
                format!("\n{}", self.last_stderr)
            }
        )
    }
}

// Keep structured query locations usable after the shadow project is dropped.
fn restore_paths(value: &mut JsonValue, shadow: &Path, root: &Path) {
    match value {
        JsonValue::Object(fields) => {
            for (key, value) in fields {
                if matches!(key.as_str(), "filename" | "path")
                    && let JsonValue::Str(text) = value
                    && let Ok(relative) = Path::new(text).strip_prefix(shadow)
                {
                    *text = root.join(relative).to_string_lossy().into_owned();
                } else {
                    restore_paths(value, shadow, root);
                }
            }
        }
        JsonValue::Array(items) => {
            for item in items {
                restore_paths(item, shadow, root);
            }
        }
        _ => {}
    }
}

// Copy source files to real paths so Squid's canonicalization resolves imports
// within the shadow tree. Directory symlinks are deliberately not traversed.
fn stage_sources(
    dir: &Path,
    root: &Path,
    files: &SourceFiles,
    temp: &TempProject,
) -> Result<(), String> {
    let entries = match std::fs::read_dir(dir) {
        Ok(entries) => entries,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(format!("reading {}: {error}", dir.display())),
    };
    for entry in entries {
        let entry = entry.map_err(|e| e.to_string())?;
        let path = entry.path();
        let kind = entry.file_type().map_err(|e| e.to_string())?;
        if kind.is_dir() {
            if !entry.file_name().to_string_lossy().starts_with('.')
                && !["build", "target", "node_modules"]
                    .iter()
                    .any(|name| entry.file_name() == *name)
            {
                stage_sources(&path, root, files, temp)?;
            }
        } else if path.extension().is_some_and(|ext| ext == "sq") && !files.contains_key(&path) {
            temp.write(
                path.strip_prefix(root).unwrap(),
                std::fs::read(&path).map_err(|e| e.to_string())?,
            )
            .map_err(|e| e.to_string())?;
        }
    }
    Ok(())
}
