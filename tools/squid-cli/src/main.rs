#![forbid(unsafe_code)]

mod aot_run;
mod doc;
mod docs_cmd;
mod fmt;
mod generator_check;
mod lint;
mod lsp;
mod pkg;
mod spec_docs;

use squid_cli::{diag, project_client, test_harness::TempProject, wasi, wasm_abi};

use diag::{JsonValue, byte_to_line_col, format_diagnostics, json_escape, parse_compiler_diagnostics, parse_json};
use std::collections::BTreeMap;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::time::{Duration, Instant};
use wasm_abi::{
    ArrayType, GuestError, GuestValue, HostImports, ParamType, ResultType, ScalarType, TestKind,
    ValueType, WtimeGuest, decode_test_report, parse_cli_value, parse_test_metadata,
};
use wtime_runtime::{Config, FeatureSet};

pub(crate) const VERSION: &str = env!("CARGO_PKG_VERSION");
const WTIME_VERSION: &str = "0.1.17";

const USAGE: &str = "\
Squid — zero-GC, ownership-checked language compiling to WebAssembly + wtime

Usage:
  squid run <ENTRY.sq|MODULE.wasm> [EXPORT] [ARG] [--aot [--opt=fast|peak]] [options]
  squid build <ENTRY.sq> [OUTPUT.wasm] [--wasm-opt[=O2|O3|O4|Os|Oz|none]] [--wasi [--export NAME] [--wasi-buffered-stdin]] [--aot [--opt=fast|peak] [-o OUT]] [--test] [project options]
  squid check <ENTRY.sq> [project options]
  squid test [PATHS...] [--filter TEXT] [--jobs N] [--bail] [--json] [project options]
  squid fmt [--check] [--stdout] [--stdin] <FILE.sq|DIR...>
  squid lint [--simplify] [--json] [--deny-warnings] <FILE.sq|DIR...>
  squid doc [TARGET.sq|DIR] [--search QUERY] [--out DIR [--html]] [--json]
  squid lsp [project options]
  squid pkg <init|add|remove|install|list|check> [args...]
  squid exports <MODULE.wasm>
  squid validate <MODULE.wasm>
  squid dependencies <ENTRY.sq> <OUTPUT.sqdep> [project options]
  squid aot <wtime-aot args...>
  squid guide [--cheatsheet | --idioms | --list | <topic>]
  squid explain [<CODE> | --list]
  squid --version | --help

Project options:
  --prelude PATH|none       Prelude module path (defaults to bundled std/prelude.sq)
  --std-root DIR            Standard library directory (defaults to bundled std/)
  --alias PREFIX/=DIR       Import path alias (repeatable)
  --dependencies FILE       Use a checked .sqdep bundle
  --runtime-index-checks    Keep checks for unproved accesses in builds and bundles
  --require-index-proofs    Require bounds proofs for direct indexing in project source
  --input-mode project|source
  --stack-mb 1..1024        Wasm stack memory budget in MiB (default: 128)
  --heap-mb 1..1024         Wasm heap memory budget in MiB (default: 128)
  --transport-mb 1..1024    Wasm transport budget in MiB (default: 2)
  --wasi                    Emit a WASI preview 1 _start module (stdin -> stdout)
  --wasi-buffered-stdin     Treat short WASI fd_read as EOF (avoids trailing EOF read on files/pipes)
  --wasm-opt[=LEVEL]        Run Binaryen wasm-opt (O2, O3, O4, Os, Oz, none; default: O2 guest, O4 with --wasi)
  --function NAME           Check the emitted Wasm function (needs Python 3 and wasm2wat)
  --require PROPERTY        Require no-indirect, no-growth, no-owner, no-scratch or no-bounds
  --max-scratch BYTES       Limit additional temporary stack use
  --max-payload BYTES       Limit cumulative scratch and array payload requests
  --max-journal BYTES       Limit additional undo bytes
  --report-alloc            Print allocation tiers and optimization decisions to stderr (build)
  --export NAME             Target Squid export for --wasi (default: sole export, main, or solve)
  --relaxed-simd            Enable Wasm 3.0 relaxed SIMD (FMA, min/max, trunc)
  --tail-calls              Enable Wasm 3.0 return_call tail calls
  --memory64                Emit Wasm memory64 (64-bit linear memory addressing)
  --wasm3                   Enable both --relaxed-simd and --tail-calls
  --frontend-workers 1..16  Parallel frontend module checking
  --semantic-workers 1..16  Parallel semantic lowering
  --fuel N                  wtime instruction fuel budget (run/test)
  --profile PROFILE         wtime profile: mvp, stable-core, all-phase3-core (default)
  --opt fast|peak           AOT tier: fast (x64/aarch64, default) or peak (C backend + native SIMD)
  --pgo-gen PATH            Emit PGO-instrumented fast AOT output (with --aot)
  --pgo-use PATH            Use WTPGO1 profile data for fast AOT output (with --aot)
  --target-cpu NAME         Target CPU for native AOT output (e.g. native, x86-64-v3)
  --c-opt auto|O2|O1|O0     C compiler optimization level for --opt=peak / --backend c
  --json                    Machine-readable JSON output";

static TEMP_SEQ: AtomicU64 = AtomicU64::new(1);

pub(crate) struct Toolchain {
    pub(crate) root: PathBuf,
    pub(crate) squidc: Option<PathBuf>,
    pub(crate) wtime_aot: Option<PathBuf>,
    pub(crate) std_root: PathBuf,
}

impl Toolchain {
    fn require_squidc(&self) -> Result<&Path, String> {
        self.squidc.as_deref().ok_or_else(|| {
            let name = exe_name("squidc");
            format!(
                "could not find `{name}` next to `squid` or in `compiler-goose/build/`; build with `sh compiler-goose/build.sh --release`"
            )
        })
    }
}

fn exe_name(base: &str) -> String {
    if cfg!(windows) {
        format!("{base}.exe")
    } else {
        base.to_string()
    }
}

fn resolve_toolchain() -> Result<Toolchain, String> {
    let exe = env::current_exe().map_err(|e| format!("cannot locate squid executable: {e}"))?;
    let exe_dir = exe.parent().unwrap_or_else(|| Path::new("."));

    // Search candidate roots: SQUID_HOME, parent of bin/, and ancestors (git checkout).
    let mut candidates = Vec::new();
    if let Ok(home) = env::var("SQUID_HOME") {
        candidates.push(PathBuf::from(home));
    }
    if let Some(parent) = exe_dir.parent() {
        candidates.push(parent.to_path_buf());
    }
    let mut walk = Some(exe_dir);
    for _ in 0..5 {
        if let Some(dir) = walk {
            candidates.push(dir.to_path_buf());
            walk = dir.parent();
        }
    }
    if let Ok(cwd) = env::current_dir() {
        candidates.push(cwd);
    }

    let root = candidates
        .iter()
        .find(|dir| dir.join("std").join("prelude.sq").is_file())
        .cloned()
        .ok_or_else(|| {
            "could not find Squid standard library (`std/prelude.sq`); set SQUID_HOME".to_string()
        })?;

    let squidc_name = exe_name("squidc");
    let squidc_goose_name = exe_name("squidc-goose");
    let squidc_candidates = [
        env::var("SQUIDC_BIN").ok().map(PathBuf::from),
        Some(exe_dir.join(&squidc_name)),
        Some(root.join("bin").join(&squidc_name)),
        Some(root.join("compiler-goose").join("build").join(&squidc_goose_name)),
        Some(root.join("compiler-goose").join("build").join(exe_name("squidc-goose-dev"))),
    ];
    let squidc = squidc_candidates
        .into_iter()
        .flatten()
        .find(|p| p.is_file());

    let aot_name = exe_name("wtime-aot");
    let wtime_aot = [
        env::var("WTIME_AOT_BIN").ok().map(PathBuf::from),
        Some(exe_dir.join(&aot_name)),
        Some(root.join("bin").join(&aot_name)),
        root.parent()
            .map(|p| p.join("wtime/tools/wtime-aot/target/release").join(&aot_name)),
    ]
    .into_iter()
    .flatten()
    .find(|p| p.is_file())
    .or_else(|| find_in_path(&aot_name));

    let std_root = root.join("std");
    Ok(Toolchain {
        root,
        squidc,
        wtime_aot,
        std_root,
    })
}

