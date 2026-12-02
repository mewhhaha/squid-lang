#![cfg(unix)]

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::process::Command;

#[test]
fn json_build_wraps_the_actual_artifact_and_preserves_compiler_reports() {
    // A standalone Unit -> U32 Squid module. The compiler stub additionally emits
    // JSON lines so this exercises diagnostics as well as a normal build record.
    let raw = b"\0asm\x01\0\0\0\x01\x06\x01\x60\x01\x7f\x01\x7f\x03\x02\x01\0\x07\x09\x01\x05solve\0\0\x0a\x06\x01\x04\0\x41\x2a\x0b\x00\x15\x09squid:abi\x08\x01\x05solve\0\x01\0";
    let tmp = std::env::temp_dir().join(format!("squid-wasi-cli-test-{}", std::process::id()));
    fs::create_dir(&tmp).unwrap();
    let compiler = tmp.join("squidc");
    fs::create_dir(tmp.join("std")).unwrap();
    fs::write(tmp.join("std/prelude.sq"), "").unwrap();
    fs::write(tmp.join("input.wasm"), raw).unwrap();
    fs::write(
        &compiler,
        r#"#!/bin/sh
if [ "$2" = broken.sq ]; then
    echo '{"kind":"diagnostic","success":false}'
    echo 'compiler failure' >&2
    exit 1
fi
/bin/cp input.wasm "$3"
echo '{"kind":"diagnostic","message":"example"}'
echo '{"kind":"compilation","success":true}'
"#,
    )
    .unwrap();
    fs::set_permissions(&compiler, fs::Permissions::from_mode(0o755)).unwrap();
    let run = |entry: &str, flags: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_squid"))
            .current_dir(&tmp)
            .env("SQUID_HOME", &tmp)
            .env("SQUIDC_BIN", &compiler)
            .env("PATH", &tmp)
            .args(["build", entry, "result.wasm", "--json"])
            .args(flags)
            .output()
            .unwrap()
    };
    let compiler_json = r#"{"kind":"compilation","success":true}"#;
    let diagnostic = r#"{"kind":"diagnostic","message":"example"}"#;
    let plain = run("solve.sq", &[]);
    assert!(plain.status.success());
    assert_eq!(
        String::from_utf8(plain.stdout).unwrap(),
        format!("{diagnostic}\n{compiler_json}\n")
    );
    assert_eq!(fs::read(tmp.join("result.wasm")).unwrap(), raw);

    let wrapped = run("solve.sq", &["--wasi"]);
    assert!(
        wrapped.status.success(),
        "{}",
        String::from_utf8_lossy(&wrapped.stderr)
    );
    let bytes = fs::read(tmp.join("result.wasm")).unwrap();
    let engine = wtime_runtime::Engine::new(wtime_runtime::Config::default()).unwrap();
    let module = engine.compile(&bytes).unwrap();
    assert!(
        module
            .function_imports()
            .iter()
            .any(|(_, name, _, _)| *name == "fd_write")
    );
    let report = format!(
        r#"{{"success":true,"compiler":[{diagnostic},{compiler_json}],"wasi":true,"export":"solve","bytes":{},"wasm_opt":{{"status":"not_found"}}}}"#,
        bytes.len()
    );
    assert_eq!(String::from_utf8(wrapped.stdout).unwrap().trim(), report);
    assert!(String::from_utf8_lossy(&wrapped.stderr).contains("wasm-opt not found"));
    let invalid_export = run("solve.sq", &["--wasi", "--export", "missing"]);
    assert_eq!(invalid_export.status.code(), Some(1));
    assert!(
        String::from_utf8_lossy(&invalid_export.stdout).contains(r#""success":false,"wasi":true"#)
    );
    assert_eq!(fs::read(tmp.join("result.wasm")).unwrap(), bytes);

    let opt = tmp.join("wasm-opt");
    fs::write(&opt, "#!/bin/sh\necho 'test error' >&2\nexit 9\n").unwrap();
    fs::set_permissions(&opt, fs::Permissions::from_mode(0o755)).unwrap();
    let fallback = run("solve.sq", &["--wasi"]);
    assert!(fallback.status.success());
    assert!(String::from_utf8_lossy(&fallback.stdout).contains(r#""status":"failed""#));
    assert!(String::from_utf8_lossy(&fallback.stderr).contains("test error"));
    assert_eq!(fs::read(tmp.join("result.wasm")).unwrap(), bytes);
    let failed = run("broken.sq", &["--wasi"]);
    assert_eq!(failed.status.code(), Some(1));
    assert_eq!(
        failed.stdout,
        b"{\"kind\":\"diagnostic\",\"success\":false}\n"
    );
    assert_eq!(failed.stderr, b"compiler failure\n");
    fs::remove_dir_all(tmp).unwrap();
}
