use super::helpers::{as_words, count_opcodes, guest};
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{AbiValue::U32, GuestInstance, TempProject, squid_command, std_root};
#[test]
fn default_self_tail_recursion() {
    let source = r###"type Pair is data = $Pair { a: U32, b: U32 }

func sum_tail (n: U32) -> (acc: U32): U32 =>
  if n == 0:
    return acc
  return sum_tail (n - 1) (acc + n)

// Parallel parameter swap: a and b swap every iteration; sequential overwrite would corrupt!
func swap_tail (n: U32) -> (a: U32) -> (b: U32): U32 =>
  if n == 0:
    return a * 1000 + b
  return swap_tail (n - 1) b (a + 1)

// Multi-word record parameter swap at deep recursion
func pair_tail (n: U32) -> (p: Pair): U32 =>
  case p of
    $Pair { a, b } =>
      if n == 0:
        return a * 10000 + b
      return pair_tail (n - 1) ($Pair { a: b, b: a + 1 })

// Read-only array threaded through 50,000 self-tail calls
func sum_arr_tail (n: U32) -> (arr: #[U32]) -> (acc: U32): U32 =>
  if n == 0:
    return acc
  if arr.length < 4:
    return acc
  let idx = n & 3
  return sum_arr_tail (n - 1) arr (acc + arr[idx])

// Tail call inside fork must NOT jump past fork teardown (tco_inhibit safety)
func fork_in_body (n: U32): U32 =>
  let a = #[10]
  let inner = fork a:
    a[0] := 99
    if n > 0:
      return fork_in_body (n - 1)
    return 1
  return a[0] + inner

io run_sum (n: U32): U32 =>
  return sum_tail n 0

io run_swap (n: U32): U32 =>
  return swap_tail n 10 20

io run_pair (n: U32): U32 =>
  return pair_tail n ($Pair { a: 3, b: 7 })

io run_arr_sum (n: U32): U32 =>
  let a = #[1, 2, 3, 4]
  return sum_arr_tail n a 0

io run_fork_check (n: U32): U32 =>
  return fork_in_body n
"###;
    let mut guest = guest(source);
    let n = 200_000u32;
    assert_eq!(
        guest.call("run_sum", U32(n)).unwrap(),
        U32((u64::from(n) * u64::from(n + 1) / 2) as u32)
    );
    for n in [0, 1, 2, 3, 7, 100, 100_001] {
        let (a, b) = (0..n).fold((10, 20), |(a, b), _| (b, a + 1));
        assert_eq!(guest.call("run_swap", U32(n)).unwrap(), U32(a * 1000 + b));
    }
    let (a, b) = (0..100_001).fold((3, 7), |(a, b), _| (b, a + 1));
    assert_eq!(
        guest.call("run_pair", U32(100_001)).unwrap(),
        U32(a * 10000 + b)
    );
    assert_eq!(
        guest.call("run_arr_sum", U32(50_000)).unwrap(),
        U32(125_000)
    );
    for (n, expected) in [(0, 11), (1, 21), (5, 61)] {
        assert_eq!(guest.call("run_fork_check", U32(n)).unwrap(), U32(expected));
    }
}

#[test]
fn mutual_tail_calls_and_identity() {
    let source = r###"func step_a (n: U32) -> (acc: U32): U32 =>
  if n == 0:
    return acc
  return step_b (n - 1) (acc + 1)

func step_b (n: U32) -> (acc: U32): U32 =>
  if n == 0:
    return acc + 100
  return step_c (n - 1) (acc + 2)

func step_c (n: U32) -> (acc: U32): U32 =>
  if n == 0:
    return acc + 1000
  return step_a (n - 1) (acc + 3)

io mutual_run (n: U32): U32 =>
  return step_a n 0
"###;
    let project = TempProject::new().unwrap();
    project.write("main.sq", source).unwrap();
    let mut strict = project.open("main.sq", BuildOptions::default()).unwrap();
    let mut tail = project
        .open(
            "main.sq",
            BuildOptions {
                tail_calls: true,
                ..BuildOptions::default()
            },
        )
        .unwrap();
    assert_ne!(strict.compiler_identity(), tail.compiler_identity());
    let strict = strict.build().unwrap();
    let tail = tail.build().unwrap();
    assert_eq!(count_opcodes(strict.wasm(), &[0x12]), 0);
    assert!(
        count_opcodes(tail.wasm(), &[0x12]) > 0,
        "expected return_call"
    );
    let mut ordinary = GuestInstance::new(strict.wasm()).unwrap();
    assert_eq!(ordinary.call("mutual_run", U32(30)).unwrap(), U32(60));
    let error = ordinary.call("mutual_run", U32(200_000)).unwrap_err();
    assert!(
        matches!(&error, squid_cli::wasm_abi::GuestError::Runtime(message) if message.contains("call depth exhausted")),
        "{error:?}"
    );
    let mut tail = GuestInstance::new(tail.wasm()).unwrap();
    let expected = 200_000 / 3 * 6 + 1 + 2 + 1000;
    for (input, value) in [(200_000, expected), (0, 0), (1, 101), (2, 1003), (3, 6)] {
        assert_eq!(tail.call("mutual_run", U32(input)).unwrap(), U32(value));
    }
}

#[test]
fn relaxed_simd_and_native_cli() {
    let source = r###"import * as simd from "std/simd"

func f32_bits (x: F32): U32 =>
  let (b, _, _, _) = simd.f32_bits (x, 0.0, 0.0, 0.0)
  return b

// 1. spark FMA: both relaxed_madd (a*b + c, c + a*b) and relaxed_nmadd (c - a*b) + NaN canonicalization
io spark_fma (n: U32): #[U32] =>
  if n > 0x3fffffff:
    return #[]
  let a = @array.fill n 0.0
  let b = @array.fill n 0.0
  let c = @array.fill n 0.0
  if a.length < n or b.length < n or c.length < n:
    return #[]
  let zero = U32.to_f32 (n & 0)
  let inf = 1.0 / zero
  for i in 0 .. n:
    let f = U32.to_f32 ((i & 7) + 1)
    a[i] := if i == 3 then inf else f * 0.5
    b[i] := if i == 3 then 0.0 else 0.25
    c[i] := 10.0 + f
  let r1 = @spark #[a[i] * b[i] + c[i] | i <- 0 .. n]
  let r2 = @spark #[c[i] - a[i] * b[i] | i <- 0 .. n]
  let out = @array.fill (n * 2) 0
  if r1.length < n or r2.length < n or out.length < n:
    return out
  for i in 0 .. n:
    out[i] := f32_bits r1[i]
    let j = n + i
    if j < out.length:
      out[j] := f32_bits r2[i]
  return out

// 2. matmul FMA across 4x8 (6B-1), 2x16 (5C), and 1x16 (4C)
io matmul_fma (packed: U32): #[U32] =>
  let rows = packed & 63
  let inner = (packed >> 6) & 63
  let cols = (packed >> 12) & 63
  let a = @array.fill (rows * inner) 0.0
  let b = @array.fill (inner * cols) 0.0
  let c = @array.fill (rows * cols) 0.0
  for i in 0 .. a.length:
    a[i] := U32.to_f32 ((i % 4) + 1) * 0.25
  for i in 0 .. b.length:
    b[i] := U32.to_f32 ((i % 3) + 1) * 0.5
  for i in 0 .. rows:
    let ra = i * inner
    let rc = i * cols
    if ra + inner <= a.length and rc + cols <= c.length:
      for k in 0 .. inner:
        let aik = a[ra + k]
        let rb = k * cols
        if rb + cols <= b.length:
          for j in 0 .. cols:
            c[rc + j] := self + aik * b[rb + j]
  let out = @array.fill c.length 0
  if out.length < c.length:
    return out
  for i in 0 .. c.length:
    out[i] := f32_bits c[i]
  return out

// 3. Escape-time SIMD (2.0 * zr * zi + ci -> relaxed_madd)
io escape_fma (size: U32): U32 =>
  let inv = 1.0 / U32.to_f32 size
  let total: U32 = 0
  for py in 0 .. size:
    let ci = U32.to_f32 py * inv * 2.4 - 1.2
    for px in 0 .. size:
      let cr = U32.to_f32 px * inv * 2.4 - 1.8
      let zr: F32 = 0.0
      let zi: F32 = 0.0
      let it: U32 = 0
      for ever:
        if it >= 32:
          break
        let zr2 = zr * zr
        let zi2 = zi * zi
        if zr2 + zi2 > 4.0:
          break
        let nzi = 2.0 * zr * zi + ci
        zr := zr2 - zi2 + cr
        zi := nzi
        it := self + 1
      total := self + it
  return total
"###;
    const MADD: &[u8] = &[0xfd, 0x85, 0x02];
    const NMADD: &[u8] = &[0xfd, 0x86, 0x02];
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", source).unwrap();
    let mut strict = project.open("main.sq", BuildOptions::default()).unwrap();
    let mut relaxed = project
        .open(
            "main.sq",
            BuildOptions {
                wasm3: true,
                ..BuildOptions::default()
            },
        )
        .unwrap();
    assert_ne!(strict.compiler_identity(), relaxed.compiler_identity());
    let strict = strict.build().unwrap();
    let relaxed = relaxed.build().unwrap();
    for opcode in [MADD, NMADD] {
        assert_eq!(count_opcodes(strict.wasm(), opcode), 0);
        assert!(
            count_opcodes(relaxed.wasm(), opcode) > 0,
            "missing {opcode:x?}"
        );
    }
    let mut strict = GuestInstance::new(strict.wasm()).unwrap();
    let mut relaxed = GuestInstance::new(relaxed.wasm()).unwrap();
    let spark = as_words(relaxed.call("spark_fma", U32(17)).unwrap());
    assert_eq!(spark, as_words(strict.call("spark_fma", U32(17)).unwrap()));
    assert_eq!(spark[3], 0x7fc00000);
    assert_eq!(spark[20], 0x7fc00000);
    for (r, k, c) in [(1, 5, 16), (2, 5, 16), (4, 5, 16), (8, 6, 16)] {
        let arg = U32(c << 12 | k << 6 | r);
        assert_eq!(
            as_words(relaxed.call("matmul_fma", &arg).unwrap()),
            as_words(strict.call("matmul_fma", &arg).unwrap()),
            "{r}x{k}x{c}"
        );
    }
    let U32(escape) = relaxed.call("escape_fma", U32(32)).unwrap() else {
        panic!("expected U32")
    };
    assert!((5001..20000).contains(&escape), "escape checksum {escape}");

    let output_path = project.path().join("main.wasm");
    for flag in ["--relaxed-simd", "--wasm3"] {
        let output = squid_command()
            .arg("build")
            .arg(&entry)
            .arg(&output_path)
            .arg("--prelude")
            .arg(std_root().join("prelude.sq"))
            .arg("--std-root")
            .arg(std_root())
            .arg(flag)
            .output()
            .unwrap();
        assert_eq!(output.status.code(), Some(0), "{output:?}");
        assert!(
            count_opcodes(&std::fs::read(&output_path).unwrap(), MADD) > 0,
            "{flag}"
        );
    }
}
