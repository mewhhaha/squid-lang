#![forbid(unsafe_code)]

use crate::Toolchain;
use crate::wasm_abi::{ArrayType, GuestValue, ParamType, ResultType, ScalarType, ValueType};
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

// Embedded C runner for cached `wtime-aot --cdylib` native shared libraries.
// Keeps `squid-cli` 100% `#![forbid(unsafe_code)]` while supporting native AOT execution
// including zero-copy `squid:host_ro` memory binding (`wtime_aot_bind_ro_memory`).
const AOT_RUNNER_C: &str = include_str!("../native/aot_runner.c");

fn ensure_runner_bin(cache_dir: &Path) -> Result<PathBuf, String> {
    if cfg!(windows) {
        return Err("`squid run --aot` requires POSIX dlopen; use `squid run` or `squid build --aot` on Windows".to_string());
    }
    let runner_bin = cache_dir.join("squid-aot-runner-v4");
    if runner_bin.is_file() {
        return Ok(runner_bin);
    }
    fs::create_dir_all(cache_dir).map_err(|e| format!("Failed to create AOT cache dir: {e}"))?;
    let src_path = cache_dir.join("squid-aot-runner-v4.c");
    fs::write(&src_path, AOT_RUNNER_C).map_err(|e| format!("Failed to write AOT runner source: {e}"))?;
    let cc = ["clang", "cc", "gcc"]
        .iter()
        .copied()
        .find(|c| crate::find_in_path(c).is_some())
        .ok_or_else(|| "No C compiler (clang/cc/gcc) found for `squid run --aot`".to_string())?;
    let mut cmd = Command::new(cc);
    cmd.arg("-O2").arg(&src_path).arg("-o").arg(&runner_bin);
    if cfg!(target_os = "linux") {
        cmd.args(["-ldl", "-lpthread"]);
    } else {
        cmd.arg("-lpthread");
    }
    let out = cmd
        .output()
        .map_err(|e| format!("Failed to compile AOT runner with {cc}: {e}"))?;
    if !out.status.success() {
        return Err(format!(
            "Failed to compile AOT runner: {}",
            String::from_utf8_lossy(&out.stderr)
        ));
    }
    Ok(runner_bin)
}

fn bytes_to_hex(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0xf) as usize] as char);
    }
    out
}

fn encode_array_payload(val: &GuestValue) -> Option<(usize, Vec<u8>)> {
    match val {
        GuestValue::ArrayU8(xs) => Some((xs.len(), xs.clone())),
        GuestValue::ArrayU32(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 4);
            for &x in xs { buf.extend_from_slice(&x.to_le_bytes()); }
            Some((xs.len(), buf))
        }
        GuestValue::ArrayI32(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 4);
            for &x in xs { buf.extend_from_slice(&x.to_le_bytes()); }
            Some((xs.len(), buf))
        }
        GuestValue::ArrayU64(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 8);
            for &x in xs { buf.extend_from_slice(&x.to_le_bytes()); }
            Some((xs.len(), buf))
        }
        GuestValue::ArrayI64(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 8);
            for &x in xs { buf.extend_from_slice(&x.to_le_bytes()); }
            Some((xs.len(), buf))
        }
        GuestValue::ArrayF32(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 4);
            for &x in xs { buf.extend_from_slice(&x.to_bits().to_le_bytes()); }
            Some((xs.len(), buf))
        }
        GuestValue::ArrayF64(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 8);
            for &x in xs { buf.extend_from_slice(&x.to_bits().to_le_bytes()); }
            Some((xs.len(), buf))
        }
        _ => None,
    }
}

fn encode_arg(param_ty: &ParamType, val: &GuestValue) -> Result<(&'static str, String, Option<String>), String> {
    if matches!(param_ty, ParamType::Value(ValueType::View(_))) {
        let (count, bytes) = encode_array_payload(val)
            .ok_or_else(|| "expected array/view value for &[T] parameter".to_string())?;
        return Ok(("view_hex", bytes_to_hex(&bytes), Some(count.to_string())));
    }
    if matches!(param_ty, ParamType::Value(ValueType::Array(_))) {
        let (count, bytes) = encode_array_payload(val)
            .ok_or_else(|| "expected array value for #[T] parameter".to_string())?;
        return Ok(("arr_hex", bytes_to_hex(&bytes), Some(count.to_string())));
    }
    match val {
        GuestValue::Unit => Ok(("unit", "0".to_string(), None)),
        GuestValue::Bool(b) => Ok(("u64", if *b { "1" } else { "0" }.to_string(), None)),
        GuestValue::U8(v) => Ok(("u64", v.to_string(), None)),
        GuestValue::U32(v) => Ok(("u64", v.to_string(), None)),
        GuestValue::I32(v) => Ok(("u64", (*v as u32).to_string(), None)),
        GuestValue::U64(v) => Ok(("u64", v.to_string(), None)),
        GuestValue::I64(v) => Ok(("i64", v.to_string(), None)),
        GuestValue::F32(v) => Ok(("u64", v.to_bits().to_string(), None)),
        GuestValue::F64(v) => Ok(("f64", format!("{v}"), None)),
        _ => Err("`squid run --aot` does not support this parameter type".to_string()),
    }
}

