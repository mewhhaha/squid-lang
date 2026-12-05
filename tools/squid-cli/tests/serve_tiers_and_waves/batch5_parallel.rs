use super::helpers::{call, guest, lanes};
use squid_cli::project_client::{BuildOptions, BuildResult};
use squid_cli::test_harness::{
    AbiValue, CliOutput, TempProject, compile_project, repo_root, squid_command,
};
use std::io::Read;
use std::process::Stdio;
use std::time::{Duration, Instant};

fn compile(source: &str) -> BuildResult {
    compile_project([("main.sq", source)], "main.sq", &BuildOptions::default()).unwrap()
}

fn run_cli(source: &str, args: &[&str], threads: Option<u32>) -> CliOutput {
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", source).unwrap();
    let mut command = squid_command();
    command.arg("run").arg(entry).args(args);
    if let Some(threads) = threads {
        command.env("SQUID_THREADS", threads.to_string());
    }
    let sibling = repo_root().join("../wtime/tools/wtime-aot/target/release/wtime-aot");
    if std::env::var_os("WTIME_AOT_BIN").is_none() && sibling.is_file() {
        command.env("WTIME_AOT_BIN", sibling);
    }
    let mut child = command
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let stdout = child.stdout.take().unwrap();
    let stderr = child.stderr.take().unwrap();
    std::thread::scope(|scope| {
        let capture = |mut pipe: Box<dyn Read + Send>| {
            let mut output = String::new();
            pipe.read_to_string(&mut output).unwrap();
            output
        };
        let stdout = scope.spawn(move || capture(Box::new(stdout)));
        let stderr = scope.spawn(move || capture(Box::new(stderr)));
        let deadline = Instant::now() + Duration::from_secs(30);
        let status = loop {
            if let Some(status) = child.try_wait().unwrap() {
                break status;
            }
            if Instant::now() >= deadline {
                child.kill().unwrap();
                child.wait().unwrap();
                panic!("parallel CLI invocation timed out: {args:?}");
            }
            std::thread::sleep(Duration::from_millis(10));
        };
        CliOutput {
            status,
            code: status.code(),
            stdout: stdout.join().unwrap(),
            stderr: stderr.join().unwrap(),
        }
    })
}

fn array_argument(values: impl IntoIterator<Item = impl ToString>) -> String {
    format!(
        "#[{}]",
        values
            .into_iter()
            .map(|value| value.to_string())
            .collect::<Vec<_>>()
            .join(", ")
    )
}

#[test]
fn rejects_mutable_captures_rebinds_and_effects() {
    for (source, code) in [
        (
            r###"
io bad (n: U32): #[U32] =>
  let xs = @array.fill n 7
  return @par_spark #[xs[i] + 1 | i <- 0 .. xs.length]
"###,
            "parallel_mutable_capture",
        ),
        (
            "io bad (xs: #[U32]): #[U32] =>\n  return @par_spark #[x * 2 | x <- xs]\n",
            "parallel_mutable_capture",
        ),
        (
            r###"
type Box is data = $Box { items: #[U32] }
io bad (n: U32): U32 =>
  let b = $Box { items: @array.fill n 3 }
  return @par_reduce 0 (func a -> c => a + c) #[b.items[i] | i <- 0 .. b.items.length]
"###,
            "parallel_mutable_capture",
        ),
        (
            r###"
io bad (n: U32): #[U32] =>
  let total = 0
  return @par_spark #[(do:
    total := self + i
    return i) | i <- 0 .. n]
"###,
            "spark_capture",
        ),
        (
            r###"
io bad (cb: U32 -> U32 ! {Foreign}): U32 ! {Foreign} =>
  return @par_reduce 0 (func a -> b => a + b) #[(do:
    use v <- cb i
    return v) | i <- 0 .. 16]
"###,
            "spark_effectful",
        ),
        (
            r###"
io bad (cb: U32 -> U32 ! {Foreign}): U32 ! {Foreign} =>
  return @par_reduce 0 (func a -> b => do:
    use v <- cb (a + b)
    return v) #[i | i <- 0 .. 16]
"###,
            "spark_effectful",
        ),
    ] {
        let result = compile(source);
        result.assert_fails_with_code(code);
        assert!(result.wasm.is_none());
    }
}