pub(crate) fn find_in_path(name: &str) -> Option<PathBuf> {
    let path_var = env::var_os("PATH")?;
    for dir in env::split_paths(&path_var) {
        let candidate = dir.join(name);
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

pub(crate) struct ProjectConfig {
    pub(crate) prelude: Option<String>,
    pub(crate) std_root: Option<String>,
    pub(crate) aliases: BTreeMap<String, String>,
    tests_files: Result<Option<Vec<String>>, String>,
    pub(crate) root: PathBuf,
}

pub(crate) fn discover_squid_json(start_path: &Path) -> Option<ProjectConfig> {
    let start_dir = if start_path.is_dir() {
        start_path.to_path_buf()
    } else {
        start_path.parent()?.to_path_buf()
    };
    let abs = fs::canonicalize(&start_dir).unwrap_or(start_dir);
    let mut cur = Some(abs.as_path());
    while let Some(dir) = cur {
        let manifest = dir.join("squid.json");
        if manifest.is_file() {
            if let Ok(text) = fs::read_to_string(&manifest)
                && let Ok(json) = parse_json(&text)
            {
                return parse_squid_json(dir, &json);
            }
            return None;
        }
        cur = dir.parent();
    }
    None
}

fn parse_squid_json(root: &Path, json: &JsonValue) -> Option<ProjectConfig> {
    let mut aliases = BTreeMap::new();
    let mut std_root = None;
    if let Some(deps) = json.get("dependencies").and_then(|v| v.as_object()) {
        for (name, spec) in deps {
            if let Some(rel) = spec.get("path").and_then(|v| v.as_str()) {
                let target = root.join(rel);
                if name == "std" {
                    let candidate = if target.join("std").join("prelude.sq").is_file() {
                        target.join("std")
                    } else {
                        target
                    };
                    let canon = fs::canonicalize(&candidate).unwrap_or(candidate);
                    std_root = Some(canon.to_string_lossy().into_owned());
                } else {
                    let lib_dir = if target.join("lib").is_dir() {
                        target.join("lib")
                    } else {
                        target
                    };
                    let canon = fs::canonicalize(&lib_dir).unwrap_or(lib_dir);
                    aliases.insert(format!("{name}/"), canon.to_string_lossy().into_owned());
                }
            }
        }
    }
    let prelude = match json.get("prelude") {
        Some(JsonValue::Null) => Some("none".to_string()),
        Some(JsonValue::Str(s)) if s == "none" => Some("none".to_string()),
        Some(JsonValue::Str(s)) if s == "std" => std_root
            .as_ref()
            .map(|r| Path::new(r).join("prelude.sq").to_string_lossy().into_owned()),
        Some(JsonValue::Str(s)) => {
            Some(root.join(s).to_string_lossy().into_owned())
        }
        _ => None,
    };
    let tests_files = parse_test_paths(json);
    Some(ProjectConfig {
        prelude,
        std_root,
        aliases,
        tests_files,
        root: root.to_path_buf(),
    })
}

fn parse_test_paths(json: &JsonValue) -> Result<Option<Vec<String>>, String> {
    let Some(tests) = json.get("tests") else {
        return Ok(None);
    };
    let tests = tests
        .as_object()
        .ok_or("manifest tests must be an object")?;
    if let Some(key) = tests.keys().find(|key| key.as_str() != "files") {
        return Err(format!("manifest tests has unknown field {key}"));
    }
    let Some(files) = tests.get("files") else {
        return Ok(None);
    };
    files
        .as_array()
        .ok_or_else(|| "manifest tests.files must be an array".to_owned())?
        .iter()
        .map(|value| {
            let path = value
                .as_str()
                .filter(|s| !s.is_empty() && !s.contains('\0'))
                .ok_or("manifest tests.files entries must be nonempty strings")?;
            if path.starts_with('/')
                || path.contains(['\\', ':'])
                || Path::new(path)
                    .components()
                    .any(|c| matches!(c, std::path::Component::ParentDir))
            {
                return Err("manifest tests.files entries must be project-relative paths".into());
            }
            Ok(path.to_owned())
        })
        .collect::<Result<Vec<_>, _>>()
        .map(Some)
}

pub(crate) fn fill_project_defaults(
    tc: &Toolchain,
    entry_for_manifest: &Path,
    options: &mut Vec<String>,
) {
    let has_prelude = options.iter().any(|a| a == "--prelude");
    let has_std_root = options.iter().any(|a| a == "--std-root");
    let mut explicit_aliases = Vec::new();
    for i in 0..options.len() {
        if options[i] == "--alias"
            && let Some(val) = options.get(i + 1)
            && let Some((prefix, _)) = val.split_once('=')
        {
            explicit_aliases.push(prefix.to_string());
        }
    }

    if let Some(proj) = discover_squid_json(entry_for_manifest) {
        let std_dir = proj
            .std_root
            .clone()
            .unwrap_or_else(|| tc.std_root.to_string_lossy().into_owned());
        if !has_std_root {
            options.push("--std-root".to_string());
            options.push(std_dir.clone());
        }
        if !has_prelude {
            let p = proj.prelude.unwrap_or_else(|| {
                Path::new(&std_dir)
                    .join("prelude.sq")
                    .to_string_lossy()
                    .into_owned()
            });
            options.push("--prelude".to_string());
            options.push(p);
        }
        for (prefix, dir) in proj.aliases {
            if !explicit_aliases.contains(&prefix) {
                options.push("--alias".to_string());
                options.push(format!("{prefix}={dir}"));
            }
        }
    } else {
        if !has_std_root {
            options.push("--std-root".to_string());
            options.push(tc.std_root.to_string_lossy().into_owned());
        }
        if !has_prelude {
            options.push("--prelude".to_string());
            options.push(
                tc.std_root
                    .join("prelude.sq")
                    .to_string_lossy()
                    .into_owned(),
            );
        }
    }
}

pub(crate) fn make_temp_wasm(tag: &str) -> PathBuf {
    let seq = TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let pid = std::process::id();
    env::temp_dir().join(format!("squid-{tag}-{pid}-{seq}.wasm"))
}

pub(crate) struct CompileResult {
    pub(crate) success: bool,
    pub(crate) stdout: String,
    pub(crate) stderr: String,
}

pub(crate) fn run_squidc(tc: &Toolchain, args: &[String]) -> Result<CompileResult, String> {
    let squidc = tc.require_squidc()?;
    let mut command = Command::new(squidc);
    if (args.first().is_some_and(|arg| arg == "dependencies")
        || args.iter().any(|arg| arg == "--dependencies"))
        && let Some(root) = project_client::BuildOptions::default().cache_dir
        && root.is_absolute()
    {
        command.env("SQUID_CACHE_DIR", root);
    }
    let output = command
        .args(args)
        .output()
        .map_err(|e| format!("failed to launch `{}`: {e}", squidc.display()))?;
    Ok(CompileResult {
        success: output.status.success(),
        stdout: String::from_utf8_lossy(&output.stdout).into_owned(),
        stderr: String::from_utf8_lossy(&output.stderr).into_owned(),
    })
}

pub(crate) fn is_compiler_flag_without_value(arg: &str) -> bool {
    matches!(
        arg,
        "--relaxed-simd"
            | "--tail-calls"
            | "--memory64"
            | "--wasm3"
            | "--test"
            | "--profile"
            | "--check-only"
            | "--require-index-proofs"
            | "--report-alloc"
    )
}

pub(crate) fn is_compiler_flag_with_value(arg: &str) -> bool {
    matches!(
        arg,
        "--prelude"
            | "--std-root"
            | "--alias"
            | "--dependencies"
            | "--input-mode"
            | "--stack-mb"
            | "--heap-mb"
            | "--transport-mb"
            | "--inference-budget"
            | "--frontend-workers"
            | "--semantic-workers"
    )
}

fn build_wtime_config(profile: Option<&str>, fuel: Option<u64>) -> Result<Config, String> {
    let mut cfg = Config::default();
    if let Some(p) = profile {
        match p {
            "mvp" => cfg.features = FeatureSet::mvp(),
            "stable-core" => cfg.features = FeatureSet::stable_core(),
            "all-phase3-core" => cfg.features = FeatureSet::all_phase3_core(),
            "untrusted-worker" => cfg = Config::untrusted_worker(),
            other => return Err(format!("unknown wtime profile `{other}`")),
        }
    }
    if let Some(limit) = fuel {
        cfg.limits.fuel = Some(limit);
    }
    Ok(cfg)
}

// Stage the compiler output until postprocessing and validation succeed.
struct StagedWasm(PathBuf);

impl StagedWasm {
    fn create(dest: &Path) -> std::io::Result<Self> {
        loop {
            let path = make_temp_wasm("staged-build");
            if path.file_name() == dest.file_name() {
                continue;
            }
            match fs::File::create_new(&path) {
                Ok(_) => return Ok(Self(path)),
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
                Err(e) => return Err(e),
            }
        }
    }

    // Keep diagnostics separate from the module. Only publish a checked
    // build once the checker has accepted the exact staged bytes.
    fn check_policy(
        &self,
        dest: &str,
        entry: &str,
        remarks: &str,
        policy: &[String],
        json: bool,
    ) -> std::io::Result<i32> {
        let log = Self::create(Path::new(dest))?;
        fs::write(&log.0, remarks)?;
        let result = Command::new("python3")
            .args([
                "-I",
                "-c",
                include_str!("../../../scripts/check_optimizations.py"),
            ])
            .arg(&self.0)
            .arg("--report")
            .arg(&log.0)
            .arg("--entry")
            .arg(entry)
            .args(policy)
            .output()?;
        eprint!("{}", String::from_utf8_lossy(&result.stderr));
        if result.status.success() {
            let bytes = fs::copy(&self.0, dest)?;
            if !json {
                println!("{dest}: {bytes} bytes, optimization checks passed");
            }
        }
        if json {
            print!("{}", String::from_utf8_lossy(&result.stdout));
        }
        Ok(result.status.code().unwrap_or(1))
    }

    fn finish_wasi(
        &self,
        dest: &str,
        export: Option<&str>,
        options: wasi::WasiOptions,
    ) -> Result<wasi::WasiWrapResult, String> {
        let raw = fs::read(&self.0).map_err(|e| format!("reading compiler output: {e}"))?;
        let wrapped = wasi::wrap_module_as_wasi_with_options(&raw, export, options)?;
        fs::write(dest, &wrapped.bytes).map_err(|e| format!("writing {dest}: {e}"))?;
        Ok(wrapped)
    }

    fn finish_optimized(
        &self,
        dest: &str,
        opts: &[String],
        level: wasi::WasmOptLevel,
    ) -> Result<(usize, usize), String> {
        let raw = fs::read(&self.0).map_err(|e| format!("reading compiler output: {e}"))?;
        let optimized = wasi::optimize_guest_wasm_with_level(&raw, opts, level)?;
        fs::write(dest, &optimized).map_err(|e| format!("writing {dest}: {e}"))?;
        Ok((raw.len(), optimized.len()))
    }
}

impl Drop for StagedWasm {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.0);
    }
}

// Keep compiler numbers and diagnostic records intact, including older compilers' JSON lines.
fn compiler_output_json(stdout: &str) -> String {
    let output = stdout.trim();
    if parse_json(output).is_ok() {
        return output.into();
    }
    let records: Vec<_> = output
        .lines()
        .filter(|line| !line.trim().is_empty())
        .map(|line| {
            if parse_json(line).is_ok() {
                line.to_owned()
            } else {
                json_escape(line)
            }
        })
        .collect();
    format!("[{}]", records.join(","))
}

