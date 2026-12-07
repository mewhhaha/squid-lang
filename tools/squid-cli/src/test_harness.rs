//! Compiler and ABI-8 helpers for native integration tests.
//!
//! Use `compile_source` for one-shot builds and `ProjectClient` to test
//! retained revisions. Each `GuestInstance` owns its Wasm store, and results
//! are copied before the guest's invocation arena is reset.

use crate::diag::JsonValue;
pub use crate::project_client::{BuildOptions, BuildResult, Diagnostic, ProjectClient};
use crate::wasm_abi::{
    AbiManifest, ArrayType, GuestError, GuestValue, ParamType, TrapMetadataEntry, ValueType,
    WtimeGuest, WtimeInstance, extract_custom_sections,
};
pub use crate::wasm_abi::{HostImportFn, HostImports};
use std::collections::BTreeMap;
use std::ffi::OsStr;
use std::fs;
use std::io;
use std::path::{Component, Path, PathBuf};
use std::process::{Command, ExitStatus, Output};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use wtime_runtime::{Config, Engine, Linker, Module, Store};

pub fn repo_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .unwrap()
        .parent()
        .unwrap()
        .into()
}

pub fn squidc_bin() -> PathBuf {
    std::env::var_os("SQUIDC_BIN").map_or_else(
        || repo_root().join("compiler-goose/build/squidc-goose"),
        PathBuf::from,
    )
}

pub fn squid_bin() -> PathBuf {
    if let Some(path) =
        std::env::var_os("SQUID_BIN").or_else(|| std::env::var_os("CARGO_BIN_EXE_squid"))
    {
        return path.into();
    }
    let filename = format!("squid{}", std::env::consts::EXE_SUFFIX);
    if let Ok(exe) = std::env::current_exe()
        && let Some(dir) = exe.parent()
    {
        let dir = if dir.ends_with("deps") {
            dir.parent().unwrap_or(dir)
        } else {
            dir
        };
        let bin = dir.join(&filename);
        if bin.is_file() {
            return bin;
        }
    }
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("target/debug")
        .join(filename)
}

pub fn std_root() -> PathBuf {
    repo_root().join("std")
}

pub struct TempProject(PathBuf);

impl TempProject {
    pub fn new() -> io::Result<Self> {
        static NEXT: AtomicU64 = AtomicU64::new(0);
        let parent = std::env::temp_dir();
        #[cfg_attr(not(unix), allow(unused_mut))]
        let mut builder = fs::DirBuilder::new();
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            builder.mode(0o700);
        }
        loop {
            let seq = NEXT.fetch_add(1, Ordering::Relaxed);
            let dir = parent.join(format!("squid-test-{}-{seq}", std::process::id()));
            match builder.create(&dir) {
                Ok(()) => return Ok(Self(dir)),
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
                Err(error) => return Err(error),
            }
        }
    }

    pub fn path(&self) -> &Path {
        &self.0
    }

    fn local_path(&self, path: &Path) -> io::Result<PathBuf> {
        let mut full = self.0.clone();
        let mut has_name = false;
        for component in path.components() {
            match component {
                Component::CurDir => {}
                Component::Normal(name) => {
                    has_name = true;
                    full.push(name);
                    if fs::symlink_metadata(&full).is_ok_and(|m| m.is_symlink()) {
                        return Err(io::Error::new(
                            io::ErrorKind::InvalidInput,
                            format!("symlink in temporary project path {}", full.display()),
                        ));
                    }
                }
                _ => {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidInput,
                        format!(
                            "expected a path inside the temporary project: {}",
                            path.display()
                        ),
                    ));
                }
            }
        }
        if !has_name {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "expected a file path",
            ));
        }
        Ok(full)
    }

    pub fn write(&self, rel: impl AsRef<Path>, content: impl AsRef<[u8]>) -> io::Result<PathBuf> {
        let full = self.local_path(rel.as_ref())?;
        fs::create_dir_all(full.parent().unwrap())?;
        fs::write(&full, content)?;
        Ok(full)
    }

    pub fn remove(&self, rel: impl AsRef<Path>) -> io::Result<()> {
        fs::remove_file(self.local_path(rel.as_ref())?)
    }

    pub fn rename(&self, from: impl AsRef<Path>, to: impl AsRef<Path>) -> io::Result<()> {
        let source = self.local_path(from.as_ref())?;
        let target = self.local_path(to.as_ref())?;
        fs::create_dir_all(target.parent().unwrap())?;
        fs::rename(source, target)
    }

    /// Open a session rooted in this project. Keep the fixture alive while
    /// building or querying the returned client.
    pub fn open(
        &self,
        entry: impl AsRef<Path>,
        options: BuildOptions,
    ) -> Result<ProjectClient, String> {
        ProjectClient::open(
            self.local_path(entry.as_ref()).map_err(|e| e.to_string())?,
            options,
        )
    }
}