#[test]
fn parallel_spark_over_frozen_arrays_and_ranges() {
    let source = r###"
func mix (x: U32) -> (k: U32): U32 => (x * 2654435761) ^ (k * 40503)

io map_frozen (n: U32): #[U32] =>
  let raw = @spark #[i * 3 + 1 | i <- 0 .. n]
  let frozen: *#[U32] = @freeze raw
  let scale: U32 = 17
  return @par_spark #[mix frozen[i] scale | i <- 0 .. frozen.length]

io map_source (n: U32): #[U32] =>
  let raw = @spark #[i + 5 | i <- 0 .. n]
  let frozen: *#[U32] = @freeze raw
  return @par_spark #[x * x + 1 | x <- frozen]
"###;
    let mut guest = guest(&compile(source));
    assert!(lanes(&mut guest, "map_frozen", 0).is_empty());
    let expected: Vec<_> = (0..256u32)
        .map(|i| (i * 3 + 1).wrapping_mul(2654435761) ^ (17 * 40503))
        .collect();
    assert_eq!(lanes(&mut guest, "map_frozen", 256), expected);
    assert_eq!(
        lanes(&mut guest, "map_source", 128),
        (5..133).map(|x| x * x + 1).collect::<Vec<_>>()
    );
    let expected = array_argument(expected);
    assert_eq!(
        run_cli(source, &["map_frozen", "256"], None)
            .assert_ok()
            .stdout
            .trim(),
        expected
    );
    for (opt, threads) in [
        ("--opt=fast", 1),
        ("--opt=fast", 4),
        ("--opt=fast", 8),
        ("--opt=peak", 4),
    ] {
        let result = run_cli(source, &["--aot", opt, "map_frozen", "256"], Some(threads));
        assert_eq!(
            result.assert_ok().stdout.trim(),
            expected,
            "{opt}, threads={threads}"
        );
    }
}

#[test]
fn deterministic_parallel_reduce_and_host_view() {
    let source = r###"
func add_f64 (a: F64) -> (b: F64): F64 => a + b

io sum_u64 (n: U32): U64 =>
  // Non-identity init (100u64) must be applied exactly once even across 32 chunks!
  return @par_reduce 100u64 (func a -> b => a + b) #[((i.to_u64 + 1u64) * 3u64) | i <- 0 .. n]

io sum_f64_bits (n: U32): U64 =>
  let acc = @par_reduce 0.5f64 add_f64 #[1.0f64 / (i.to_f64 + 1.0f64) | i <- 0 .. n]
  return acc.to_bits

io sum_host_view (buf: &[U8]): U64 =>
  return @par_reduce 0u64 (func a -> b => a + b) #[b.to_u64 * 7u64 | b <- buf]
"###;
    let mut guest = guest(&compile(source));
    for (n, expected) in [(0, 100), (5, 145), (2048, 6294628)] {
        assert_eq!(call(&mut guest, "sum_u64", n), AbiValue::U64(expected));
    }
    // Bit pattern from the original V8 path using its serial par.dispatch bridge.
    const F64_BITS: u64 = 0x4022_ca4b_0ed7_fc1c;
    assert_eq!(
        call(&mut guest, "sum_f64_bits", 4096),
        AbiValue::U64(F64_BITS)
    );
    let expected = F64_BITS.to_string();
    assert_eq!(
        run_cli(source, &["sum_f64_bits", "4096"], None)
            .assert_ok()
            .stdout
            .trim(),
        expected
    );
    for (opt, threads) in [("--opt=fast", &[1, 2, 4, 8][..]), ("--opt=peak", &[1, 8])] {
        for &threads in threads {
            let result = run_cli(
                source,
                &["--aot", opt, "sum_f64_bits", "4096"],
                Some(threads),
            );
            assert_eq!(
                result.assert_ok().stdout.trim(),
                expected,
                "{opt}, threads={threads}"
            );
        }
    }
    let bytes: Vec<_> = (0..4096).map(|i| (i * 13 + 5) as u8).collect();
    let sum = |bytes: &[u8]| bytes.iter().map(|&b| u64::from(b) * 7).sum::<u64>();
    assert_eq!(
        call(&mut guest, "sum_host_view", AbiValue::Bytes(bytes.clone())),
        AbiValue::U64(sum(&bytes))
    );
    let argument = array_argument(bytes[..128].iter());
    for opt in ["--opt=fast", "--opt=peak"] {
        let result = run_cli(source, &["--aot", opt, "sum_host_view", &argument], Some(4));
        assert_eq!(
            result.assert_ok().stdout.trim(),
            sum(&bytes[..128]).to_string(),
            "{opt}"
        );
    }
}

#[test]
fn worker_traps_propagate_without_hanging() {
    let source = r###"
func check_item (i: U32): U32 =>
  if i == 137:
    @panic "worker boom"
  return i

io boom (n: U32): U32 =>
  return @par_reduce 0 (func a -> b => a + b) #[check_item i | i <- 0 .. n]
"###;
    guest(&compile(source)).call_expect_trap("boom", AbiValue::U32(512));
    for opt in ["--opt=fast", "--opt=peak"] {
        let result = run_cli(source, &["--aot", opt, "boom", "512"], Some(4));
        assert_eq!(result.code, Some(3), "{opt}: {}", result.stderr);
    }
}
