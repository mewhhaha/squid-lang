use squid_cli::test_harness::{
    AbiValue::U32, BuildOptions, BuildResult, TempProject, compile_project, squid_command,
    std_root, validate_wasm,
};

use super::helpers::{call, format_source, instantiate, memory_limits_flag};

fn compile(source: &str, options: &BuildOptions) -> BuildResult {
    compile_project([("program.sq", source)], "program.sq", options).unwrap()
}

#[test]
fn region_rewinds_scalar_owned_array_and_unit_scratch() {
    let built = compile(
        r#"
import * as arr from "std/array"

// 1. Scalar return: 2000 iterations * 16384 U32 (64 KiB each) = 128 MiB scratch
//    inside a tight 4 MiB stack + 4 MiB heap budget — succeeds ONLY with O(1) rewind!
io bench_scalar_region (iters: U32): U32 =>
  let total = 0u32
  for i in 0u32..iters:
    let score: U32 = region:
      let scratch = @spark #[i + k | k <- 0u32..16384u32]
      if scratch.length >= 16384u32:
        return scratch[0u32] + scratch[16383u32]
      return 0u32
    total := total + score
  return total

// 2. Owned array return (stack-allocated small result outliving 64 KiB scratch):
io bench_owned_array_region (iters: U32): U32 =>
  let acc = 0u32
  for i in 0u32..iters:
    let out: #[U32] = region:
      let scratch = @spark #[i + k | k <- 0u32..16384u32]
      if scratch.length >= 16384u32:
        let res = #[scratch[0u32], scratch[100u32], scratch[16383u32]]
        return res
      return #[0u32, 0u32, 0u32]
    if out.length >= 3u32:
      acc := acc + out[0u32] + out[1u32] + out[2u32]
  return acc

// 3. Owned array return (heap-grown result detaching with zero copy while scratch rewinds):
io bench_heap_array_region (iters: U32): U32 =>
  let acc = 0u32
  for i in 0u32..iters:
    let out: #[U32] = region:
      let scratch = @spark #[i + k | k <- 0u32..16384u32]
      let res: #[U32] = #[]
      if scratch.length >= 16384u32:
        res := res.push scratch[1u32]
        res := res.push scratch[16382u32]
      return res
    if out.length >= 2u32:
      acc := acc + out[0u32] + out[1u32]
  return acc

// 4. Statement-form Unit region writing into outer array:
io unit_region_write (n: U32): U32 =>
  let dst = #[0u32, 0u32, 0u32, 0u32]
  for i in 0u32..n:
    region:
      let tmp = @spark #[i + k | k <- 0u32..4096u32]
      if tmp.length >= 4096u32:
        dst[0u32] := dst[0u32] + tmp[0u32]
        dst[1u32] := dst[1u32] + tmp[4095u32]
  return dst[0u32] + dst[1u32]

// 5. Contextual keyword safety: identifier, param, and record field named `region`:
type Box = { region: U32 }
io use_region_ident (region: U32): U32 =>
  let b: Box = { region: region + 10u32 }
  let inner: U32 = region:
    let tmp = #[b.region, 2u32, 3u32]
    return tmp[0u32] + tmp[1u32] + tmp[2u32]
  return inner
"#,
        &BuildOptions {
            stack_mb: Some(4),
            heap_mb: Some(4),
            ..BuildOptions::default()
        },
    );
    let mut guest = instantiate(&built);
    for (name, iterations, expected) in [
        ("bench_scalar_region", 2000, 2000 * 16383 + 1999 * 2000),
        (
            "bench_owned_array_region",
            400,
            400 * 16483 + 3 * (399 * 400 / 2),
        ),
        (
            "bench_heap_array_region",
            400,
            400 * 16383 + 2 * (399 * 400 / 2),
        ),
        ("unit_region_write", 200, 200 * 4095 + 2 * (199 * 200 / 2)),
        ("use_region_ident", 27, 27 + 10 + 2 + 3),
    ] {
        call(&mut guest, name, U32(iterations), U32(expected));
    }
}

