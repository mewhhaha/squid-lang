use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

use squid_cli::diag;
use squid_cli::project_client::BuildOptions;
use squid_cli::sys_host::{HostHttpResponse, SysHost};
use squid_cli::test_harness::{
    AbiValue, CompilerMode, GuestInstance, TempProject, compile_source_with, repo_root,
    squid_command, validate_wasm,
};

fn disassemble(wasm: &[u8]) -> String {
    let project = TempProject::new().unwrap();
    let wasm = project.write("module.wasm", wasm).unwrap();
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

#[test]
fn pure_lazy_use_dispatches_via_squid_par_and_runs_aot_multithreaded() {
    let source = r#"
func fib (n: U32): U32 =>
  if n <= 1u32:
    return n
  return fib (n - 1u32) + fib (n - 2u32)

func weighted_sum (xs: &[U32]) -> (k: U32): U32 =>
  let acc: U32 = 0
  for i in 0..xs.length:
    acc := self + xs[i] * (i + k)
  return acc

io run (x: U32): U32 =>
  let shared: *#[U32] = @freeze #[1u32, 2u32, 3u32, 4u32]
  let view = &shared[..]
  use a <~ fib x
  use b <~ fib (x + 1u32)
  use c <~ weighted_sum view 2u32
  use d <~ weighted_sum view 5u32
  return a + b + c + d
"#;

    let built =
        compile_source_with(source, &BuildOptions::default(), CompilerMode::Session).unwrap();
    built.assert_ok();
    let wasm = built.wasm();
    validate_wasm(wasm).unwrap();

    let wat = disassemble(wasm);
    assert!(
        wat.contains(r#"(import "squid:par" "dispatch""#),
        "expected pure `<~` batch to import squid:par.dispatch:\n{wat}"
    );
    assert!(
        wat.contains(r#"(export "squid:par_run""#),
        "expected pure `<~` batch to export squid:par_run fallback:\n{wat}"
    );

    // x = 10 => fib 10 = 55, fib 11 = 89, c = 1*2+2*3+3*4+4*5 = 40, d = 1*5+2*6+3*7+4*8 = 70 => 254
    let mut guest = GuestInstance::new(wasm).unwrap();
    let interp = guest.call("run", AbiValue::U32(10)).unwrap();
    assert_eq!(interp, AbiValue::U32(254));

    // Also run via `squid run --aot` with `SQUID_THREADS=4` to verify native multi-threaded dispatch.
    check_parallel_aot(source, "10", "254");
}

fn check_parallel_aot(source: &str, input: &str, expected: &str) {
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", source).unwrap();
    let mut command = squid_command();
    command
        .arg("run")
        .arg(&entry)
        .arg("run")
        .arg(input)
        .arg("--aot")
        .env("SQUID_THREADS", "4");
    let sibling = repo_root().join("../wtime/tools/wtime-aot/target/release/wtime-aot");
    if std::env::var_os("WTIME_AOT_BIN").is_none() && sibling.is_file() {
        command.env("WTIME_AOT_BIN", sibling);
    }
    let output = command.output().unwrap();
    assert!(
        output.status.success(),
        "squid run --aot failed:\nstdout: {}\nstderr: {}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert_eq!(stdout.trim(), expected);
}

#[test]
fn lazy_use_sys_host_op_batch_overlaps_concurrently_in_one_round_trip() {
    let temp = TempProject::new().unwrap();
    let sandbox_root = temp.path().join("sandbox");
    std::fs::create_dir_all(&sandbox_root).unwrap();
    std::fs::write(sandbox_root.join("a.txt"), "hello").unwrap();
    std::fs::write(sandbox_root.join("b.txt"), "squid").unwrap();

    let source = r#"
import * as fs from "std/fs"
import * as net from "std/net"
import * as sys_wire from "std/sys_wire"
import * as time from "std/time"

io run_batch (host: #[U32] -> #[U32] ! {Foreign}): U32 ! {Foreign} =>
  return use sys_wire.with_host host (func () =>
    return use fs.with_sys (func () =>
      return use time.with_sys (func () =>
        return use net.with_sys (func () =>
          // 6 heterogeneous host ops (including 4x 60ms blocking sleeps/HTTP calls)
          // must fuse into ONE single OP_BATCH Sys.call and overlap concurrently!
          use _ <~ time.Clock.sleep_nanos 60_000_000u64
          use _ <~ time.Clock.sleep_nanos 60_000_000u64
          use fa <~ fs.read_string "/a.txt"
          use fb <~ fs.read_string "/b.txt"
          use h1 <~ net.http_get "https://api.local/one"
          use h2 <~ net.http_get "https://api.local/two"
          let score: U32 = 0
          if let $Ok s = fa:
            if s == "hello": score := self + 1u32
          if let $Ok s = fb:
            if s == "squid": score := self + 1u32
          if let $Ok r1 = h1:
            if r1.status == 200u32:
              if let $Just b1 = r1.body_string:
                if b1 == "ONE": score := self + 1u32
          if let $Ok r2 = h2:
            if r2.status == 200u32:
              if let $Just b2 = r2.body_string:
                if b2 == "TWO": score := self + 1u32
          return score
        )
      )
    )
  )
"#;

    let host = Arc::new(
        SysHost::deny_all()
            .with_fs_root(sandbox_root)
            .with_real_clock()
            .with_http_handler(|req| {
                std::thread::sleep(Duration::from_millis(60));
                let body = if req.url.ends_with("/one") {
                    b"ONE".to_vec()
                } else {
                    b"TWO".to_vec()
                };
                Ok(HostHttpResponse {
                    status: 200,
                    headers: Vec::new(),
                    body,
                })
            }),
    );

    let built = compile_source_with(source, &BuildOptions::default(), CompilerMode::Cli).unwrap();
    built.assert_ok();
    let wasm = built.wasm();
    validate_wasm(wasm).unwrap();

    let host_calls = Arc::new(AtomicUsize::new(0));
    let host_calls_cb = Arc::clone(&host_calls);
    let inner_cb = host.callback();

    let mut guest = GuestInstance::new(wasm).unwrap();
    let started = Instant::now();
    let res = guest
        .call_with_callback("run_batch", move |pkt| {
            host_calls_cb.fetch_add(1, Ordering::SeqCst);
            inner_cb(pkt)
        })
        .unwrap();
    let elapsed = started.elapsed();

    assert_eq!(res, AbiValue::U32(4));
    assert_eq!(
        host_calls.load(Ordering::SeqCst),
        1,
        "expected all 6 `<~` host operations to execute in exactly ONE SSYS1 OP_BATCH round-trip"
    );
    // Sequential 4x 60ms would take >= 240ms; concurrent OP_BATCH finishes in ~60-120ms.
    assert!(
        elapsed < Duration::from_millis(200),
        "expected concurrent OP_BATCH execution (< 200ms), took {elapsed:?}"
    );
}

#[test]
fn lazy_use_fmt_lint_and_explain_cli() {
    let project = TempProject::new().unwrap();
    let source = "func work (x: U32): U32 =>\n  use a <~ x + 1u32\n  use b: U32 <~ x + 2u32\n  use <~ x + 3u32\n  return a + b\n";
    let ok_file = project.write("ok.sq", source).unwrap();

    let fmt_out = squid_command()
        .arg("fmt")
        .arg("--check")
        .arg(&ok_file)
        .output()
        .unwrap();
    assert!(
        fmt_out.status.success(),
        "squid fmt --check should accept `<~`:\nstdout: {}\nstderr: {}",
        String::from_utf8_lossy(&fmt_out.stdout),
        String::from_utf8_lossy(&fmt_out.stderr)
    );

    let lint_out = squid_command().arg("lint").arg(&ok_file).output().unwrap();
    assert!(
        lint_out.status.success(),
        "squid lint should pass on valid `<~` code:\nstdout: {}\nstderr: {}",
        String::from_utf8_lossy(&lint_out.stdout),
        String::from_utf8_lossy(&lint_out.stderr)
    );

    let unused_file = project
        .write(
            "unused.sq",
            "func work (x: U32): U32 =>\n  use unused_val <~ x + 1u32\n  return x\n",
        )
        .unwrap();
    let unused_out = squid_command()
        .arg("lint")
        .arg(&unused_file)
        .output()
        .unwrap();
    let unused_combined = format!(
        "{}\n{}",
        String::from_utf8_lossy(&unused_out.stdout),
        String::from_utf8_lossy(&unused_out.stderr)
    );
    assert!(
        unused_combined.contains("unused_val"),
        "expected squid lint to flag unused `<~` binding, got:\n{unused_combined}"
    );

    let explain_out = squid_command()
        .arg("explain")
        .arg("DEPENDENT_LAZY_USE")
        .output()
        .unwrap();
    assert!(
        explain_out.status.success(),
        "squid explain DEPENDENT_LAZY_USE failed:\n{}",
        String::from_utf8_lossy(&explain_out.stderr)
    );
    let explain_stdout = String::from_utf8_lossy(&explain_out.stdout);
    assert!(
        explain_stdout.contains("DEPENDENT_LAZY_USE") && explain_stdout.contains("<~"),
        "unexpected explain output:\n{explain_stdout}"
    );

    assert_eq!(
        diag::canonical_code("dependent_lazy_use"),
        "DEPENDENT_LAZY_USE"
    );
}

#[test]
fn view_records_dispatch_and_preserve_slice_offsets() {
    let source = r#"
type Columns is data = $Columns { bias: U32, xs: &[U32], ys: &[U32] }

func sum (cols: Columns) -> (k: U32): U32 =>
  let total = cols.bias
  for i in 0..cols.xs.length:
    if i < cols.ys.length:
      total := self + cols.xs[i] + k * cols.ys[i]
  return total

io run (n: U32): U32 =>
  let xs = #[90u32, n, 4u32, 5u32, 60u32]
  let cols = $Columns { bias: 3, xs: &xs[1..3], ys: &xs[2..4] }
  use a <~ sum cols 2
  use b <~ sum cols 5
  return a + b
"#;
    let built =
        compile_source_with(source, &BuildOptions::default(), CompilerMode::Session).unwrap();
    built.assert_ok();
    let wasm = built.wasm();
    validate_wasm(wasm).unwrap();
    let wat = disassemble(wasm);
    assert!(wat.contains(r#"(import "squid:par" "dispatch""#));
    assert!(wat.contains(r#"(export "squid:par_run""#));
    // A dispatch import alone can also belong to a locally lowered batch.
    assert!(wat.contains("call_indirect"));
    check_parallel_aot(source, "7", "91");
    let mut guest = GuestInstance::new(wasm).unwrap();
    assert_eq!(
        guest.call("run", AbiValue::U32(7)).unwrap(),
        AbiValue::U32(91)
    );
}

#[test]
fn unused_or_local_only_batches_have_a_valid_dispatch_contract() {
    let source = r#"
func copy_rows (xs: #[U32]): #[U32] => @copy xs
io run (n: U32): U32 =>
  let xs = #[n, 3u32]
  use a <~ copy_rows xs
  use b <~ copy_rows xs
  if a.length == 0 or b.length < 2:
    return 0
  return a[0] + b[1]
"#;
    let built =
        compile_source_with(source, &BuildOptions::default(), CompilerMode::Session).unwrap();
    built.assert_ok();
    let wasm = built.wasm();
    validate_wasm(wasm).unwrap();
    let wat = disassemble(wasm);
    assert!(
        !wat.contains(r#"(import "squid:par" "dispatch""#)
            || wat.contains(r#"(export "squid:par_run""#)
    );
    let mut guest = GuestInstance::new(wasm).unwrap();
    assert_eq!(
        guest.call("run", AbiValue::U32(7)).unwrap(),
        AbiValue::U32(10)
    );
}