fn encode_result_kind(res: &ResultType) -> Result<&'static str, String> {
    match res {
        ResultType::Value(ValueType::Scalar(ScalarType::Unit)) => Ok("unit"),
        ResultType::Value(ValueType::Scalar(ScalarType::Bool)) => Ok("bool"),
        ResultType::Value(ValueType::Scalar(ScalarType::U8)) => Ok("u8"),
        ResultType::Value(ValueType::Scalar(ScalarType::U32)) => Ok("u32"),
        ResultType::Value(ValueType::Scalar(ScalarType::I32)) => Ok("i32"),
        ResultType::Value(ValueType::Scalar(ScalarType::U64)) => Ok("u64"),
        ResultType::Value(ValueType::Scalar(ScalarType::I64)) => Ok("i64"),
        ResultType::Value(ValueType::Scalar(ScalarType::F32)) => Ok("f32"),
        ResultType::Value(ValueType::Scalar(ScalarType::F64)) => Ok("f64"),
        ResultType::Value(ValueType::Array(ArrayType::U8)) => Ok("u8_arr"),
        ResultType::Value(ValueType::Array(ArrayType::U32)) => Ok("u32_arr"),
        _ => Err(format!("`squid run --aot` does not yet format result type `{res}`; omit --aot")),
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AotOptTier {
    Fast,
    Peak,
}

impl AotOptTier {
    pub fn parse(raw: &str) -> Result<Self, String> {
        match raw {
            "fast" => Ok(Self::Fast),
            "peak" => Ok(Self::Peak),
            other => Err(format!(
                "Invalid --opt tier `{other}` (expected `fast` or `peak`)"
            )),
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct AotBuildOptions {
    pub opt: Option<AotOptTier>,
    pub backend: Option<String>,
    pub guard_pages: bool,
    pub pgo_gen: Option<String>,
    pub pgo_use: Option<String>,
    pub target_cpu: Option<String>,
    pub c_opt: Option<String>,
}

impl AotBuildOptions {
    pub fn effective_backend(&self) -> String {
        if let Some(ref b) = self.backend {
            return b.clone();
        }
        if self.opt == Some(AotOptTier::Peak) {
            return "c".to_string();
        }
        if cfg!(target_arch = "x86_64") {
            "x64".to_string()
        } else if cfg!(target_arch = "aarch64") {
            "aarch64".to_string()
        } else {
            "c".to_string()
        }
    }

    pub fn tier_label(&self) -> &'static str {
        if self.effective_backend() == "c" {
            "peak/c"
        } else {
            "fast"
        }
    }
}

pub fn resolve_wtime_aot_build_args(opts: &AotBuildOptions) -> Result<Vec<String>, String> {
    let backend = opts.effective_backend();
    if opts.pgo_gen.is_some() && opts.pgo_use.is_some() {
        return Err("--pgo-gen and --pgo-use cannot be combined".to_string());
    }
    if backend == "c" && (opts.pgo_gen.is_some() || opts.pgo_use.is_some()) {
        return Err(
            "--pgo-gen/--pgo-use require --opt=fast (x64/aarch64) and cannot be combined with --opt=peak (--backend c)"
                .to_string(),
        );
    }
    if opts.c_opt.is_some() && backend != "c" {
        return Err("--c-opt requires --opt=peak or --backend c".to_string());
    }
    let mut args = vec![
        "--cdylib".to_string(),
        "--backend".to_string(),
        backend.clone(),
    ];
    if matches!(backend.as_str(), "x64" | "aarch64") || opts.guard_pages {
        args.push("--guard-pages".to_string());
    }
    if backend == "c" {
        args.push("--c-opt".to_string());
        args.push(opts.c_opt.clone().unwrap_or_else(|| "O2".to_string()));
    }
    if let Some(ref cpu) = opts.target_cpu {
        args.push("--target-cpu".to_string());
        args.push(cpu.clone());
    }
    if let Some(ref pg) = opts.pgo_gen {
        args.push("--pgo-gen".to_string());
        args.push(pg.clone());
    }
    if let Some(ref pu) = opts.pgo_use {
        args.push("--pgo-use".to_string());
        args.push(pu.clone());
    }
    Ok(args)
}

pub fn build_aot_cdylib(
    tc: &Toolchain,
    wasm_path: &Path,
    opts: &AotBuildOptions,
) -> Result<PathBuf, String> {
    let aot_bin = tc
        .wtime_aot
        .as_deref()
        .ok_or_else(|| "wtime-aot binary not found alongside squid".to_string())?;
    let aot_args = resolve_wtime_aot_build_args(opts)?;
    let cache_dir = env::temp_dir().join("squid-aot-cache");
    fs::create_dir_all(&cache_dir).map_err(|e| format!("Failed to create AOT cache dir: {e}"))?;

    let mut aot_cmd = Command::new(aot_bin);
    aot_cmd
        .arg("build")
        .arg(wasm_path)
        .arg("--cache")
        .arg(&cache_dir)
        .args(&aot_args);
    let aot_out = aot_cmd
        .output()
        .map_err(|e| format!("Failed to run wtime-aot: {e}"))?;
    if !aot_out.status.success() {
        return Err(format!(
            "wtime-aot failed: {}",
            String::from_utf8_lossy(&aot_out.stderr).trim()
        ));
    }
    let lib_path = String::from_utf8_lossy(&aot_out.stdout)
        .lines()
        .last()
        .unwrap_or("")
        .trim()
        .to_string();
    let path = PathBuf::from(&lib_path);
    if lib_path.is_empty() || !path.is_file() {
        return Err(format!(
            "wtime-aot did not produce a shared library path: {lib_path:?}"
        ));
    }
    Ok(path)
}

pub fn run_aot_cached(
    tc: &Toolchain,
    wasm_bytes: &[u8],
    export_name: &str,
    param_ty: &ParamType,
    arg: &GuestValue,
    result_ty: &ResultType,
    opts: &AotBuildOptions,
) -> Result<i32, String> {
    let (arg_kind, arg_str, extra_arg) = encode_arg(param_ty, arg)?;
    let res_kind = encode_result_kind(result_ty)?;

    let cache_dir = env::temp_dir().join("squid-aot-cache");
    let runner_bin = ensure_runner_bin(&cache_dir)?;

    let tmp_wasm = crate::make_temp_wasm("aot-run");
    fs::write(&tmp_wasm, wasm_bytes).map_err(|e| format!("Failed to write temp wasm: {e}"))?;
    let build_res = build_aot_cdylib(tc, &tmp_wasm, opts);
    let _ = fs::remove_file(&tmp_wasm);
    let lib_path = build_res?;

    let mut run_cmd = Command::new(&runner_bin);
    run_cmd
        .arg(&lib_path)
        .arg(export_name)
        .arg(arg_kind)
        .arg(res_kind)
        .arg(&arg_str);
    if let Some(extra) = extra_arg {
        run_cmd.arg(extra);
    }
    let status = run_cmd
        .status()
        .map_err(|e| format!("Failed to execute AOT runner: {e}"))?;
    Ok(status.code().unwrap_or(1))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_opt_tiers() {
        assert_eq!(AotOptTier::parse("fast").unwrap(), AotOptTier::Fast);
        assert_eq!(AotOptTier::parse("peak").unwrap(), AotOptTier::Peak);
        assert!(AotOptTier::parse("ultra").is_err());
    }

    #[test]
    fn resolve_peak_args_uses_c_backend_with_o2() {
        let opts = AotBuildOptions {
            opt: Some(AotOptTier::Peak),
            target_cpu: Some("native".to_string()),
            ..Default::default()
        };
        let args = resolve_wtime_aot_build_args(&opts).unwrap();
        assert_eq!(
            args,
            vec![
                "--cdylib",
                "--backend",
                "c",
                "--c-opt",
                "O2",
                "--target-cpu",
                "native",
            ]
        );
    }

    #[test]
    fn resolve_peak_args_allows_guard_pages() {
        let opts = AotBuildOptions {
            opt: Some(AotOptTier::Peak),
            guard_pages: true,
            c_opt: Some("O3".to_string()),
            ..Default::default()
        };
        let args = resolve_wtime_aot_build_args(&opts).unwrap();
        assert_eq!(
            args,
            vec!["--cdylib", "--backend", "c", "--guard-pages", "--c-opt", "O3"]
        );
    }

    #[test]
    fn resolve_fast_args_uses_native_backend_with_guard_pages_and_pgo() {
        let opts = AotBuildOptions {
            opt: Some(AotOptTier::Fast),
            pgo_use: Some("/tmp/prof.wtpgo".to_string()),
            ..Default::default()
        };
        let args = resolve_wtime_aot_build_args(&opts).unwrap();
        assert!(args.contains(&"--cdylib".to_string()));
        assert!(args.contains(&"--guard-pages".to_string()));
        assert!(args.contains(&"--pgo-use".to_string()));
        assert!(args.contains(&"/tmp/prof.wtpgo".to_string()));
    }

    #[test]
    fn resolve_rejects_incompatible_flags() {
        let peak_pgo = AotBuildOptions {
            opt: Some(AotOptTier::Peak),
            pgo_gen: Some("/tmp/a.wtpgo".to_string()),
            ..Default::default()
        };
        assert!(resolve_wtime_aot_build_args(&peak_pgo).is_err());

        let fast_copt = AotBuildOptions {
            opt: Some(AotOptTier::Fast),
            c_opt: Some("O2".to_string()),
            ..Default::default()
        };
        assert!(resolve_wtime_aot_build_args(&fast_copt).is_err());

        let both_pgo = AotBuildOptions {
            opt: Some(AotOptTier::Fast),
            pgo_gen: Some("/tmp/a.wtpgo".to_string()),
            pgo_use: Some("/tmp/b.wtpgo".to_string()),
            ..Default::default()
        };
        assert!(resolve_wtime_aot_build_args(&both_pgo).is_err());
    }
}