fn cmd_check_or_build(tc: &Toolchain, command: &str, args: &[String]) -> i32 {
    if args.is_empty() || matches!(args[0].as_str(), "-h" | "--help") {
        println!("{USAGE}");
        return 0;
    }
    let entry = args[0].clone();
    if entry.starts_with('-') {
        eprintln!("Expected entry file, got `{entry}`\n\n{USAGE}");
        return 2;
    }
    let mut destination: Option<String> = None;
    let mut options: Vec<String> = Vec::new();
    let mut json = false;
    let mut wasi = false;
    let mut wasi_buffered_stdin = false;
    let mut wasm_opt = false;
    let mut wasm_opt_level: Option<wasi::WasmOptLevel> = None;
    let mut wasi_export: Option<String> = None;
    let mut aot = false;
    let mut aot_out: Option<String> = None;
    let mut aot_opts = aot_run::AotBuildOptions::default();
    let mut aot_extra: Vec<String> = Vec::new();
    let mut policy = Vec::new();

    let mut i = 1usize;
    while i < args.len() {
        let arg = args[i].as_str();
        if arg == "--json" {
            json = true;
            i += 1;
        } else if command == "build"
            && matches!(
                arg,
                "--function" | "--require" | "--max-scratch" | "--max-journal" | "--max-payload"
            )
        {
            let Some(value) = args.get(i + 1).filter(|v| !v.starts_with("--")) else {
                eprintln!("Missing value for {arg}");
                return 2;
            };
            policy.push(format!("{arg}={value}"));
            i += 2;
        } else if command == "build" && arg == "--wasi" {
            wasi = true;
            i += 1;
        } else if command == "build" && arg == "--wasi-buffered-stdin" {
            wasi_buffered_stdin = true;
            i += 1;
        } else if command == "build" && (arg == "--wasm-opt" || arg.starts_with("--wasm-opt=")) {
            wasm_opt = true;
            if let Some(raw) = arg.strip_prefix("--wasm-opt=") {
                match wasi::WasmOptLevel::parse(raw) {
                    Ok(level) => wasm_opt_level = Some(level),
                    Err(e) => {
                        eprintln!("{e}");
                        return 2;
                    }
                }
            }
            i += 1;
        } else if command == "build" && arg == "--export" {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for {arg}");
                return 2;
            };
            wasi_export = Some(val.clone());
            i += 2;
        } else if command == "build" && arg == "--aot" {
            aot = true;
            i += 1;
        } else if command == "build" && (arg == "--opt" || arg.starts_with("--opt=")) {
            let raw = if let Some(v) = arg.strip_prefix("--opt=") {
                i += 1;
                v
            } else {
                let Some(val) = args.get(i + 1) else {
                    eprintln!("Missing value for --opt");
                    return 2;
                };
                i += 2;
                val.as_str()
            };
            match aot_run::AotOptTier::parse(raw) {
                Ok(tier) => {
                    aot = true;
                    aot_opts.opt = Some(tier);
                }
                Err(e) => {
                    eprintln!("{e}");
                    return 2;
                }
            }
        } else if command == "build" && (arg == "-o" || arg == "--out") {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for {arg}");
                return 2;
            };
            if aot {
                aot_out = Some(val.clone());
            } else {
                destination = Some(val.clone());
            }
            i += 2;
        } else if command == "build" && arg == "--backend" {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for {arg}");
                return 2;
            };
            aot = true;
            aot_opts.backend = Some(val.clone());
            aot_extra.push("--backend".to_string());
            aot_extra.push(val.clone());
            i += 2;
        } else if command == "build" && arg == "--guard-pages" {
            aot = true;
            aot_opts.guard_pages = true;
            aot_extra.push(arg.to_string());
            i += 1;
        } else if command == "build" && arg == "--cdylib" {
            aot = true;
            aot_extra.push(arg.to_string());
            i += 1;
        } else if command == "build" && arg == "--pgo-gen" {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for {arg}");
                return 2;
            };
            aot = true;
            aot_opts.pgo_gen = Some(val.clone());
            i += 2;
        } else if command == "build" && arg == "--pgo-use" {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for {arg}");
                return 2;
            };
            aot = true;
            aot_opts.pgo_use = Some(val.clone());
            i += 2;
        } else if command == "build" && arg == "--target-cpu" {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for {arg}");
                return 2;
            };
            aot = true;
            aot_opts.target_cpu = Some(val.clone());
            i += 2;
        } else if command == "build" && arg == "--c-opt" {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for {arg}");
                return 2;
            };
            aot = true;
            aot_opts.c_opt = Some(val.clone());
            i += 2;
        } else if is_compiler_flag_without_value(arg)
            || (command != "check" && arg == "--runtime-index-checks")
        {
            options.push(arg.to_string());
            i += 1;
        } else if is_compiler_flag_with_value(arg) {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for {arg}");
                return 2;
            };
            options.push(arg.to_string());
            options.push(val.clone());
            i += 2;
        } else if i == 1 && command != "check" && !arg.starts_with('-') {
            destination = Some(arg.to_string());
            i += 1;
        } else {
            eprintln!("Unexpected argument: {arg}\n\n{USAGE}");
            return 2;
        }
    }

    if options.iter().any(|arg| arg == "--runtime-index-checks")
        && options.iter().any(|arg| arg == "--require-index-proofs")
    {
        eprintln!("--runtime-index-checks conflicts with --require-index-proofs");
        return 2;
    }
    let report = options.iter().any(|arg| arg == "--report-alloc");
    if !policy.is_empty() {
        if policy
            .iter()
            .filter(|arg| arg.starts_with("--function="))
            .count()
            != 1
            || wasi
            || wasm_opt
            || aot
            || options.iter().any(|arg| arg == "--dependencies")
        {
            eprintln!("Optimization checks require one --function and a plain Wasm project build");
            return 2;
        }
        if !report {
            options.push("--report-alloc".to_string());
        }
    }
    if command == "dependencies" && destination.is_none() {
        eprintln!("Usage: squid dependencies <ENTRY.sq> <OUTPUT.sqdep> [project options]");
        return 2;
    }
    if wasi && aot {
        eprintln!("--wasi and --aot cannot be combined");
        return 2;
    }
    if wasi_export.is_some() && !wasi {
        eprintln!("--export requires --wasi");
        return 2;
    }
    if wasi_buffered_stdin && !wasi {
        eprintln!("--wasi-buffered-stdin requires --wasi");
        return 2;
    }

    fill_project_defaults(tc, Path::new(&entry), &mut options);

    if command == "build" && destination.is_none() {
        let stem = Path::new(&entry)
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("out");
        destination = Some(format!("build/{stem}.wasm"));
    }

    if let Some(dest) = &destination
        && let Some(parent) = Path::new(dest).parent()
        && !parent.as_os_str().is_empty()
        && let Err(e) = fs::create_dir_all(parent)
    {
        eprintln!("Failed to create directory {}: {e}", parent.display());
        return 1;
    }

    let mut compiler_args = vec![
        match command {
            "check" => "check-project".to_string(),
            "build" => "build-project".to_string(),
            _ => command.to_string(),
        },
        entry.clone(),
    ];
    let mut staged_file = None;
    if let Some(dest) = &destination {
        if wasi || wasm_opt || !policy.is_empty() {
            let stage = match StagedWasm::create(Path::new(dest)) {
                Ok(file) => file,
                Err(e) => {
                    eprintln!("Failed to stage Wasm build for {dest}: {e}");
                    return 1;
                }
            };
            compiler_args.push(stage.0.to_string_lossy().into_owned());
            if wasi {
                compiler_args.push("--single-shot".to_string());
            }
            staged_file = Some(stage);
        } else {
            compiler_args.push(dest.clone());
        }
    }
    compiler_args.extend_from_slice(&options);

    let compile = if command == "check" {
        generator_check::check_if_configured(tc, Path::new(&entry), &compiler_args[2..]).and_then(
            |generated| match generated {
                Some(result) => Ok(result),
                None => run_squidc(tc, &compiler_args),
            },
        )
    } else {
        run_squidc(tc, &compiler_args)
    };
    let res = match compile {
        Ok(r) => r,
        Err(e) => {
            eprintln!("{e}");
            return 1;
        }
    };

    if res.success && !policy.is_empty() {
        if report {
            eprint!("{}", res.stderr);
        }
        let stage = staged_file.as_ref().unwrap();
        let dest = destination.as_deref().unwrap();
        return match stage.check_policy(dest, &entry, &res.stderr, &policy, json) {
            Ok(code) => code,
            Err(error) => {
                eprintln!("Optimization check failed for {dest}: {error}");
                1
            }
        };
    }

    if json && ((!wasi && !wasm_opt) || !res.success) {
        if !res.stdout.is_empty() {
            print!("{}", diag::enrich_compiler_output(&res.stdout));
        }
        if !res.stderr.is_empty() {
            eprint!("{}", res.stderr);
        }
        return if res.success { 0 } else { 1 };
    }

    if !json {
        let diags = parse_compiler_diagnostics(&res.stdout);
        if !diags.is_empty() {
            eprintln!("{}", format_diagnostics(&diags));
        }
    }
    if !res.stderr.trim().is_empty() {
        eprintln!("{}", res.stderr.trim_end());
    }
    if !res.success {
        return 1;
    }

    if wasm_opt
        && !wasi
        && let (Some(file), Some(dest)) = (&staged_file, &destination)
    {
        let level = wasm_opt_level.unwrap_or(wasi::WasmOptLevel::O2);
        match file.finish_optimized(dest, &options, level) {
            Ok((before, after)) if json => {
                println!(r#"{{"success":true,"compiler":{},"bytes":{after},"wasm_opt":{{"status":"applied","before":{before},"after":{after}}}}}"#,
                    compiler_output_json(&res.stdout));
                return 0;
            }
            Ok(_) => {}
            Err(error) => {
                eprintln!("Failed to optimize Wasm: {error}");
                if json {
                    println!(r#"{{"success":false,"compiler":{},"wasm_opt":{{"status":"failed","error":{}}}}}"#,
                        compiler_output_json(&res.stdout), json_escape(&error));
                }
                return 1;
            }
        }
    }

    if command == "check"
        && let Ok(source) = fs::read_to_string(&entry)
    {
        for w in lint::lint_source_with_path(&source, Some(Path::new(&entry))) {
            if w.severity == lint::LintSeverity::Warning {
                let (line, col, _, _) = byte_to_line_col(&source, w.start);
                eprintln!("{entry}:{line}:{col}: warning [{}] {}", w.code, w.message);
            }
        }
    }

    if let Some(dest) = &destination {
        if wasi && let Some(file) = staged_file {
            let wasi_opts = wasi::WasiOptions {
                short_read_eof: wasi_buffered_stdin,
                wasm_opt_level: if wasm_opt {
                    wasm_opt_level.unwrap_or(wasi::WasmOptLevel::O4)
                } else {
                    wasi::WasmOptLevel::Default
                },
            };
            let wrapped = match file.finish_wasi(dest, wasi_export.as_deref(), wasi_opts) {
                Ok(wrapped) => wrapped,
                Err(error) => {
                    eprintln!("Failed to emit WASI module: {error}");
                    if json {
                        println!(r#"{{"success":false,"wasi":true,"compiler":{},"error":{}}}"#,
                            compiler_output_json(&res.stdout), json_escape(&error));
                    }
                    return 1;
                }
            };
            use wasi::WasmOptStatus;
            match &wrapped.wasm_opt {
                WasmOptStatus::NotFound => eprintln!("note: wasm-opt not found on PATH; using built-in WASI optimization"),
                WasmOptStatus::Failed(reason) => eprintln!("warning: wasm-opt failed; using validated WASI output ({})",
                    reason.lines().next().unwrap_or(reason)),
                _ => {}
            }
            if json {
                let status = match &wrapped.wasm_opt {
                    WasmOptStatus::Applied { before, after } => format!(r#"{{"status":"applied","before":{before},"after":{after}}}"#),
                    WasmOptStatus::Skipped => r#"{"status":"skipped"}"#.into(),
                    WasmOptStatus::NotFound => r#"{"status":"not_found"}"#.into(),
                    WasmOptStatus::NotSmaller => r#"{"status":"not_smaller"}"#.into(),
                    WasmOptStatus::Failed(error) => format!(r#"{{"status":"failed","error":{}}}"#, json_escape(error)),
                };
                println!(r#"{{"success":true,"compiler":{},"wasi":true,"export":{},"bytes":{},"wasm_opt":{status}}}"#,
                    compiler_output_json(&res.stdout), json_escape(&wrapped.export_name), wrapped.bytes.len());
            } else {
                println!("{dest}: {} bytes (wasi preview1, export `{}`)", wrapped.bytes.len(), wrapped.export_name);
            }
            return 0;
        }
        let size = fs::metadata(dest).map(|m| m.len()).unwrap_or(0);
        println!("{dest}: {size} bytes");
        if aot {
            if aot_opts.backend.as_deref() == Some("rust") {
                let Some(aot_bin) = &tc.wtime_aot else {
                    eprintln!("wtime-aot binary not found alongside squid");
                    return 1;
                };
                let native_out = aot_out.unwrap_or_else(|| {
                    let p = Path::new(dest);
                    let stem = p.file_stem().and_then(|s| s.to_str()).unwrap_or("out");
                    let parent = p.parent().unwrap_or_else(|| Path::new("."));
                    parent.join(exe_name(stem)).to_string_lossy().into_owned()
                });
                let mut aot_cmd = Command::new(aot_bin);
                aot_cmd.arg(dest).arg("-o").arg(&native_out).args(&aot_extra);
                match aot_cmd.status() {
                    Ok(status) if status.success() => {
                        println!("{native_out}: native AOT output (rust)");
                    }
                    Ok(status) => return status.code().unwrap_or(1),
                    Err(e) => {
                        eprintln!("Failed to launch wtime-aot: {e}");
                        return 1;
                    }
                }
            } else {
                let lib_path = match aot_run::build_aot_cdylib(tc, Path::new(dest), &aot_opts) {
                    Ok(p) => p,
                    Err(e) => {
                        eprintln!("{e}");
                        return 1;
                    }
                };
                let dylib_ext = if cfg!(target_os = "macos") {
                    "dylib"
                } else if cfg!(windows) {
                    "dll"
                } else {
                    "so"
                };
                let native_out = aot_out.unwrap_or_else(|| {
                    let p = Path::new(dest);
                    let stem = p.file_stem().and_then(|s| s.to_str()).unwrap_or("out");
                    let parent = p.parent().unwrap_or_else(|| Path::new("."));
                    parent
                        .join(format!("{stem}.{dylib_ext}"))
                        .to_string_lossy()
                        .into_owned()
                });
                if let Some(parent) = Path::new(&native_out).parent()
                    && !parent.as_os_str().is_empty()
                    && let Err(e) = fs::create_dir_all(parent)
                {
                    eprintln!("Failed to create directory {}: {e}", parent.display());
                    return 1;
                }
                if let Err(e) = fs::copy(&lib_path, &native_out) {
                    eprintln!(
                        "Failed to copy AOT library {} to {}: {e}",
                        lib_path.display(),
                        native_out
                    );
                    return 1;
                }
                let native_size = fs::metadata(&native_out).map(|m| m.len()).unwrap_or(0);
                println!(
                    "{native_out}: {native_size} bytes (native AOT {})",
                    aot_opts.tier_label()
                );
            }
        }
    } else {
        println!("{entry}: checked");
    }
    0
}

fn cmd_run(tc: &Toolchain, args: &[String]) -> i32 {
    if args.is_empty() || matches!(args[0].as_str(), "-h" | "--help") {
        println!("Usage: squid run <ENTRY.sq|MODULE.wasm> [EXPORT] [ARG] [options]");
        return 0;
    }
    let mut positional: Vec<String> = Vec::new();
    let mut compiler_opts: Vec<String> = Vec::new();
    let mut profile: Option<String> = None;
    let mut fuel: Option<u64> = None;
    let mut use_aot = false;
    let mut aot_opts = aot_run::AotBuildOptions::default();

    let mut i = 0usize;
    while i < args.len() {
        let arg = args[i].as_str();
        if arg == "--" {
            positional.extend(args[i + 1..].iter().cloned());
            break;
        } else if arg == "--aot" {
            use_aot = true;
            i += 1;
        } else if arg == "--opt" || arg.starts_with("--opt=") {
            let raw = if let Some(v) = arg.strip_prefix("--opt=") {
                i += 1;
                v
            } else {
                let Some(val) = args.get(i + 1) else {
                    eprintln!("Missing value for --opt");
                    return 2;
                };
                i += 2;
                val.as_str()
            };
            match aot_run::AotOptTier::parse(raw) {
                Ok(tier) => {
                    use_aot = true;
                    aot_opts.opt = Some(tier);
                }
                Err(e) => {
                    eprintln!("{e}");
                    return 2;
                }
            }
        } else if arg == "--backend" {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for --backend");
                return 2;
            };
            use_aot = true;
            aot_opts.backend = Some(val.clone());
            i += 2;
        } else if arg == "--pgo-gen" {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for --pgo-gen");
                return 2;
            };
            use_aot = true;
            aot_opts.pgo_gen = Some(val.clone());
            i += 2;
        } else if arg == "--pgo-use" {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for --pgo-use");
                return 2;
            };
            use_aot = true;
            aot_opts.pgo_use = Some(val.clone());
            i += 2;
        } else if arg == "--target-cpu" {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for --target-cpu");
                return 2;
            };
            use_aot = true;
            aot_opts.target_cpu = Some(val.clone());
            i += 2;
        } else if arg == "--c-opt" {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for --c-opt");
                return 2;
            };
            use_aot = true;
            aot_opts.c_opt = Some(val.clone());
            i += 2;
        } else if arg == "--profile" {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for --profile");
                return 2;
            };
            profile = Some(val.clone());
            i += 2;
        } else if arg == "--fuel" {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for --fuel");
                return 2;
            };
            match val.parse::<u64>() {
                Ok(n) => fuel = Some(n),
                Err(_) => {
                    eprintln!("Invalid --fuel value: {val}");
                    return 2;
                }
            }
            i += 2;
        } else if is_compiler_flag_without_value(arg) {
            compiler_opts.push(arg.to_string());
            i += 1;
        } else if is_compiler_flag_with_value(arg) {
            let Some(val) = args.get(i + 1) else {
                eprintln!("Missing value for {arg}");
                return 2;
            };
            compiler_opts.push(arg.to_string());
            compiler_opts.push(val.clone());
            i += 2;
        } else if arg.starts_with('-') && positional.is_empty() {
            eprintln!("Unknown option `{arg}`");
            return 2;
        } else {
            positional.push(arg.to_string());
            i += 1;
        }
    }

    if positional.is_empty() {
        eprintln!("Usage: squid run <ENTRY.sq|MODULE.wasm> [EXPORT] [ARG] [options]");
        return 2;
    }

    let input = &positional[0];
    let mut temp_wasm: Option<PathBuf> = None;
    let wasm_path: PathBuf = if input.ends_with(".wasm") {
        PathBuf::from(input)
    } else {
        fill_project_defaults(tc, Path::new(input), &mut compiler_opts);
        let tmp = make_temp_wasm("run");
        let mut build_args = vec![
            "build-project".to_string(),
            input.clone(),
            tmp.to_string_lossy().into_owned(),
        ];
        build_args.extend(compiler_opts);
        let res = match run_squidc(tc, &build_args) {
            Ok(r) => r,
            Err(e) => {
                eprintln!("{e}");
                return 1;
            }
        };
        if !res.success {
            let diags = parse_compiler_diagnostics(&res.stdout);
            if !diags.is_empty() {
                eprintln!("{}", format_diagnostics(&diags));
            }
            if !res.stderr.trim().is_empty() {
                eprintln!("{}", res.stderr.trim_end());
            }
            let _ = fs::remove_file(&tmp);
            return 1;
        }
        temp_wasm = Some(tmp.clone());
        tmp
    };

    let bytes = match fs::read(&wasm_path) {
        Ok(b) => b,
        Err(e) => {
            eprintln!("Failed to read {}: {e}", wasm_path.display());
            if let Some(t) = temp_wasm {
                let _ = fs::remove_file(t);
            }
            return 1;
        }
    };
    if let Some(t) = temp_wasm {
        let _ = fs::remove_file(t);
    }

    let cfg = match build_wtime_config(profile.as_deref(), fuel) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("{e}");
            return 2;
        }
    };
    let guest = match WtimeGuest::compile(&bytes, cfg) {
        Ok(g) => g,
        Err(e) => {
            eprintln!("{e}");
            return 1;
        }
    };
    let Some(abi) = &guest.abi else {
        eprintln!("Module does not contain a squid:abi section; use `wtime-cli run` for raw Wasm modules");
        return 1;
    };

    // Determine target export and optional argument.
    let (export_name, raw_arg): (String, Option<&str>) = if positional.len() >= 2 {
        let candidate = &positional[1];
        let is_export = abi.functions.iter().any(|f| f.name == *candidate)
            || abi.constants.iter().any(|c| c.name == *candidate);
        if is_export {
            (candidate.clone(), positional.get(2).map(|s| s.as_str()))
        } else if positional.len() == 2 && abi.functions.len() == 1 {
            (abi.functions[0].name.clone(), Some(candidate.as_str()))
        } else if positional.len() == 2 && abi.functions.iter().any(|f| f.name == "main") {
            ("main".to_string(), Some(candidate.as_str()))
        } else {
            (candidate.clone(), positional.get(2).map(|s| s.as_str()))
        }
    } else if abi.functions.iter().any(|f| f.name == "main") {
        ("main".to_string(), None)
    } else if abi.functions.len() == 1 {
        (abi.functions[0].name.clone(), None)
    } else if abi.constants.len() == 1 && abi.functions.is_empty() {
        (abi.constants[0].name.clone(), None)
    } else {
        eprintln!("Specify an export to run. Available exports:");
        for f in &abi.functions {
            eprintln!("  func {} ({}) -> {}", f.name, f.parameter, f.result);
        }
        for c in &abi.constants {
            eprintln!("  const {}: {}", c.name, c.ty);
        }
        return 2;
    };

    if let Some(c) = abi.constants.iter().find(|c| c.name == export_name) {
        return match guest.read_constant(&c.name, c.ty) {
            Ok(val) => {
                println!("{val}");
                0
            }
            Err(e) => {
                eprintln!("{e}");
                1
            }
        };
    }

    let Some(f) = abi.functions.iter().find(|f| f.name == export_name) else {
        eprintln!("Unknown export `{export_name}`");
        return 1;
    };
    let ParamType::Value(param_ty) = f.parameter else {
        eprintln!(
            "Export `{export_name}` expects a host {} parameter and cannot be invoked directly from the CLI",
            f.parameter
        );
        return 1;
    };
    let arg_val = match parse_cli_value(param_ty, raw_arg) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("{e}");
            return 2;
        }
    };

    if use_aot {
        return match aot_run::run_aot_cached(
            tc,
            &bytes,
            &export_name,
            &f.parameter,
            &arg_val,
            &f.result,
            &aot_opts,
        ) {
            Ok(code) => code,
            Err(e) => {
                eprintln!("{e}");
                1
            }
        };
    }

    match guest.invoke_abi(&export_name, &arg_val) {
        Ok(val) => {
            println!("{val}");
            0
        }
        Err(GuestError::Trap { message, trap }) => {
            if let Some(t) = trap
                && !input.ends_with(".wasm")
                && let Ok(src) = fs::read_to_string(input)
                && (t.end as usize) <= src.len()
                && t.end > t.start
            {
                let (line, col, _, _) = byte_to_line_col(&src, t.start as usize);
                eprintln!("trap at {input}:{line}:{col}: {message}");
            } else {
                eprintln!("trap: {message}");
            }
            3
        }
        Err(GuestError::Runtime(msg)) => {
            eprintln!("runtime error: {msg}");
            1
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum TestModuleKind {
    Checks,
    Traps,
    Rejected,
}

struct DiscoveredModule {
    path: PathBuf,
    kind: TestModuleKind,
    directives: TestDirectives,
    explicit: bool,
}

const IGNORED_DIRS: &[&str] = &[
    ".git",
    "build",
    "target",
    "node_modules",
    "compiler-goose",
    "generated",
];

#[derive(Default)]
struct TestDirectives {
    no_prelude: bool,
    flags: Vec<String>,
    rejection: Option<Vec<String>>,
    rejection_messages: Vec<String>,
}

impl TestDirectives {
    fn parse(source: &str) -> Result<Self, String> {
        let mut directives = Self::default();
        for (index, line) in source.trim_start_matches('\u{feff}').lines().enumerate() {
            let line = line.trim();
            if line.is_empty() {
                continue;
            }
            let Some(comment) = line.strip_prefix("//") else { break };
            let Some((key, value)) = comment.split_once(':') else { continue };
            let value = value.trim();
            match key.trim() {
                "prelude" if value == "none" => directives.no_prelude = true,
                "prelude" => return Err(format!("line {}: expected `// prelude: none`", index + 1)),
                "flags" => for flag in value.split_whitespace() {
                    if !matches!(flag, "--runtime-index-checks" | "--wasm3" | "--relaxed-simd"
                        | "--tail-calls" | "--memory64" | "--single-shot" | "--require-index-proofs")
                    {
                        return Err(format!("line {}: unsupported test compiler flag `{flag}`", index + 1));
                    }
                    directives.flags.push(flag.into());
                },
                "rejects" => directives.rejection.get_or_insert_with(Vec::new).extend(
                    value.split('|').map(str::trim).filter(|code| !code.is_empty()).map(str::to_owned),
                ),
                "rejects-message" if !value.is_empty() => directives.rejection_messages.push(value.into()),
                "rejects-message" => return Err(format!("line {}: expected a rejection message substring", index + 1)),
                _ => {}
            }
        }
        Ok(directives)
    }

    fn expects_rejection(&self) -> bool {
        self.rejection.is_some() || !self.rejection_messages.is_empty()
    }

    fn matches_rejection(&self, diagnostic: &diag::RawDiagnostic) -> bool {
        self.rejection.as_ref().is_none_or(|codes| {
            codes.is_empty() || codes.iter().any(|code| {
                diagnostic.code.contains(code) || diagnostic.message.contains(code)
            })
        }) && self.rejection_messages.iter().all(|text| diagnostic.message.contains(text))
    }
}

fn has_test_declaration(source: &str) -> bool {
    for line in source.lines() {
        let mut s = line.trim_start();
        if s.starts_with("@[") {
            if let Some(idx) = s.find(']') {
                s = s[idx + 1..].trim_start();
            }
        }
        if let Some(rest) = s.strip_prefix("io ") {
            let rest = rest.trim_start();
            let rest = rest
                .strip_prefix("const ")
                .or_else(|| rest.strip_prefix("let "))
                .unwrap_or(rest)
                .trim_start();
            if rest.starts_with("test_") || rest.starts_with("trap_") {
                return true;
            }
        } else if let Some(rest) = s.strip_prefix("test ") {
            let rest = rest.trim_start();
            if rest.starts_with('"') || rest.starts_with("expect_trap ") {
                return true;
            }
        }
    }
    false
}

fn walk_sq_files(
    dir: &Path,
    ignore_dirs: bool,
    only_test_pattern: bool,
    tests_root: &Path,
    out: &mut Vec<(PathBuf, bool)>,
) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    let mut entries: Vec<_> = entries.filter_map(Result::ok).collect();
    entries.sort_by_key(|entry| entry.file_name());
    for entry in entries {
        let path = entry.path();
        if entry.file_type().is_ok_and(|kind| kind.is_dir()) {
            let name = path.file_name().and_then(|s| s.to_str()).unwrap_or("");
            if ignore_dirs && IGNORED_DIRS.contains(&name) {
                continue;
            }
            walk_sq_files(&path, ignore_dirs, only_test_pattern, tests_root, out);
        } else if path.extension().and_then(|s| s.to_str()) == Some("sq") && path.is_file() {
            if only_test_pattern {
                let name = path.file_name().and_then(|s| s.to_str()).unwrap_or("");
                let parent = path.parent().unwrap_or_else(|| Path::new(""));
                let in_tests = parent == tests_root
                    || parent == tests_root.join("traps")
                    || parent.starts_with(tests_root.join("rejected"))
                    || parent.starts_with(tests_root.join("lang"));
                if !name.ends_with(".test.sq") && !in_tests {
                    continue;
                }
            }
            out.push((path, false));
        }
    }
}

fn discover_tests(
    explicit_paths: &[String],
    filter: Option<&str>,
) -> Result<Vec<DiscoveredModule>, String> {
    let cwd = env::current_dir().map_err(|e| format!("cannot get cwd: {e}"))?;
    let mut raw_files: Vec<(PathBuf, bool)> = Vec::new();
    let project = if explicit_paths.is_empty() {
        discover_squid_json(&cwd)
    } else {
        None
    };

    if !explicit_paths.is_empty() {
        for p in explicit_paths {
            let full = cwd.join(p);
            if full.is_dir() {
                walk_sq_files(&full, false, false, &full, &mut raw_files);
            } else if full.is_file() {
                raw_files.push((full, true));
            } else {
                return Err(format!("Expected a test file or directory: {p}"));
            }
        }
    } else if let Some(proj) = project
        && let Some(files) = proj.tests_files?
    {
        for rel in files {
            let full = proj.root.join(&rel);
            if let Ok(target) = full.canonicalize()
                && !target.starts_with(&proj.root)
            {
                return Err(format!(
                    "manifest tests.files path escapes the project: {rel}"
                ));
            }
            if full.is_dir() {
                walk_sq_files(&full, false, false, &full, &mut raw_files);
            } else if full.is_file() {
                raw_files.push((full, true));
            }
        }
    } else {
        let tests_root = cwd.join("tests");
        walk_sq_files(&cwd, true, true, &tests_root, &mut raw_files);
    }

    // Deduplicate while preserving explicitFile flag.
    let mut map: BTreeMap<PathBuf, bool> = BTreeMap::new();
    for (p, explicit) in raw_files {
        let entry = map.entry(p).or_insert(false);
        *entry = *entry || explicit;
    }

    let mut modules = Vec::new();
    for (path, explicit) in map {
        let Ok(source) = fs::read_to_string(&path) else {
            continue;
        };
        let directives = TestDirectives::parse(&source)
            .map_err(|error| format!("{}: {error}", path.strip_prefix(&cwd).unwrap_or(&path).display()))?;
        let in_rejected = path.components().any(|c| c.as_os_str() == "rejected");
        let in_traps = path.components().any(|c| c.as_os_str() == "traps");
        let kind = if directives.expects_rejection() || in_rejected {
            TestModuleKind::Rejected
        } else if in_traps {
            TestModuleKind::Traps
        } else {
            TestModuleKind::Checks
        };
        if !explicit && kind != TestModuleKind::Rejected && !has_test_declaration(&source) {
            if source.contains("test.Report") && source.contains("io ") {
                let rel = path.strip_prefix(&cwd).unwrap_or(&path).display();
                eprintln!(
                    "warn {rel}: mentions `test.Report` with an `io` entry, but declares no `test \"...\"` or `io test_*` test (skipped)"
                );
            }
            continue;
        }
        if let Some(f) = filter {
            let path_str = path.to_string_lossy();
            if !path_str.contains(f) && (kind == TestModuleKind::Rejected || !source.contains(f)) {
                continue;
            }
        }
        modules.push(DiscoveredModule {
            path,
            kind,
            directives,
            explicit,
        });
    }
    Ok(modules)
}

#[derive(Default)]
struct CaseOutcome {
    passed: u64,
    failed: u64,
    assertions_passed: u64,
    assertions_failed: u64,
    ok_line: Option<String>,
    failed_line: Option<String>,
}

#[derive(Default)]
struct ModuleOutcome {
    tests_passed: u64,
    tests_failed: u64,
    assertions_passed: u64,
    assertions_failed: u64,
    ok_lines: Vec<String>,
    failed_lines: Vec<String>,
}

impl ModuleOutcome {
    fn push_case(&mut self, case: CaseOutcome) {
        self.tests_passed += case.passed;
        self.tests_failed += case.failed;
        self.assertions_passed += case.assertions_passed;
        self.assertions_failed += case.assertions_failed;
        if let Some(line) = case.ok_line {
            self.ok_lines.push(line);
        }
        if let Some(line) = case.failed_line {
            self.failed_lines.push(line);
        }
    }
}

fn default_test_jobs() -> usize {
    std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(4)
        .clamp(1, 16)
}

fn invoke_test(
    guest: &WtimeGuest,
    name: &str,
    deadline: Option<Duration>,
) -> Result<GuestValue, GuestError> {
    let Some(deadline) = deadline else {
        return guest.invoke_abi(name, &GuestValue::Unit);
    };
    let (done, wait) = std::sync::mpsc::channel();
    std::thread::scope(|scope| {
        let mut timer = None;
        let result = guest
            .instantiate_with(&HostImports::default(), |store, _| {
                let token = store.cancellation_token();
                timer = Some(scope.spawn(move || {
                    let elapsed = wait.recv_timeout(deadline)
                        == Err(std::sync::mpsc::RecvTimeoutError::Timeout);
                    if elapsed {
                        token.cancel();
                    }
                    elapsed
                }));
                Ok(())
            })
            .and_then(|mut instance| instance.invoke_abi(guest, name, &GuestValue::Unit));
        let _ = done.send(());
        if timer.is_some_and(|timer| timer.join().expect("deadline timer")) {
            Err(GuestError::Runtime(format!(
                "Timeout after {}s",
                deadline.as_secs_f64()
            )))
        } else {
            result
        }
    })
}

fn assertion_line(source: &str, test_line: u32, label: &str) -> Option<usize> {
    if label.is_empty() || test_line == 0 {
        return None;
    }
    let quoted = json_escape(label);
    let mut matching = source
        .lines()
        .enumerate()
        .skip(test_line as usize - 1)
        .take_while(|(i, line)| {
            if *i == test_line as usize - 1 || line.starts_with(char::is_whitespace) {
                return true;
            }
            let keyword = line
                .split(|c: char| !c.is_alphanumeric() && c != '_')
                .next()
                .unwrap_or("");
            !line.starts_with("@[")
                && !line.starts_with('#')
                && !matches!(
                    keyword,
                    "func"
                        | "const"
                        | "let"
                        | "type"
                        | "effect"
                        | "impl"
                        | "contract"
                        | "test"
                        | "import"
                        | "export"
                        | "private"
                        | "io"
                )
        })
        .filter_map(|(i, line)| line.contains(&quoted).then_some(i + 1));
    let line = matching.next()?;
    matching.next().is_none().then_some(line)
}

fn trap_position(source: &str, trap: &wasm_abi::TrapMetadataEntry) -> Option<(usize, usize)> {
    let snippet = source.get(trap.start as usize..trap.end as usize)?;
    if snippet.is_empty() {
        return None;
    }
    let (line, col, start, end) = byte_to_line_col(source, trap.start as usize);
    let line_text = source.get(start..end)?;
    let plausible = match trap.kind {
        wasm_abi::TrapKind::Panic => [snippet, line_text].into_iter().any(|text| {
            text.contains("panic") || !trap.message.is_empty() && text.contains(&trap.message)
        }),
        wasm_abi::TrapKind::Bounds => [snippet, line_text].into_iter().any(|text| {
            ["[", ".at", ".replace", "@array.", "@storage."]
                .into_iter()
                .any(|hint| text.contains(hint))
        }),
        _ => false,
    };
    plausible.then_some((line, col))
}

fn run_single_test_case(
    guest: &WtimeGuest,
    abi: &wasm_abi::AbiManifest,
    display_path: &str,
    case: &wasm_abi::TestMetadata,
    source: &str,
    deadline: Option<Duration>,
) -> CaseOutcome {
    let mut out = CaseOutcome::default();
    let Some(fn_abi) = abi.functions.iter().find(|f| f.name == case.export_name) else {
        out.failed = 1;
        out.failed_line = Some(format!(
            "FAIL {display_path} :: {}: export `{}` missing",
            case.display_name, case.export_name
        ));
        return out;
    };
    if fn_abi.parameter != ParamType::Value(ValueType::Scalar(ScalarType::Unit)) {
        out.failed = 1;
        out.failed_line = Some(format!(
            "FAIL {display_path} :: {}: test parameter must be Unit, got {}",
            case.display_name, fn_abi.parameter
        ));
        return out;
    }

    let label = if case.line > 0 {
        format!("{display_path}:{} :: {}", case.line, case.display_name)
    } else {
        format!("{display_path} :: {}", case.display_name)
    };

    match invoke_test(guest, &case.export_name, deadline) {
        Err(GuestError::Trap { message, trap }) => {
            if case.kind == TestKind::Trap {
                out.passed = 1;
                out.assertions_passed = 1;
                out.ok_line = Some(format!("ok   {label} (trapped as expected)"));
            } else {
                out.failed = 1;
                out.assertions_failed = 1;
                let mut detail = format!("FAIL {label}: unexpected trap: {message}");
                if let Some((line, col)) =
                    trap.as_ref().and_then(|trap| trap_position(source, trap))
                {
                    detail.push_str(&format!("\n    at {display_path}:{line}:{col}"));
                }
                out.failed_line = Some(detail);
            }
        }
        Err(GuestError::Runtime(msg)) => {
            out.failed = 1;
            out.assertions_failed = 1;
            out.failed_line = Some(format!("FAIL {label}: {msg}"));
        }
        Ok(val) => {
            if case.kind == TestKind::Trap {
                out.failed = 1;
                out.assertions_failed = 1;
                out.failed_line = Some(format!(
                    "FAIL {label}: expected trap, but returned {val}"
                ));
                return out;
            }
            match (&fn_abi.result, val) {
                (
                    ResultType::Value(ValueType::Array(ArrayType::U32)),
                    GuestValue::ArrayU32(words),
                ) => match decode_test_report(&words) {
                    Ok(report) => {
                        out.assertions_passed = u64::from(report.passed);
                        out.assertions_failed = u64::from(report.failed);
                        if report.failed == 0 {
                            out.passed = 1;
                            let noun = if report.passed == 1 {
                                "assertion"
                            } else {
                                "assertions"
                            };
                            out.ok_line = Some(format!("ok   {label} ({} {noun})", report.passed));
                        } else {
                            out.failed = 1;
                            let mut detail = format!(
                                "FAIL {label} ({} passed, {} failed):",
                                report.passed, report.failed
                            );
                            for fail in &report.failures {
                                let prefix = if fail.group.is_empty() {
                                    fail.label.clone()
                                } else {
                                    format!("{} / {}", fail.group, fail.label)
                                };
                                detail.push_str(&format!("\n  - {prefix}: {}", fail.message));
                                if let Some(line) = assertion_line(source, case.line, &fail.label) {
                                    detail.push_str(&format!("\n      at {display_path}:{line}"));
                                }
                                if !fail.expected.is_empty() || !fail.actual.is_empty() {
                                    detail.push_str(&format!(
                                        "\n      expected: {}\n      actual:   {}",
                                        fail.expected, fail.actual
                                    ));
                                }
                            }
                            out.failed_line = Some(detail);
                        }
                    }
                    Err(e) => {
                        out.failed = 1;
                        out.assertions_failed = 1;
                        out.failed_line = Some(format!("FAIL {label}: invalid BTST report: {e}"));
                    }
                },
                (ResultType::Value(ValueType::Scalar(ScalarType::Bool)), GuestValue::Bool(ok)) => {
                    if ok {
                        out.passed = 1;
                        out.assertions_passed = 1;
                        out.ok_line = Some(format!("ok   {label}"));
                    } else {
                        out.failed = 1;
                        out.assertions_failed = 1;
                        out.failed_line = Some(format!("FAIL {label}: returned false"));
                    }
                }
                (ResultType::Value(ValueType::Scalar(ScalarType::Unit)), GuestValue::Unit) => {
                    out.passed = 1;
                    out.assertions_passed = 1;
                    out.ok_line = Some(format!("ok   {label}"));
                }
                _ => {
                    out.failed = 1;
                    out.assertions_failed = 1;
                    out.failed_line = Some(format!(
                        "FAIL {label}: unsupported test return type {}",
                        fn_abi.result
                    ));
                }
            }
        }
    }
    out
}

struct TestCompilation {
    success: bool,
    wasm: Option<Vec<u8>>,
    diagnostics: Vec<diag::RawDiagnostic>,
    stderr: String,
}

fn compile_test_module(tc: &Toolchain, module: &DiscoveredModule, compiler_opts: &[String]) -> Result<TestCompilation, String> {
    let mut opts = compiler_opts.to_vec();
    fill_project_defaults(tc, &module.path, &mut opts);
    if module.directives.no_prelude {
        opts.extend(["--prelude".into(), "none".into()]);
    }
    opts.extend(module.directives.flags.iter().cloned());
    opts.push("--test".into());

    // This compiler exposes runtime index checks only through serve-project.
    if opts.iter().any(|arg| arg == "--runtime-index-checks") {
        let options = project_client::BuildOptions::from_project_flags(&opts)?;
        let mut client = project_client::ProjectClient::open_with_compiler(tc.require_squidc()?, &module.path, options)?;
        let build = client.build()?;
        client.close()?;
        return Ok(TestCompilation {
            success: build.ok,
            wasm: build.wasm,
            diagnostics: build
                .diagnostics
                .into_iter()
                .map(|d| diag::RawDiagnostic {
                    raw: d.raw,
                    code: d.code,
                    filename: d.filename,
                    start: d.start,
                    end: d.end,
                    message: d.message,
                })
                .collect(),
            stderr: build.stderr,
        });
    }

    let temp = TempProject::new().map_err(|e| format!("cannot create test output directory: {e}"))?;
    let output = temp.path().join("test.wasm");
    let mut args = vec![
        "build-project".to_string(),
        module.path.to_string_lossy().into_owned(),
        output.to_string_lossy().into_owned(),
    ];
    args.extend(opts);
    let compile = run_squidc(tc, &args)?;
    let wasm = if compile.success && module.kind != TestModuleKind::Rejected {
        Some(fs::read(output).map_err(|e| format!("failed to read test Wasm: {e}"))?)
    } else {
        None
    };
    Ok(TestCompilation {
        success: compile.success,
        wasm,
        diagnostics: parse_compiler_diagnostics(&compile.stdout),
        stderr: compile.stderr,
    })
}

#[allow(clippy::too_many_arguments)]
fn run_test_module(
    tc: &Toolchain,
    module: &DiscoveredModule,
    cwd: &Path,
    compiler_opts: &[String],
    filter: Option<&str>,
    cfg: &Config,
    bail: bool,
    stopped: &AtomicBool,
    case_workers: usize,
    deadline: Option<Duration>,
) -> ModuleOutcome {
    let mut out = ModuleOutcome::default();
    if bail && stopped.load(Ordering::Acquire) {
        return out;
    }

    let display_path = module
        .path
        .strip_prefix(cwd)
        .unwrap_or(&module.path)
        .to_string_lossy()
        .into_owned();
    let (success, wasm, diags, stderr) = match compile_test_module(tc, module, compiler_opts) {
        Ok(result) => (result.success, result.wasm, result.diagnostics, result.stderr),
        Err(error) => {
            out.tests_failed = 1;
            out.failed_lines.push(format!("FAIL {display_path}: {error}"));
            return out;
        }
    };

    if module.kind == TestModuleKind::Rejected {
        if success {
            out.tests_failed = 1;
            out.assertions_failed = 1;
            out.failed_lines.push(format!(
                "FAIL {display_path} (expected compilation rejection, but it compiled)"
            ));
        } else if !diags.iter().any(|d| module.directives.matches_rejection(d)) {
            out.tests_failed = 1;
            out.assertions_failed = 1;
            let expected = module.directives.rejection.as_deref().unwrap_or_default().join(" | ");
            let messages = &module.directives.rejection_messages;
            let got = if diags.is_empty() { stderr.trim().to_owned() } else { format_diagnostics(&diags) };
            out.failed_lines.push(format!(
                "FAIL {display_path}: expected rejection (codes {expected:?}, message substrings {messages:?})\n{got}"
            ));
        } else {
            out.tests_passed = 1;
            out.assertions_passed = 1;
            out.ok_lines
                .push(format!("ok   {display_path} (rejected as expected)"));
        }
        return out;
    }

    let Some(wasm) = wasm else {
        out.tests_failed = 1;
        out.assertions_failed = 1;
        let detail = if !diags.is_empty() {
            format_diagnostics(&diags)
        } else {
            stderr.trim().to_string()
        };
        out.failed_lines
            .push(format!("FAIL {display_path} (compile error):\n{detail}"));
        return out;
    };

    let guest = match WtimeGuest::compile(&wasm, cfg.clone()) {
        Ok(g) => g,
        Err(e) => {
            out.tests_failed = 1;
            out.failed_lines.push(format!("FAIL {display_path}: {e}"));
            return out;
        }
    };

    let mut test_cases = match parse_test_metadata(&wasm) {
        Ok(Some(list)) => list,
        Ok(None) => Vec::new(),
        Err(e) => {
            out.tests_failed = 1;
            out.failed_lines
                .push(format!("FAIL {display_path}: malformed squid:tests: {e}"));
            return out;
        }
    };

    // Fallback to test_* / trap_* exports in squid:abi if squid:tests was absent.
    if test_cases.is_empty()
        && let Some(abi) = &guest.abi
    {
        for f in &abi.functions {
            let kind = if f.name.starts_with("trap_") || module.kind == TestModuleKind::Traps {
                Some(TestKind::Trap)
            } else if f.name.starts_with("test_") {
                Some(TestKind::Check)
            } else {
                None
            };
            if let Some(k) = kind {
                test_cases.push(wasm_abi::TestMetadata {
                    kind: k,
                    export_name: f.name.clone(),
                    display_name: f.name.clone(),
                    filename: display_path.clone(),
                    line: 0,
                });
            }
        }
    }

    let Some(abi) = &guest.abi else {
        out.tests_failed = 1;
        out.failed_lines
            .push(format!("FAIL {display_path}: missing squid:abi section"));
        return out;
    };

    if module.explicit && test_cases.is_empty() && filter.is_none() {
        let non_test: Vec<&str> = abi.functions.iter().map(|f| f.name.as_str()).collect();
        if non_test.is_empty() {
            eprintln!(
                "warn {display_path}: 0 tests discovered (use `test \"...\":` or `io test_* (): test.Report`)"
            );
        } else {
            eprintln!(
                "warn {display_path}: 0 tests discovered (found non-test exports: {}; use `test \"...\":` or `io test_* (): test.Report`)",
                non_test.join(", ")
            );
        }
    }

    let selected: Vec<&wasm_abi::TestMetadata> = test_cases
        .iter()
        .filter(|case| {
            filter.is_none_or(|f| {
                display_path.contains(f)
                    || case.display_name.contains(f)
                    || case.export_name.contains(f)
            })
        })
        .collect();

    let source = fs::read_to_string(&module.path).unwrap_or_default();
    let source = source.as_str();
    let case_threads = case_workers.min(selected.len()).max(1);
    if case_threads == 1 {
        for case in selected {
            if bail && stopped.load(Ordering::Acquire) {
                break;
            }
            let res = run_single_test_case(&guest, abi, &display_path, case, source, deadline);
            let had_failure = res.failed > 0;
            out.push_case(res);
            if bail && had_failure {
                stopped.store(true, Ordering::Release);
                break;
            }
        }
    } else {
        let slots: Vec<Mutex<Option<CaseOutcome>>> =
            (0..selected.len()).map(|_| Mutex::new(None)).collect();
        let next = AtomicUsize::new(0);
        std::thread::scope(|scope| {
            for _ in 0..case_threads {
                scope.spawn(|| {
                    loop {
                        if bail && stopped.load(Ordering::Acquire) {
                            break;
                        }
                        let idx = next.fetch_add(1, Ordering::Relaxed);
                        if idx >= selected.len() {
                            break;
                        }
                        let res = run_single_test_case(
                            &guest,
                            abi,
                            &display_path,
                            selected[idx],
                            source,
                            deadline,
                        );
                        if bail && res.failed > 0 {
                            stopped.store(true, Ordering::Release);
                        }
                        if let Ok(mut slot) = slots[idx].lock() {
                            *slot = Some(res);
                        }
                    }
                });
            }
        });
        for slot in slots {
            if let Ok(mut guard) = slot.lock()
                && let Some(res) = guard.take()
            {
                out.push_case(res);
            }
        }
    }
    out
}

fn cmd_test(tc: &Toolchain, args: &[String]) -> i32 {
    let mut paths: Vec<String> = Vec::new();
    let mut compiler_opts: Vec<String> = Vec::new();
    let mut filter: Option<String> = None;
    let mut bail = false;
    let mut json = false;
    let mut profile: Option<String> = None;
    let mut fuel: Option<u64> = None;
    let mut jobs: Option<usize> = None;
    let mut deadline = None;

    let mut i = 0usize;
    while i < args.len() {
        let arg = args[i].as_str();
        if arg == "--" {
            paths.extend(args[i + 1..].iter().cloned());
            break;
        }
        match arg {
            "-h" | "--help" => {
                println!(
                    "Usage: squid test [PATHS...] [--filter TEXT] [--jobs N] [--bail] [--json] [project options]"
                );
                return 0;
            }
            "--bail" => {
                bail = true;
                i += 1;
            }
            "--json" => {
                json = true;
                i += 1;
            }
            "--release" => {
                // Always compiles with bundled optimized squidc; accepted for CLI compatibility.
                i += 1;
            }
            "--filter" => {
                let Some(val) = args.get(i + 1) else {
                    eprintln!("Missing value for --filter");
                    return 2;
                };
                filter = Some(val.clone());
                i += 2;
            }
            "--profile" => {
                let Some(val) = args.get(i + 1) else {
                    eprintln!("Missing value for --profile");
                    return 2;
                };
                profile = Some(val.clone());
                i += 2;
            }
            "--fuel" => {
                let Some(val) = args.get(i + 1) else {
                    eprintln!("Missing value for --fuel");
                    return 2;
                };
                match val.parse::<u64>() {
                    Ok(n) => fuel = Some(n),
                    Err(_) => {
                        eprintln!("Invalid --fuel value: {val}");
                        return 2;
                    }
                }
                i += 2;
            }
            "--jobs" | "-j" => {
                let Some(val) = args.get(i + 1) else {
                    eprintln!("Missing value for {arg}");
                    return 2;
                };
                match val.parse::<usize>() {
                    Ok(n) if n >= 1 => jobs = Some(n),
                    _ => {
                        eprintln!("Invalid {arg} value (must be a positive integer): {val}");
                        return 2;
                    }
                }
                i += 2;
            }
            "--deadline" => {
                let Some(val) = args.get(i + 1) else {
                    eprintln!("Missing value for {arg}");
                    return 2;
                };
                match val
                    .parse::<f64>()
                    .ok()
                    .and_then(|secs| Duration::try_from_secs_f64(secs).ok())
                    .filter(|duration| !duration.is_zero())
                {
                    Some(duration) => deadline = Some(duration),
                    None => {
                        eprintln!("Invalid --deadline value (must be positive seconds): {val}");
                        return 2;
                    }
                }
                i += 2;
            }
            _ if is_compiler_flag_without_value(arg) || matches!(arg, "--runtime-index-checks" | "--single-shot") => {
                compiler_opts.push(arg.to_string());
                i += 1;
            }
            _ if is_compiler_flag_with_value(arg) => {
                let Some(val) = args.get(i + 1) else {
                    eprintln!("Missing value for {arg}");
                    return 2;
                };
                compiler_opts.push(arg.to_string());
                compiler_opts.push(val.clone());
                i += 2;
            }
            _ if arg.starts_with('-') => {
                eprintln!("Unknown option for `squid test`: {arg}");
                return 2;
            }
            _ => {
                paths.push(arg.to_string());
                i += 1;
            }
        }
    }

    let modules = match discover_tests(&paths, filter.as_deref()) {
        Ok(m) => m,
        Err(e) => {
            eprintln!("{e}");
            return 1;
        }
    };
    let cfg = match build_wtime_config(profile.as_deref(), fuel) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("{e}");
            return 2;
        }
    };

    let jobs = jobs.unwrap_or_else(default_test_jobs);
    let module_workers = jobs.min(modules.len()).max(1);
    let case_workers = (jobs / module_workers).max(1);

    let started = Instant::now();
    let cwd = env::current_dir().unwrap_or_else(|_| PathBuf::from("."));
    let stopped = AtomicBool::new(false);

    let outcomes: Vec<ModuleOutcome> = if module_workers == 1 {
        let mut results = Vec::with_capacity(modules.len());
        for module in &modules {
            if bail && stopped.load(Ordering::Acquire) {
                break;
            }
            let outcome = run_test_module(
                tc,
                module,
                &cwd,
                &compiler_opts,
                filter.as_deref(),
                &cfg,
                bail,
                &stopped,
                case_workers,
                deadline,
            );
            if bail && outcome.tests_failed > 0 {
                stopped.store(true, Ordering::Release);
            }
            results.push(outcome);
        }
        results
    } else {
        let slots: Vec<Mutex<Option<ModuleOutcome>>> =
            (0..modules.len()).map(|_| Mutex::new(None)).collect();
        let next = AtomicUsize::new(0);
        std::thread::scope(|scope| {
            for _ in 0..module_workers {
                scope.spawn(|| {
                    loop {
                        if bail && stopped.load(Ordering::Acquire) {
                            break;
                        }
                        let idx = next.fetch_add(1, Ordering::Relaxed);
                        if idx >= modules.len() {
                            break;
                        }
                        let outcome = run_test_module(
                            tc,
                            &modules[idx],
                            &cwd,
                            &compiler_opts,
                            filter.as_deref(),
                            &cfg,
                            bail,
                            &stopped,
                            case_workers,
                            deadline,
                        );
                        if bail && outcome.tests_failed > 0 {
                            stopped.store(true, Ordering::Release);
                        }
                        if let Ok(mut slot) = slots[idx].lock() {
                            *slot = Some(outcome);
                        }
                    }
                });
            }
        });
        slots
            .into_iter()
            .filter_map(|slot| slot.into_inner().ok().flatten())
            .collect()
    };

    let mut modules_passed = 0;
    let mut modules_failed = 0;
    let mut tests_passed = 0u64;
    let mut tests_failed = 0u64;
    let mut assertions_passed = 0u64;
    let mut assertions_failed = 0u64;
    let mut failed_lines: Vec<String> = Vec::new();
    for outcome in outcomes {
        if outcome.tests_failed > 0 {
            modules_failed += 1;
        } else if outcome.tests_passed > 0 {
            modules_passed += 1;
        }
        tests_passed += outcome.tests_passed;
        tests_failed += outcome.tests_failed;
        assertions_passed += outcome.assertions_passed;
        assertions_failed += outcome.assertions_failed;
        if !json {
            for line in outcome.ok_lines {
                println!("{line}");
            }
        }
        failed_lines.extend(outcome.failed_lines);
    }

    let elapsed_ms = started.elapsed().as_secs_f64() * 1000.0;
    if tests_passed == 0 && tests_failed == 0 {
        let message = if filter.is_some() {
            "No tests matched filter"
        } else {
            "No test modules found"
        };
        failed_lines.push(message.into());
    }
    let success = tests_failed == 0 && failed_lines.is_empty();
    if json {
        let failures_json: Vec<String> = failed_lines.iter().map(|s| json_escape(s)).collect();
        println!(
            "{{\"success\":{success},\"modulesPassed\":{modules_passed},\"modulesFailed\":{modules_failed},\"testsPassed\":{tests_passed},\"testsFailed\":{tests_failed},\"assertionsPassed\":{assertions_passed},\"assertionsFailed\":{assertions_failed},\"jobs\":{jobs},\"elapsedMs\":{elapsed_ms:.1},\"failures\":[{}]}}",
            failures_json.join(",")
        );
    } else {
        if !failed_lines.is_empty() {
            println!();
            for line in &failed_lines {
                eprintln!("{line}");
            }
        }
        println!(
            "\n{} | {modules_passed} modules passed, {modules_failed} failed | {} tests passed, {} failed | {} assertions passed, {} failed | {:.1} ms ({jobs} jobs, wtime {WTIME_VERSION})",
            if success { "PASS" } else { "FAIL" },
            tests_passed,
            tests_failed,
            assertions_passed,
            assertions_failed,
            elapsed_ms
        );
    }
    if success { 0 } else { 1 }
}

