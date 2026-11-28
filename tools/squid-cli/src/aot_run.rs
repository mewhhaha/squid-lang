#![forbid(unsafe_code)]

use crate::Toolchain;
use crate::wasm_abi::{GuestValue, ResultType, ScalarType, ValueType};
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

// Embedded C runner for cached `wtime-aot --blot-cdylib` native shared libraries.
// Keeps `squid-cli` 100% `#![forbid(unsafe_code)]` while supporting native AOT execution.
const AOT_RUNNER_C: &str = r##"
#include <dlfcn.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef void *(*fn_new)(void *, const void *, uint64_t, uint8_t *);
typedef void (*fn_drop)(void *);
typedef int32_t (*fn_call_export)(void *, const uint8_t *, size_t, uint64_t, uint64_t *, uint8_t *);
typedef int32_t (*fn_call_finish)(void *, int32_t *, uint8_t *);
typedef void (*fn_mem_data)(void *, uint8_t **, size_t *);
typedef int32_t (*fn_alloc)(void *, uint32_t, uint32_t *, uint8_t *);
typedef int32_t (*fn_trap_msg)(uint8_t, const uint8_t **, size_t *);

static uint64_t f64_to_bits(double v) {
    uint64_t b = 0;
    memcpy(&b, &v, 8);
    return b;
}
static double bits_to_f64(uint64_t b) {
    double v = 0;
    memcpy(&v, &b, 8);
    return v;
}
static float bits_to_f32(uint32_t b) {
    float v = 0;
    memcpy(&v, &b, 4);
    return v;
}