#[test]
fn region_rejects_escaping_values_and_partial_returns() {
    for (name, source, code) in [
        (
            "view",
            r#"
func bad (_: U32): U32 =>
  let v: &[U32] = region:
    let tmp = #[1u32, 2u32, 3u32]
    return &tmp[0u32..2u32]
  return v[0u32]
"#,
            "result_not_owned",
        ),
        (
            "ref",
            r#"
func bad (_: U32): U32 =>
  let _r: &U32 = region:
    let tmp = #[1u32, 2u32, 3u32]
    return &tmp[0u32]
  return 0u32
"#,
            "result_not_owned",
        ),
        (
            "closure",
            r#"
func bad (_: U32): U32 =>
  let f = region:
    let tmp = #[10u32, 20u32]
    return func (x: U32) => tmp[0u32] + x
  return f 5u32
"#,
            "result_not_owned",
        ),
        (
            "record with view",
            r#"
type Wrap = { v: &[U32] }
func bad (_: U32): U32 =>
  let w: Wrap = region:
    let tmp = #[1u32, 2u32, 3u32]
    return { v: &tmp[0u32..2u32] }
  return w.v[0u32]
"#,
            "result_not_owned",
        ),
        (
            "frozen",
            r#"
func bad (_: U32): U32 =>
  let f: *#[U32] = region:
    let tmp = #[1u32, 2u32, 3u32]
    return @freeze tmp
  return f[0u32]
"#,
            "result_not_owned",
        ),
        (
            "partial return",
            r#"
func bad (flag: Bool): U32 =>
  let x: U32 = region:
    if flag:
      return 1u32
  return x
"#,
            "function_return_required",
        ),
    ] {
        let built = compile(source, &BuildOptions::default());
        assert!(
            !built.ok && built.wasm.is_none(),
            "{name} unexpectedly compiled"
        );
        built.assert_fails_with_code(code);
    }
}

#[test]
fn memory64_limits_and_fast_and_peak_aot_match_memory32() {
    let source = r#"
import * as ring from "std/ring"

io mem64_workload (n: U32): U32 =>
  let sum: U32 = region:
    let a = @spark #[i * 3u32 + 1u32 | i <- 0u32..n]
    let va = &a[0u32..a.length]
    let b = @par_spark #[va[i] ^ 0x55aa55aau32 | i <- 0u32..va.length]
    let vb = &b[0u32..b.length]
    let q = ring.new 64u32 0u32
    for i in 0u32..vb.length:
      q := ring.push_overwrite q vb[i]
    let acc = @par_reduce 0u32 (+) #[vb[i] | i <- 0u32..vb.length]
    let head = case ring.peek_front q of
      $Just v => v
      $Nothing => 0u32
    return acc + head
  return sum
"#;
    let wasm32 = compile(source, &BuildOptions::default());
    let wasm64 = compile(
        source,
        &BuildOptions {
            memory64: true,
            ..BuildOptions::default()
        },
    );
    assert_eq!(memory_limits_flag(wasm32.wasm()), 0x01);
    assert_eq!(memory_limits_flag(wasm64.wasm()), 0x05);
    validate_wasm(wasm64.wasm()).unwrap();

    let mut guest32 = instantiate(&wasm32);
    let U32(expected) = guest32.call("mem64_workload", U32(1024)).unwrap() else {
        panic!("expected a U32 result from the memory32 reference");
    };
    let fixture = TempProject::new().unwrap();
    let input = fixture.write("w64.sq", source).unwrap();
    for tier in ["fast", "peak"] {
        let run = squid_command()
            .args([
                "run",
                "--aot",
                &format!("--opt={tier}"),
                "--memory64",
                "--std-root",
            ])
            .arg(std_root())
            .arg(&input)
            .args(["mem64_workload", "1024"])
            .env("SQUID_THREADS", "4")
            .output()
            .unwrap();
        let stdout = String::from_utf8_lossy(&run.stdout);
        let stderr = String::from_utf8_lossy(&run.stderr);
        assert!(run.status.success(), "AOT --opt={tier}: {stdout}\n{stderr}");
        assert_eq!(
            stdout.trim().parse::<u32>().unwrap(),
            expected,
            "AOT --opt={tier}"
        );
    }
}

#[test]
fn formatter_preserves_region_parallel_forms_and_contextual_identifiers() {
    let input = r#"func demo (n: U32): U32 =>
  let region = 1u32
  let a = @par_spark #[i + region | i <- 0u32..n]
  let total = @par_reduce 0u32 (+) #[a[i] | i <- 0u32..n]
  let res = region:
    let tmp = #[total, 2u32]
    return tmp[0u32] + tmp[1u32]
  return res
"#;
    let formatted = format_source(input);
    for fragment in [
        "@par_spark #[",
        "@par_reduce 0u32 (+) #[",
        "let region = 1u32",
        "let res = region:",
    ] {
        assert!(
            formatted.contains(fragment),
            "missing {fragment:?} in:\n{formatted}"
        );
    }
    assert_eq!(format_source(&formatted), formatted);
    let fixture = TempProject::new().unwrap();
    let path = fixture.write("formatted.sq", &formatted).unwrap();
    let parsed = std::process::Command::new(squid_cli::test_harness::squidc_bin())
        .arg("parse")
        .arg(path)
        .output()
        .unwrap();
    assert!(
        parsed.status.success(),
        "{}
{}",
        String::from_utf8_lossy(&parsed.stdout),
        String::from_utf8_lossy(&parsed.stderr)
    );
}