fn cmd_exports(args: &[String]) -> i32 {
    let Some(path) = args.first() else {
        eprintln!("Usage: squid exports <MODULE.wasm>");
        return 2;
    };
    let bytes = match fs::read(path) {
        Ok(b) => b,
        Err(e) => {
            eprintln!("Failed to read {path}: {e}");
            return 1;
        }
    };
    let guest = match WtimeGuest::compile(&bytes, Config::default()) {
        Ok(g) => g,
        Err(e) => {
            eprintln!("{e}");
            return 1;
        }
    };
    match &guest.abi {
        Some(abi) => {
            println!("squid:abi v{}", abi.version);
            for f in &abi.functions {
                println!("  func {} ({}) -> {}", f.name, f.parameter, f.result);
            }
            for c in &abi.constants {
                println!("  const {}: {}", c.name, c.ty);
            }
            0
        }
        None => {
            eprintln!("No squid:abi custom section in {path}");
            1
        }
    }
}

fn cmd_validate(args: &[String]) -> i32 {
    let Some(path) = args.first() else {
        eprintln!("Usage: squid validate <MODULE.wasm>");
        return 2;
    };
    let bytes = match fs::read(path) {
        Ok(b) => b,
        Err(e) => {
            eprintln!("Failed to read {path}: {e}");
            return 1;
        }
    };
    match WtimeGuest::compile(&bytes, Config::default()) {
        Ok(guest) => {
            let abi_note = guest
                .abi
                .map(|a| format!(" (squid:abi v{}, {} exports)", a.version, a.functions.len() + a.constants.len()))
                .unwrap_or_default();
            println!("{path}: valid{abi_note}");
            0
        }
        Err(e) => {
            eprintln!("{e}");
            2
        }
    }
}

