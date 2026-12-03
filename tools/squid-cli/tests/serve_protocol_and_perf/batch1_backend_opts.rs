use super::helpers::{as_words, build, count_opcodes, floats, guest, u64_at, words};
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{AbiValue::U32, GuestInstance};
use std::fmt::Write as _;
#[test]
fn u64_division_and_remainder() {
    let dividends: [u64; 13] = [
        0,
        1,
        2,
        3,
        7,
        10,
        0xffffffff,
        0x100000000,
        0x7fffffffffffffff,
        0x8000000000000000,
        0xfffffffffffffffe,
        0xffffffffffffffff,
        0x123456789abcdef0,
    ];
    let divisors: [u64; 12] = [
        1,
        2,
        3,
        5,
        7,
        10,
        65536,
        1000000007,
        0x80000000,
        0x80000001,
        0x8000000000000001,
        0xffffffffffffffff,
    ];

    let mut lines = String::new();
    let mut arms = String::new();
    for (di, d) in divisors.iter().enumerate() {
        write!(
            lines,
            r###"
func const_check_{di} (lo: U32) -> (hi: U32): #[U32] =>
  let x: U64 = lo.to_u64 | (hi.to_u64 << 32)
  let q = x / {d}
  let r = x % {d}
  return #[q.to_u32, (q >> 32).to_u32, r.to_u32, (r >> 32).to_u32]
"###
        )
        .unwrap();
        writeln!(arms, "    {di} => const_check_{di} lo hi").unwrap();
    }
    let source = format!(
        r###"
{lines}

func inlined_mod (x: U64) -> (m: U32): U64 =>
  return x % m.to_u64

io check_const (pair: #[U32]): #[U32] =>
  if pair.length < 3:
    return #[0, 0, 0, 0]
  let idx = pair[0]
  let lo = pair[1]
  let hi = pair[2]
  return case idx of
{arms}
    _ => #[0, 0, 0, 0]

io loop_u64_div (args: #[U32]): #[U32] =>
  if args.length < 2:
    return #[0, 0, 0, 0]
  let d_lo = args[0]
  let d_hi = args[1]
  let d: U64 = d_lo.to_u64 | (d_hi.to_u64 << 32)
  let q_sum: U64 = 0
  let r_sum: U64 = 0
  for i in 0..((args.length - 2) / 2):
    let x: U64 = (args.at (2 + i * 2)).to_u64 | ((args.at (3 + i * 2)).to_u64 << 32)
    q_sum := self + x / d
    r_sum := self + x % d
  return #[q_sum.to_u32, (q_sum >> 32).to_u32, r_sum.to_u32, (r_sum >> 32).to_u32]

io loop_u32_ext_div (args: #[U32]): #[U32] =>
  if args.length < 1:
    return #[0, 0]
  let m: U32 = args[0]
  let r_sum: U64 = 0
  for i in 0..((args.length - 1) / 2):
    let x: U64 = (args.at (1 + i * 2)).to_u64 | ((args.at (2 + i * 2)).to_u64 << 32)
    r_sum := self + inlined_mod x m
  return #[r_sum.to_u32, (r_sum >> 32).to_u32]
"###
    );
    let mut guest = guest(&source);
    let flat: Vec<_> = dividends
        .into_iter()
        .flat_map(|x| [x as u32, (x >> 32) as u32])
        .collect();
    for (index, d) in divisors.into_iter().enumerate() {
        for x in dividends {
            let got = as_words(
                guest
                    .call(
                        "check_const",
                        words([index as u32, x as u32, (x >> 32) as u32]),
                    )
                    .unwrap(),
            );
            assert_eq!(u64_at(&got, 0), x / d, "{x} / {d}");
            assert_eq!(u64_at(&got, 2), x % d, "{x} % {d}");
        }
    }
    for d in [
        1u64,
        2,
        3,
        7,
        65536,
        1000000007,
        0xffffffff,
        0x100000000,
        0x8000000000000000,
        u64::MAX,
    ] {
        let input = words(
            [d as u32, (d >> 32) as u32]
                .into_iter()
                .chain(flat.iter().copied()),
        );
        let got = as_words(guest.call("loop_u64_div", input).unwrap());
        let q = dividends
            .into_iter()
            .map(|x| x / d)
            .fold(0, u64::wrapping_add);
        let r = dividends
            .into_iter()
            .map(|x| x % d)
            .fold(0, u64::wrapping_add);
        assert_eq!(u64_at(&got, 0), q, "divisor {d}");
        assert_eq!(u64_at(&got, 2), r, "divisor {d}");
    }
    guest.call_expect_trap("loop_u64_div", words([0, 0, 1, 0]));
    for m in [1, 2, 3, 7, 13, 65536, 1000000007, u32::MAX] {
        let got = as_words(
            guest
                .call(
                    "loop_u32_ext_div",
                    words([m].into_iter().chain(flat.iter().copied())),
                )
                .unwrap(),
        );
        let expected = dividends
            .into_iter()
            .map(|x| x % u64::from(m))
            .fold(0, u64::wrapping_add);
        assert_eq!(u64_at(&got, 0), expected, "divisor {m}");
    }
    guest.call_expect_trap("loop_u32_ext_div", words([0, 5, 0]));
}

#[test]
fn dense_dispatch() {
    let source = r###"
type Tok is data =
  | $A
  | $B U32
  | $C { x: U32, y: U32 }
  | $D (U32, U32)
  | $E

io int_dense (x: U32): U32 =>
  return case x of
    10 => 100
    11 => 200
    13 => 400
    14 => 500
    v => v + 1

io tok_dense (k: U32): U32 =>
  let arr: #[Tok] = #[$A, $B 7, $C { x: 3, y: 4 }, $D (8, 9), $E]
  if k >= arr.length:
    return 0
  return case arr[k] of
    $A => 1
    $B n => n * 2
    $C (x, y) => x * 10 + y
    $D (a, b) => a + b
    $E => 99

io wildcard_first (x: U32): U32 =>
  return case x of
    _ => 77
    0 => 1
    1 => 2
"###;
    let built = build(source, &BuildOptions::default());
    assert!(
        count_opcodes(built.wasm(), &[0x0e]) > 0,
        "expected br_table"
    );
    let mut guest = GuestInstance::new(built.wasm()).unwrap();
    for (name, cases) in [
        (
            "int_dense",
            &[
                (10, 100),
                (11, 200),
                (12, 13),
                (13, 400),
                (14, 500),
                (9, 10),
                (999, 1000),
            ][..],
        ),
        (
            "tok_dense",
            &[(0, 1), (1, 14), (2, 34), (3, 17), (4, 99)][..],
        ),
        ("wildcard_first", &[(0, 77), (1, 77)][..]),
    ] {
        for &(input, expected) in cases {
            assert_eq!(
                guest.call(name, U32(input)).unwrap(),
                U32(expected),
                "{name}({input})"
            );
        }
    }
}

#[test]
fn boxed_projection_and_update() {
    let source = r###"
type Xf is data = $Xf {
  a: F32, b: F32, c: F32, d: F32,
  e: F32, f: F32, g: F32, h: F32,
  tx: F32, ty: F32, tz: F32, pad: F32
}
type Node is data = $Node {
  parent: U32,
  local: Xf,
  world: Xf
}
func mk_xf (v: F32): Xf =>
  $Xf { a: v, b: 0.0, c: 0.0, d: 0.0, e: 0.0, f: v, g: 0.0, h: 0.0, tx: v, ty: v * 2.0, tz: v * 3.0, pad: 1.0 }

io test_boxed (n: U32): #[F32] =>
  let pool = @array.generate n (func i => $Node { parent: i, local: mk_xf (F32.from i), world: mk_xf 1.0 })
  let snap = pool.copy
  if pool.length < n or snap.length < n:
    return #[]
  for i in 0..n:
    pool[i].world := mk_xf (pool[i].local.tz + 5.0)
    pool[i].local.tx := pool[i].local.tx + 10.0
  let sum_w = 0.0
  let sum_l = 0.0
  let sum_snap = 0.0
  for i in 0..n:
    sum_w := self + pool[i].world.tx
    sum_l := self + pool[i].local.tx
    sum_snap := self + snap[i].world.tx + snap[i].local.tx
  return #[sum_w, sum_l, sum_snap]
"###;
    assert_eq!(
        guest(source).call("test_boxed", U32(10)).unwrap(),
        floats([185.0, 145.0, 55.0])
    );
}

#[test]
fn function_exit_reclaims_storage() {
    let source = r###"
func step_with_scratch (out: own #[U32]) -> (k: U32): #[U32] =>
  // 1 MiB scratch array per call; 200 calls = 200 MiB > 128 MiB stack budget unless reclaimed on exit.
  let scratch = @array.fill 262144 k
  if out.length == 0 or scratch.length < 262144:
    return out
  out[0] := self + scratch[0] + scratch[262143]
  return out

io run_reclaim (iters: U32): U32 =>
  let out = #[0]
  for i in 0..iters:
    out := step_with_scratch self 1
  return out.at 0

func alloc_big (n: U32): U32 =>
  let one: U8 = 1
  let buf = @array.fill n one
  return (buf.at 0).to_u32 + (buf.at (n - 1)).to_u32

io run_large_reuse (base_mb: U32): U32 =>
  // Allocate decreasing sizes (e.g. 24M -> 12M -> 6M) in separate scopes; best-fit reuse avoids 3 separate chunks.
  let s = alloc_big (base_mb * 1048576)
  let s2 = alloc_big ((base_mb / 2) * 1048576)
  let s3 = alloc_big ((base_mb / 4) * 1048576)
  return s + s2 + s3
"###;
    let mut guest = guest(source);
    assert_eq!(guest.call("run_reclaim", U32(200)).unwrap(), U32(400));
    assert_eq!(guest.call("run_large_reuse", U32(24)).unwrap(), U32(6));
}

#[test]
fn masked_and_affine_bounds() {
    let source = r###"
io sum_masked (n: U32): U32 =>
  let arr = @array.generate 256 (func i => i)
  let total = 0
  let mask: U32 = 255
  if arr.length < 256:
    return 0
  for i in 0..n:
    total := self + arr[i & mask]
  return total

io sum_affine (n: U32): U32 =>
  let arr = @array.generate (n + 2) (func i => i)
  let total = 0
  if n > arr.length or arr.length < 2 or n > arr.length - 2:
    return 0
  for i in 0..n:
    total := self + arr[i] + arr[i + 1] + arr[i + 2]
  return total

io sum_affine_oob (n: U32): U32 =>
  let arr = @array.generate n (func i => i)
  let total = 0
  for i in 0..n:
    total := self + arr.at (i + 1)
  return total

io sum_masked_oob (mask: U32): U32 =>
  let arr = @array.generate 16 (func i => i)
  let total = 0
  for i in 0..32:
    total := self + arr.at (i & mask)
  return total
"###;
    let mut guest = guest(source);
    assert_eq!(guest.call("sum_masked", U32(512)).unwrap(), U32(255 * 256));
    assert_eq!(guest.call("sum_affine", U32(10)).unwrap(), U32(165));
    guest.call_expect_trap("sum_affine_oob", U32(10));
    guest.call_expect_trap("sum_masked_oob", U32(31));
}