int main(int argc, char **argv) {
    if (argc < 6) {
        fprintf(stderr, "usage: aot_runner <lib.so> <export> <arg_kind> <res_kind> <arg_val>\n");
        return 2;
    }
    const char *lib_path = argv[1];
    const char *exp_name = argv[2];
    const char *arg_kind = argv[3];
    const char *res_kind = argv[4];
    const char *arg_val = argv[5];

    void *dl = dlopen(lib_path, RTLD_NOW | RTLD_LOCAL);
    if (!dl) {
        fprintf(stderr, "dlopen(%s): %s\n", lib_path, dlerror());
        return 1;
    }
    fn_new inst_new = (fn_new)dlsym(dl, "blot_aot_new");
    fn_drop inst_drop = (fn_drop)dlsym(dl, "blot_aot_drop");
    fn_call_export call_export = (fn_call_export)dlsym(dl, "blot_aot_call_export");
    fn_call_finish call_finish = (fn_call_finish)dlsym(dl, "blot_aot_call_finish_invocation");
    fn_mem_data mem_data = (fn_mem_data)dlsym(dl, "blot_aot_mem_data");
    fn_alloc call_alloc = (fn_alloc)dlsym(dl, "blot_aot_call_allocate");
    fn_trap_msg trap_msg = (fn_trap_msg)dlsym(dl, "blot_aot_trap_message");
    if (!inst_new || !inst_drop || !call_export || !mem_data) {
        fprintf(stderr, "missing blot_aot symbols in %s\n", lib_path);
        dlclose(dl);
        return 1;
    }

    uint8_t trap = 0;
    void *inst = inst_new(NULL, NULL, 0, &trap);
    if (!inst) {
        fprintf(stderr, "blot_aot_new failed (trap=%u)\n", (unsigned)trap);
        dlclose(dl);
        return 1;
    }

    uint64_t arg_bits = 0;
    if (strcmp(arg_kind, "unit") == 0) {
        arg_bits = 0;
    } else if (strcmp(arg_kind, "u64") == 0) {
        arg_bits = strtoull(arg_val, NULL, 10);
    } else if (strcmp(arg_kind, "i64") == 0) {
        arg_bits = (uint64_t)strtoll(arg_val, NULL, 10);
    } else if (strcmp(arg_kind, "f64") == 0) {
        arg_bits = f64_to_bits(strtod(arg_val, NULL));
    } else if (strcmp(arg_kind, "text") == 0) {
        if (!call_alloc) {
            fprintf(stderr, "module has no allocate export for text argument\n");
            inst_drop(inst);
            dlclose(dl);
            return 1;
        }
        size_t slen = strlen(arg_val);
        uint32_t bytes_needed = (uint32_t)(4 + slen * 4);
        uint32_t ptr = 0;
        if (call_alloc(inst, bytes_needed, &ptr, &trap) != 0) {
            fprintf(stderr, "allocate trapped (%u)\n", (unsigned)trap);
            inst_drop(inst);
            dlclose(dl);
            return 1;
        }
        uint8_t *mem = NULL;
        size_t mlen = 0;
        mem_data(inst, &mem, &mlen);
        uint32_t count = (uint32_t)slen;
        memcpy(mem + ptr, &count, 4);
        for (size_t i = 0; i < slen; i++) {
            uint32_t cp = (uint8_t)arg_val[i];
            memcpy(mem + ptr + 4 + i * 4, &cp, 4);
        }
        arg_bits = ptr;
    }

    uint64_t res = 0;
    int32_t rc = call_export(inst, (const uint8_t *)exp_name, strlen(exp_name), arg_bits, &res, &trap);
    if (rc != 0) {
        const uint8_t *msg = NULL;
        size_t mlen = 0;
        if (trap_msg && trap_msg(trap, &msg, &mlen) == 0 && msg && mlen > 0) {
            fprintf(stderr, "trap (%u): %.*s\n", (unsigned)trap, (int)mlen, (const char *)msg);
        } else {
            fprintf(stderr, "trap (%u)\n", (unsigned)trap);
        }
        inst_drop(inst);
        dlclose(dl);
        return 3;
    }

    if (strcmp(res_kind, "unit") == 0) {
        printf("()\n");
    } else if (strcmp(res_kind, "bool") == 0) {
        printf("%s\n", (res & 1) ? "true" : "false");
    } else if (strcmp(res_kind, "u8") == 0) {
        printf("%u\n", (unsigned)(res & 0xffu));
    } else if (strcmp(res_kind, "u32") == 0) {
        printf("%" PRIu32 "\n", (uint32_t)res);
    } else if (strcmp(res_kind, "i32") == 0) {
        printf("%" PRId32 "\n", (int32_t)(uint32_t)res);
    } else if (strcmp(res_kind, "u64") == 0) {
        printf("%" PRIu64 "\n", res);
    } else if (strcmp(res_kind, "i64") == 0) {
        printf("%" PRId64 "\n", (int64_t)res);
    } else if (strcmp(res_kind, "f32") == 0) {
        printf("%.9g\n", (double)bits_to_f32((uint32_t)res));
    } else if (strcmp(res_kind, "f64") == 0) {
        printf("%.17g\n", bits_to_f64(res));
    } else if (strcmp(res_kind, "text") == 0) {
        uint8_t *mem = NULL;
        size_t mlen = 0;
        mem_data(inst, &mem, &mlen);
        uint32_t ptr = (uint32_t)res;
        uint32_t len = 0;
        memcpy(&len, mem + ptr, 4);
        for (uint32_t i = 0; i < len; i++) {
            uint32_t cp = 0;
            memcpy(&cp, mem + ptr + 4 + i * 4, 4);
            if (cp < 0x80) putchar((int)cp);
            else if (cp < 0x800) { putchar((int)(0xc0 | (cp >> 6))); putchar((int)(0x80 | (cp & 0x3f))); }
            else if (cp < 0x10000) { putchar((int)(0xe0 | (cp >> 12))); putchar((int)(0x80 | ((cp >> 6) & 0x3f))); putchar((int)(0x80 | (cp & 0x3f))); }
            else { putchar((int)(0xf0 | (cp >> 18))); putchar((int)(0x80 | ((cp >> 12) & 0x3f))); putchar((int)(0x80 | ((cp >> 6) & 0x3f))); putchar((int)(0x80 | (cp & 0x3f))); }
        }
        putchar('\n');
    } else if (strcmp(res_kind, "u8_arr") == 0) {
        uint8_t *mem = NULL;
        size_t mlen = 0;
        mem_data(inst, &mem, &mlen);
        uint32_t ptr = (uint32_t)res;
        uint32_t len = 0;
        memcpy(&len, mem + ptr, 4);
        printf("#[");
        for (uint32_t i = 0; i < len; i++) {
            if (i > 0) printf(", ");
            printf("%u", (unsigned)mem[ptr + 4 + i]);
        }
        printf("]\n");
    } else if (strcmp(res_kind, "u32_arr") == 0) {
        uint8_t *mem = NULL;
        size_t mlen = 0;
        mem_data(inst, &mem, &mlen);
        uint32_t ptr = (uint32_t)res;
        uint32_t len = 0;
        memcpy(&len, mem + ptr, 4);
        printf("#[");
        for (uint32_t i = 0; i < len; i++) {
            uint32_t v = 0;
            memcpy(&v, mem + ptr + 4 + i * 4, 4);
            if (i > 0) printf(", ");
            printf("%" PRIu32, v);
        }
        printf("]\n");
    } else {
        printf("%" PRIu64 "\n", res);
    }

    if (call_finish) {
        int32_t leaked = 0;
        call_finish(inst, &leaked, &trap);
    }
    inst_drop(inst);
    dlclose(dl);
    return 0;
}
"##;