fn cmd_aot(tc: &Toolchain, args: &[String]) -> i32 {
    let Some(aot_bin) = &tc.wtime_aot else {
        eprintln!("wtime-aot binary not found alongside squid");
        return 1;
    };
    match Command::new(aot_bin).args(args).status() {
        Ok(status) => status.code().unwrap_or(1),
        Err(e) => {
            eprintln!("Failed to launch wtime-aot: {e}");
            1
        }
    }
}

fn run_main() -> i32 {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.is_empty() || matches!(args[0].as_str(), "-h" | "--help" | "help") {
        println!("{USAGE}");
        return 0;
    }
    if matches!(args[0].as_str(), "-V" | "--version" | "version") {
        println!("squid {VERSION} (wtime {WTIME_VERSION})");
        return 0;
    }

    let command = args[0].as_str();
    let rest = &args[1..];

    if command == "exports" {
        return cmd_exports(rest);
    }
    if command == "validate" {
        return cmd_validate(rest);
    }
    if command == "lint" {
        return lint::cmd_lint(rest);
    }

    let tc = match resolve_toolchain() {
        Ok(t) => t,
        Err(e) => {
            eprintln!("squid: {e}");
            return 1;
        }
    };

    match command {
        "guide" => docs_cmd::run_guide(&tc.root, rest),
        "explain" => docs_cmd::run_explain(&tc.root, rest),
        "check" | "build" | "dependencies" => cmd_check_or_build(&tc, command, rest),
        "run" => cmd_run(&tc, rest),
        "test" => cmd_test(&tc, rest),
        "fmt" => fmt::cmd_fmt(&tc, rest),
        "doc" => doc::cmd_doc(&tc, rest),
        "lsp" => lsp::cmd_lsp(&tc, rest),
        "pkg" => pkg::cmd_pkg(rest),
        "aot" => cmd_aot(&tc, rest),
        other => {
            eprintln!("Unknown command `{other}`\n\n{USAGE}");
            2
        }
    }
}

fn main() -> ExitCode {
    ExitCode::from(run_main().clamp(0, 255) as u8)
}