impl Drop for TempProject {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum CompilerMode {
    #[default]
    Cli,
    Session,
}

pub fn compile_source(source: &str, options: &BuildOptions) -> Result<BuildResult, String> {
    let mode = if options.runtime_index_checks || options.native_assets.is_some() {
        CompilerMode::Session
    } else {
        CompilerMode::Cli
    };
    compile_source_with(source, options, mode)
}

pub fn compile_source_with(
    source: &str,
    options: &BuildOptions,
    mode: CompilerMode,
) -> Result<BuildResult, String> {
    let entry = options.entry.as_deref().unwrap_or(Path::new("program.sq"));
    compile_files([(entry, source)], entry, options, mode, "build")
}

pub fn compile_project<P: AsRef<Path>, S: AsRef<[u8]>>(
    files: impl IntoIterator<Item = (P, S)>,
    entry: impl AsRef<Path>,
    options: &BuildOptions,
) -> Result<BuildResult, String> {
    let mode = if options.runtime_index_checks || options.native_assets.is_some() {
        CompilerMode::Session
    } else {
        CompilerMode::Cli
    };
    compile_project_with(files, entry, options, mode)
}

pub fn compile_project_with<P: AsRef<Path>, S: AsRef<[u8]>>(
    files: impl IntoIterator<Item = (P, S)>,
    entry: impl AsRef<Path>,
    options: &BuildOptions,
    mode: CompilerMode,
) -> Result<BuildResult, String> {
    compile_files(files, entry.as_ref(), options, mode, "build-project")
}

fn compile_files<P: AsRef<Path>, S: AsRef<[u8]>>(
    files: impl IntoIterator<Item = (P, S)>,
    entry: &Path,
    options: &BuildOptions,
    mode: CompilerMode,
    command: &str,
) -> Result<BuildResult, String> {
    let temp = TempProject::new().map_err(|e| e.to_string())?;
    for (path, contents) in files {
        temp.write(path, contents).map_err(|e| e.to_string())?;
    }
    for (path, overlay) in &options.files {
        match overlay {
            Some(source) => {
                temp.write(path, source).map_err(|e| e.to_string())?;
            }
            None => match temp.remove(path) {
                Ok(()) => {}
                Err(e) if e.kind() == io::ErrorKind::NotFound => {}
                Err(e) => return Err(e.to_string()),
            },
        }
    }
    let entry = temp.local_path(entry).map_err(|e| e.to_string())?;
    let compiler = squidc_bin();
    if mode == CompilerMode::Session {
        let mut options = options.clone();
        options.files.clear();
        let mut client = ProjectClient::open_with_compiler(compiler, entry, options)?;
        let result = client.build()?;
        client.close()?;
        return Ok(result);
    }
    let verb = if options.check_only {
        "check-project"
    } else {
        command
    };
    // A separate output directory avoids colliding with input fixtures.
    let output = TempProject::new().map_err(|e| e.to_string())?;
    let wasm_path = output.path().join("program.wasm");
    let mut cmd = Command::new(&compiler);
    cmd.arg(verb).arg(entry);
    if !options.check_only {
        cmd.arg(&wasm_path);
    }
    let output = cmd
        .args(options.cli_args(verb)?)
        .output()
        .map_err(|e| format!("launching {}: {e}", compiler.display()))?;
    let mut result = BuildResult::from_cli(output)?;
    if !options.check_only {
        match fs::read(wasm_path) {
            Ok(bytes) if result.ok => result.wasm = Some(bytes),
            Ok(_) => return Err("failed compilation published Wasm output".into()),
            Err(e) if !result.ok && e.kind() == io::ErrorKind::NotFound => {}
            Err(e) => return Err(format!("reading compiler Wasm output: {e}")),
        }
    }
    Ok(result)
}

#[track_caller]
pub fn compile_expected_failure(source: &str, expected: &str) -> BuildResult {
    compile_expected_failure_with(source, expected, &BuildOptions::default())
}

#[track_caller]
pub fn compile_expected_failure_with(
    source: &str,
    expected: &str,
    options: &BuildOptions,
) -> BuildResult {
    let result = compile_source(source, options).expect("compiler execution failed");
    assert_rejected(&result, expected);
    result
}

#[track_caller]
pub fn compile_project_expected_failure<P: AsRef<Path>, S: AsRef<[u8]>>(
    files: impl IntoIterator<Item = (P, S)>,
    entry: impl AsRef<Path>,
    expected: &str,
    options: &BuildOptions,
) -> BuildResult {
    let result = compile_project(files, entry, options).expect("compiler execution failed");
    assert_rejected(&result, expected);
    result
}

#[track_caller]
fn assert_rejected(result: &BuildResult, expected: &str) {
    assert!(
        !result.ok && result.wasm.is_none(),
        "expected compilation rejection {expected}"
    );
    assert!(
        result
            .diagnostics
            .iter()
            .any(|d| d.code == expected || d.message.contains(expected)),
        "expected rejection {expected}, got {:?}\n{}",
        result.diagnostics,
        result.stderr
    );
    if result.metrics.memory_coverage.is_some() || result.metrics.memory_live_bytes.is_some() {
        result.assert_no_memory_leak();
    }
}

#[track_caller]
pub fn compile_and_run<T>(
    source: &str,
    options: &BuildOptions,
    run: impl FnOnce(&mut GuestInstance, &BuildResult) -> T,
) -> T {
    let result = compile_source(source, options).expect("compiler execution failed");
    if result.metrics.memory_coverage.is_some() || result.metrics.memory_live_bytes.is_some() {
        result.assert_no_memory_leak();
    }
    let mut guest = GuestInstance::new(result.wasm()).expect("guest instantiation failed");
    run(&mut guest, &result)
}

/// Public values for ABI tests. String carries UTF-8 bytes over Array U8.
/// Text carries Unicode scalars over Array U32. The compiler supports String
/// results and takes UTF-8 bytes as input through an Array U8 export.
/// Records, general tuples and variants require an application packet codec.
/// Handles are application-defined U32 values.
#[derive(Clone, Debug, PartialEq)]
pub enum AbiValue {
    Unit,
    Bool(bool),
    I8(i8),
    U8(u8),
    I16(i16),
    U16(u16),
    I32(i32),
    U32(u32),
    I64(i64),
    U64(u64),
    F32(f32),
    F64(f64),
    String(String),
    Text(String),
    Bytes(Vec<u8>),
    Array(Vec<AbiValue>),
    View(Vec<AbiValue>),
    Record(BTreeMap<String, AbiValue>),
    Tuple(Vec<AbiValue>),
    Variant {
        tag: String,
        payload: Option<Box<AbiValue>>,
    },
    Handle(u32),
}

macro_rules! convert_values {
    ($(($scalar:ident, $array:ident)),+ $(,)?) => {
        impl AbiValue {
            fn to_guest(&self, ty: ValueType) -> Result<GuestValue, GuestError> {
                let array = match (ty, self) {
                    $( (ValueType::Scalar(crate::wasm_abi::ScalarType::$scalar), Self::$scalar(value)) =>
                        return Ok(GuestValue::$scalar(*value)), )+
                    (ValueType::Scalar(crate::wasm_abi::ScalarType::Unit), Self::Unit) =>
                        return Ok(GuestValue::Unit),
                    (ValueType::Scalar(crate::wasm_abi::ScalarType::Bool), Self::Bool(value)) =>
                        return Ok(GuestValue::Bool(*value)),
                    (ValueType::Scalar(crate::wasm_abi::ScalarType::U32), Self::Handle(value)) =>
                        return Ok(GuestValue::U32(*value)),
                    (ValueType::Array(ArrayType::U8) | ValueType::View(ArrayType::U8), Self::Bytes(bytes)) =>
                        return Ok(GuestValue::ArrayU8(bytes.clone())),
                    (ValueType::Array(ArrayType::U8) | ValueType::View(ArrayType::U8), Self::String(text)) =>
                        return Ok(GuestValue::ArrayU8(text.as_bytes().into())),
                    (ValueType::Array(ArrayType::U32) | ValueType::View(ArrayType::U32), Self::Text(text)) =>
                        return Ok(GuestValue::ArrayU32(text.chars().map(u32::from).collect())),
                    _ => match self {
                        Self::Array(array) | Self::View(array) => array,
                        _ => return Err(GuestError::Runtime(format!("expected {ty}, got {self:?}"))),
                    },
                };
                match ty {
                    $(ValueType::Array(ArrayType::$scalar) | ValueType::View(ArrayType::$scalar) => {
                        let values = array.iter().enumerate().map(|(index, item)| match item {
                            Self::$scalar(value) => Ok(*value),
                            _ => Err(GuestError::Runtime(format!("expected {} at element {index}, got {item:?}",
                                stringify!($scalar)))),
                        }).collect::<Result<_, _>>()?;
                        Ok(GuestValue::$array(values))
                    },)+
                    _ => Err(GuestError::Runtime(format!("expected {ty}, got an array"))),
                }
            }
        }

        impl From<GuestValue> for AbiValue {
            fn from(value: GuestValue) -> Self {
                match value {
                    GuestValue::Unit => Self::Unit,
                    GuestValue::Bool(value) => Self::Bool(value),
                    GuestValue::HostPair(pair) => Self::Tuple(vec![pair.0.into(), pair.1.into()]),
                    $(GuestValue::$scalar(value) => Self::$scalar(value),
                    GuestValue::$array(items) => Self::Array(items.into_iter().map(Self::$scalar).collect()),)+
                }
            }
        }
    };
}

convert_values!(
    (I8, ArrayI8),
    (U8, ArrayU8),
    (I16, ArrayI16),
    (U16, ArrayU16),
    (I32, ArrayI32),
    (U32, ArrayU32),
    (I64, ArrayI64),
    (U64, ArrayU64),
    (F32, ArrayF32),
    (F64, ArrayF64),
);

impl AbiValue {
    pub fn into_bytes(self) -> Result<Vec<u8>, GuestError> {
        match self {
            Self::Bytes(bytes) => Ok(bytes),
            Self::String(text) => Ok(text.into_bytes()),
            Self::Array(items) | Self::View(items) => items
                .into_iter()
                .map(|item| match item {
                    Self::U8(byte) => Ok(byte),
                    _ => Err(GuestError::Runtime(format!("expected U8, got {item:?}"))),
                })
                .collect(),
            _ => Err(GuestError::Runtime(format!("expected bytes, got {self:?}"))),
        }
    }
}

#[derive(Debug)]
pub struct TrapReport {
    pub message: String,
    pub site: Option<TrapMetadataEntry>,
}

pub struct GuestInstance {
    pub guest: WtimeGuest,
    pub runtime: WtimeInstance,
    wasm: Vec<u8>,
}

impl GuestInstance {
    pub fn new(wasm: &[u8]) -> Result<Self, GuestError> {
        Self::with_imports(wasm, Config::default(), &HostImports::default())
    }

