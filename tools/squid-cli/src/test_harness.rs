//! Compiler and ABI-8 helpers for native integration tests.
//!
//! Use `compile_source` for one-shot builds and `ProjectClient` to test
//! retained revisions. Each `GuestInstance` owns its Wasm store, and results
//! are copied before the guest's invocation arena is reset.

#[cfg(feature = "rust-reference")]
mod reference;
#[cfg(feature = "rust-reference")]
pub use reference::*;

use crate::diag::JsonValue;
pub use crate::project_client::{BuildOptions, BuildResult, Diagnostic, ProjectClient};
use std::ffi::OsStr;
use std::fs;
use std::io;
use std::path::{Component, Path, PathBuf};
use std::process::{Command, ExitStatus, Output};
use std::sync::atomic::{AtomicU64, Ordering};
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