fn ensure_runner_bin(cache_dir: &Path) -> Result<PathBuf, String> {
    if cfg!(windows) {
        return Err("`squid run --aot` requires POSIX dlopen; use `squid run` or `squid build --aot` on Windows".to_string());
    }
    let runner_bin = cache_dir.join("squid-aot-runner-v1");
    if runner_bin.is_file() {
        return Ok(runner_bin);
    }
    fs::create_dir_all(cache_dir).map_err(|e| format!("Failed to create AOT cache dir: {e}"))?;
    let src_path = cache_dir.join("squid-aot-runner-v1.c");
    fs::write(&src_path, AOT_RUNNER_C).map_err(|e| format!("Failed to write AOT runner source: {e}"))?;
    let cc = ["clang", "cc", "gcc"]
        .iter()
        .copied()
        .find(|c| crate::find_in_path(c).is_some())
        .ok_or_else(|| "No C compiler (clang/cc/gcc) found for `squid run --aot`".to_string())?;
    let mut cmd = Command::new(cc);
    cmd.arg("-O2").arg(&src_path).arg("-o").arg(&runner_bin);
    if cfg!(target_os = "linux") {
        cmd.arg("-ldl");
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

fn encode_arg(val: &GuestValue) -> Result<(&'static str, String), String> {
    match val {
        GuestValue::Unit => Ok(("unit", "0".to_string())),
        GuestValue::Bool(b) => Ok(("u64", if *b { "1" } else { "0" }.to_string())),
        GuestValue::U8(v) => Ok(("u64", v.to_string())),
        GuestValue::U32(v) => Ok(("u64", v.to_string())),
        GuestValue::I32(v) => Ok(("u64", (*v as u32).to_string())),
        GuestValue::U64(v) => Ok(("u64", v.to_string())),
        GuestValue::I64(v) => Ok(("i64", v.to_string())),
        GuestValue::F32(v) => Ok(("u64", v.to_bits().to_string())),
        GuestValue::F64(v) => Ok(("f64", format!("{v}"))),
        _ => Err("`squid run --aot` currently supports scalar parameters; omit --aot for array parameters".to_string()),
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
        ResultType::Value(ValueType::Array(crate::wasm_abi::ArrayType::U8)) => Ok("u8_arr"),
        ResultType::Value(ValueType::Array(crate::wasm_abi::ArrayType::U32)) => Ok("u32_arr"),
        _ => Err(format!("`squid run --aot` does not yet format result type `{res}`; omit --aot")),
    }
}

pub fn run_aot_cached(
    tc: &Toolchain,
    wasm_bytes: &[u8],
    export_name: &str,
    arg: &GuestValue,
    result_ty: &ResultType,
) -> Result<i32, String> {
    let aot_bin = tc
        .wtime_aot
        .as_deref()
        .ok_or_else(|| "wtime-aot binary not found alongside squid".to_string())?;
    let (arg_kind, arg_str) = encode_arg(arg)?;
    let res_kind = encode_result_kind(result_ty)?;

    let cache_dir = env::temp_dir().join("squid-aot-cache");
    let runner_bin = ensure_runner_bin(&cache_dir)?;

    let tmp_wasm = crate::make_temp_wasm("aot-run");
    fs::write(&tmp_wasm, wasm_bytes).map_err(|e| format!("Failed to write temp wasm: {e}"))?;

    let mut aot_cmd = Command::new(aot_bin);
    aot_cmd
        .arg("build")
        .arg(&tmp_wasm)
        .arg("--cache")
        .arg(&cache_dir)
        .arg("--blot-cdylib");
    if cfg!(target_arch = "x86_64") {
        aot_cmd.args(["--backend", "x64", "--guard-pages"]);
    } else if cfg!(target_arch = "aarch64") {
        aot_cmd.args(["--backend", "aarch64", "--guard-pages"]);
    }
    let aot_out = aot_cmd.output();
    let _ = fs::remove_file(&tmp_wasm);
    let aot_out = aot_out.map_err(|e| format!("Failed to run wtime-aot: {e}"))?;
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
    if lib_path.is_empty() || !Path::new(&lib_path).is_file() {
        return Err(format!("wtime-aot did not produce a shared library path: {lib_path:?}"));
    }

    let status = Command::new(&runner_bin)
        .arg(&lib_path)
        .arg(export_name)
        .arg(arg_kind)
        .arg(res_kind)
        .arg(&arg_str)
        .status()
        .map_err(|e| format!("Failed to execute AOT runner: {e}"))?;
    Ok(status.code().unwrap_or(1))
}