    pub fn with_imports(
        wasm: &[u8],
        config: Config,
        imports: &HostImports,
    ) -> Result<Self, GuestError> {
        Self::with_linker(wasm, config, imports, |_, _| Ok(()))
    }

    pub fn with_linker(
        wasm: &[u8],
        config: Config,
        imports: &HostImports,
        configure: impl FnOnce(&mut Store, &mut Linker) -> wtime_runtime::Result<()>,
    ) -> Result<Self, GuestError> {
        let guest = WtimeGuest::compile(wasm, config).map_err(GuestError::Runtime)?;
        let runtime = guest.instantiate_with(imports, configure)?;
        Ok(Self {
            guest,
            runtime,
            wasm: wasm.to_vec(),
        })
    }

    pub fn abi(&self) -> Option<&AbiManifest> {
        self.guest.abi.as_ref()
    }
    pub fn has_host_ro(&self) -> bool {
        matches!(
            self.runtime
                .instance
                .export(&self.runtime.store, "squid:host_ro"),
            Ok(wtime_runtime::External::Memory(_))
        )
    }

    pub fn custom_sections(&self, name: &str) -> Result<Vec<&[u8]>, String> {
        extract_custom_sections(&self.wasm, name)
    }

    pub fn exported_functions(&self) -> impl Iterator<Item = &str> {
        self.guest.exported_functions()
    }

