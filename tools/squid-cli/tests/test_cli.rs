#![cfg(unix)]

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::process::Command;

#[test]
fn test_runner_executes_modules_in_parallel_with_deterministic_order_and_validates_flags() {
    // Minimal Unit -> Unit Squid ABI 8 module exporting `test_ok`:
    // type (i32) -> (i32), body returns i32.const 0, squid:abi v8 fn "test_ok": Unit -> Unit.
    let raw = b"\0asm\x01\0\0\0\x01\x06\x01\x60\x01\x7f\x01\x7f\x03\x02\x01\0\x07\x0b\x01\x07test_ok\0\0\x0a\x06\x01\x04\0\x41\x00\x0b\x00\x17\x09squid:abi\x08\x01\x07test_ok\0\0\0";

    let tmp = std::env::temp_dir().join(format!(
        "squid-test-cli-par-{}",
        std::process::id()
    ));
    let _ = fs::remove_dir_all(&tmp);
    fs::create_dir_all(tmp.join("std")).unwrap();
    fs::create_dir_all(tmp.join("tests")).unwrap();
    fs::write(tmp.join("std/prelude.sq"), "").unwrap();
    fs::write(tmp.join("ok.wasm"), raw).unwrap();

    for name in ["a.sq", "b.sq", "c.sq", "d.sq"] {
        fs::write(
            tmp.join("tests").join(name),
            "io test_ok (): Unit => return ()\n",
        )
        .unwrap();
    }

    // Stub compiler that records overlapping executions via lock-free marker files
    // and copies `ok.wasm` to the requested output path.
    let compiler = tmp.join("squidc");
    fs::write(
        &compiler,
        r#"#!/bin/sh
out="$3"
entry="$2"
base="$(basename "$entry" .sq)"
mkdir -p active
touch "active/$base"
sleep 0.08
count="$(ls -1 active | wc -l | tr -d ' ')"
echo "$count" >> overlap.log
rm -f "active/$base"
/bin/cp ok.wasm "$out"
echo '{"kind":"compilation","success":true}'
"#,
    )
    .unwrap();
    fs::set_permissions(&compiler, fs::Permissions::from_mode(0o755)).unwrap();

    // 1. Invalid --jobs / --deadline values fail with exit code 2.
    for bad in [
        &["test", "--jobs", "0"][..],
        &["test", "--jobs", "abc"][..],
        &["test", "--deadline", "-1"][..],
        &["test", "--deadline", "NaN"][..],
    ] {
        let res = Command::new(env!("CARGO_BIN_EXE_squid"))
            .current_dir(&tmp)
            .env("SQUID_HOME", &tmp)
            .env("SQUIDC_BIN", &compiler)
            .args(bad)
            .output()
            .unwrap();
        assert_eq!(res.status.code(), Some(2), "expected exit 2 for {bad:?}");
    }

    // 2. Parallel run with --jobs 4 overlaps compilations and prints in sorted discovery order.
    let par = Command::new(env!("CARGO_BIN_EXE_squid"))
        .current_dir(&tmp)
        .env("SQUID_HOME", &tmp)
        .env("SQUIDC_BIN", &compiler)
        .args(["test", "tests", "--jobs", "4"])
        .output()
        .unwrap();
    let stdout = String::from_utf8(par.stdout).unwrap();
    let stderr = String::from_utf8(par.stderr).unwrap();
    assert!(par.status.success(), "stdout:\n{stdout}\nstderr:\n{stderr}");

    let ok_lines: Vec<&str> = stdout.lines().filter(|l| l.starts_with("ok   ")).collect();
    assert_eq!(
        ok_lines,
        vec![
            "ok   tests/a.sq :: test_ok",
            "ok   tests/b.sq :: test_ok",
            "ok   tests/c.sq :: test_ok",
            "ok   tests/d.sq :: test_ok",
        ]
    );
    assert!(stdout.contains("4 tests passed, 0 failed"));
    assert!(stdout.contains("(4 jobs,"));

    let max_overlap: usize = fs::read_to_string(tmp.join("overlap.log"))
        .unwrap()
        .lines()
        .filter_map(|l| l.trim().parse::<usize>().ok())
        .max()
        .unwrap_or(0);
    assert!(
        max_overlap >= 2,
        "expected concurrent module builds under --jobs 4, max observed overlap was {max_overlap}"
    );

    // 3. JSON output reports jobs and counts accurately under --jobs 1.
    let json_run = Command::new(env!("CARGO_BIN_EXE_squid"))
        .current_dir(&tmp)
        .env("SQUID_HOME", &tmp)
        .env("SQUIDC_BIN", &compiler)
        .args(["test", "tests", "--jobs", "1", "--json"])
        .output()
        .unwrap();
    assert!(json_run.status.success());
    let json_out = String::from_utf8(json_run.stdout).unwrap();
    assert!(json_out.contains(r#""success":true"#), "{json_out}");
    assert!(json_out.contains(r#""testsPassed":4"#), "{json_out}");
    assert!(json_out.contains(r#""jobs":1"#), "{json_out}");

    fs::remove_dir_all(tmp).unwrap();
}