    pub fn call(
        &mut self,
        name: &str,
        arg: impl std::borrow::Borrow<AbiValue>,
    ) -> Result<AbiValue, GuestError> {
        let arg = arg.borrow();
        let value = match self.guest.function(name)?.parameter {
            ParamType::Value(ty) => arg.to_guest(ty)?,
            ParamType::HostPair { meta, view } => {
                if let AbiValue::Tuple(values) = arg
                    && let [first, second] = values.as_slice()
                {
                    let first = first.to_guest(meta)?;
                    let second = second.to_guest(ValueType::View(view))?;
                    GuestValue::HostPair(Box::new((first, second)))
                } else {
                    return Err(GuestError::Runtime("expected a (meta, view) tuple".into()));
                }
            }
            ref ty => {
                return Err(GuestError::Runtime(format!(
                    "use call_with_callback for Foreign exports, got {ty}"
                )));
            }
        };
        self.runtime
            .invoke_abi(&self.guest, name, &value)
            .map(Into::into)
    }

    pub fn call_bytes(
        &mut self,
        name: &str,
        arg: impl std::borrow::Borrow<AbiValue>,
    ) -> Result<Vec<u8>, GuestError> {
        self.call(name, arg)?.into_bytes()
    }

    pub fn call_string(
        &mut self,
        name: &str,
        arg: impl std::borrow::Borrow<AbiValue>,
    ) -> Result<String, GuestError> {
        String::from_utf8(self.call_bytes(name, arg)?)
            .map_err(|e| GuestError::Runtime(e.to_string()))
    }

    pub fn call_text(
        &mut self,
        name: &str,
        arg: impl std::borrow::Borrow<AbiValue>,
    ) -> Result<String, GuestError> {
        let AbiValue::Array(values) = self.call(name, arg)? else {
            return Err(GuestError::Runtime("expected Text as Array U32".into()));
        };
        values
            .into_iter()
            .map(|value| match value {
                AbiValue::U32(cp) => char::from_u32(cp)
                    .ok_or_else(|| GuestError::Runtime(format!("invalid Unicode scalar {cp}"))),
                _ => Err(GuestError::Runtime(format!(
                    "expected U32 code point, got {value:?}"
                ))),
            })
            .collect()
    }

    /// Encode and decode an application-specific ABI packet for structured data.
    pub fn call_with_codec(
        &mut self,
        name: &str,
        value: &AbiValue,
        encode: impl FnOnce(&AbiValue) -> Result<AbiValue, GuestError>,
        decode: impl FnOnce(AbiValue) -> Result<AbiValue, GuestError>,
    ) -> Result<AbiValue, GuestError> {
        decode(self.call(name, encode(value)?)?)
    }

    pub fn call_with_callback(
        &mut self,
        name: &str,
        callback: impl Fn(AbiValue) -> Result<AbiValue, GuestError> + Send + Sync + 'static,
    ) -> Result<AbiValue, GuestError> {
        let ParamType::Callback { parameter, result } = self.guest.function(name)?.parameter else {
            return Err(GuestError::Runtime(format!(
                "{name} does not accept a Foreign callback"
            )));
        };
        self.runtime
            .call_with_callback(
                &self.guest,
                name,
                Arc::new(move |value| {
                    let value = if matches!(parameter, ValueType::View(_)) {
                        let AbiValue::Array(values) = value.into() else {
                            unreachable!("decoded callback view is an array")
                        };
                        AbiValue::View(values)
                    } else {
                        value.into()
                    };
                    callback(value)?.to_guest(result)
                }),
            )
            .map(Into::into)
    }

    pub fn read_constant(&self, name: &str) -> Result<AbiValue, GuestError> {
        let constant = self
            .abi()
            .and_then(|abi| abi.constants.iter().find(|c| c.name == name))
            .ok_or_else(|| {
                GuestError::Runtime(format!("constant `{name}` not found in squid:abi"))
            })?;
        self.runtime
            .read_constant(name, constant.ty)
            .map(Into::into)
    }

    #[track_caller]
    pub fn call_expect_trap(
        &mut self,
        name: &str,
        arg: impl std::borrow::Borrow<AbiValue>,
    ) -> TrapReport {
        match self.call(name, arg) {
            Err(GuestError::Trap { message, trap }) => TrapReport {
                message,
                site: trap,
            },
            other => panic!("expected {name} to trap, got {other:?}"),
        }
    }

    pub fn trap_sites(&self) -> &[TrapMetadataEntry] {
        &self.guest.traps
    }
}

pub fn validate_wasm(wasm: &[u8]) -> wtime_runtime::Result<Module> {
    Engine::new(Config::default())?.compile(wasm)
}

#[derive(Debug)]
pub struct CliOutput {
    pub status: ExitStatus,
    pub code: Option<i32>,
    pub stdout: String,
    pub stderr: String,
}

impl From<Output> for CliOutput {
    fn from(output: Output) -> Self {
        Self {
            status: output.status,
            code: output.status.code(),
            stdout: String::from_utf8_lossy(&output.stdout).into_owned(),
            stderr: String::from_utf8_lossy(&output.stderr).into_owned(),
        }
    }
}

impl CliOutput {
    #[track_caller]
    pub fn assert_ok(&self) -> &Self {
        assert!(
            self.status.success(),
            "squid exited {}\n{}\n{}",
            self.status,
            self.stdout,
            self.stderr
        );
        self
    }

    pub fn json_lines(&self) -> Result<Vec<JsonValue>, String> {
        self.stdout
            .lines()
            .filter(|line| !line.trim().is_empty())
            .map(crate::diag::parse_json)
            .collect()
    }
}

pub fn squid_command() -> Command {
    let mut command = Command::new(squid_bin());
    command.env("SQUIDC_BIN", squidc_bin());
    if std::env::var_os("SQUID_HOME").is_none() {
        command.env("SQUID_HOME", repo_root());
    }
    command
}

pub fn run_squid(args: impl IntoIterator<Item = impl AsRef<OsStr>>) -> io::Result<CliOutput> {
    squid_command().args(args).output().map(Into::into)
}
