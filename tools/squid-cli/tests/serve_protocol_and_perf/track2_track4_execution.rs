use super::helpers::{as_words, build, count_opcodes};
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{AbiValue::U32, GuestInstance};
#[test]
fn relaxed_min_max_and_indirect_tail_calls() {
    let source = r###"
import * as simd from "std/simd"

func f32_bits (x: F32): U32 =>
  let (b, _, _, _) = simd.f32_bits (x, 0.0, 0.0, 0.0)
  return b

func dispatch_loop (cb: U32 -> U32) -> (n: U32) -> (acc: U32): U32 =>
  if n == 0:
    return acc
  return cb (n - 1)

func step_fn (k: U32): U32 =>
  if k == 0:
    return 777
  return dispatch_loop step_fn k 0

io test_indirect_tco (n: U32): U32 =>
  return dispatch_loop step_fn n 0

io test_relaxed_ops (n: U32): Array U32 =>
  let a = @array.fill n 0.0
  let b = @array.fill n 0.0
  if a.length < n or b.length < n:
    return #[]
  for i in 0 .. n:
    let fi = @u32.to_f32 i
    a[i] := fi * 0.5 + 1.0
    b[i] := 10.0 - fi * 0.25
  let lo = @spark #[F32.min a[i] b[i] | i <- 0 .. n]
  let hi = @spark #[F32.max a[i] b[i] | i <- 0 .. n]
  if lo.length < n or hi.length < n:
    return #[]
  let tr = @spark #[@f32.to_u32 (lo[i] + hi[i]) | i <- 0 .. n]
  let out = @array.fill (n * 3) 0
  let n2 = n * 2
  if tr.length < n or n > out.length or n > out.length - n or n2 > out.length or n > out.length - n2:
    return out
  for i in 0 .. n:
    out[i] := f32_bits lo[i]
    out[n + i] := f32_bits hi[i]
    out[n2 + i] := tr[i]
  return out
"###;
    let strict = build(source, &BuildOptions::default());
    let relaxed = build(
        source,
        &BuildOptions {
            wasm3: true,
            ..BuildOptions::default()
        },
    );
    for opcode in [[0xfd, 0x8d, 0x02], [0xfd, 0x8e, 0x02], [0xfd, 0x82, 0x02]] {
        assert_eq!(count_opcodes(strict.wasm(), &opcode), 0);
        assert!(
            count_opcodes(relaxed.wasm(), &opcode) > 0,
            "missing {opcode:x?}"
        );
    }
    // The known closure can specialize to a direct tail call.
    assert!(count_opcodes(relaxed.wasm(), &[0x12]) + count_opcodes(relaxed.wasm(), &[0x13]) > 0);
    let mut strict = GuestInstance::new(strict.wasm()).unwrap();
    let mut relaxed = GuestInstance::new(relaxed.wasm()).unwrap();
    assert_eq!(
        strict.call("test_indirect_tco", U32(200)).unwrap(),
        U32(777)
    );
    assert_eq!(
        relaxed.call("test_indirect_tco", U32(100_000)).unwrap(),
        U32(777)
    );
    assert_eq!(
        as_words(relaxed.call("test_relaxed_ops", U32(19)).unwrap()),
        as_words(strict.call("test_relaxed_ops", U32(19)).unwrap())
    );
}

#[test]
fn dependent_length_bounds() {
    let source = r###"
import * as index from "std/index"

func sum_three (a: #[n; U32]) -> (b: #[n; U32]) -> (c: #[n; U32]) -> (idx: U32): U32 =>
  if let $Some proof = index.checked a idx:
    return a[proof] + b[proof] + c[proof]
  return 0

func sum_post_trap (a: #[n; U32]) -> (b: #[n; U32]) -> (c: #[n; U32]) -> (idx: U32): U32 =>
  let proof = @storage.index a idx
  let x = a[proof]
  let y = b[proof]
  let z = c[proof]
  return x + y + z

io test_guarded (idx: U32): U32 =>
  let a: #[4; U32] = #[10, 20, 30, 40]
  let b: #[4; U32] = #[1, 2, 3, 4]
  let c: #[4; U32] = #[100, 200, 300, 400]
  return sum_three a b c idx

io test_post_trap (idx: U32): U32 =>
  let a: #[4; U32] = #[10, 20, 30, 40]
  let b: #[4; U32] = #[1, 2, 3, 4]
  let c: #[4; U32] = #[100, 200, 300, 400]
  return sum_post_trap a b c idx
"###;
    let built = build(source, &BuildOptions::default());
    let mut guest = GuestInstance::new(built.wasm()).unwrap();
    for (input, expected) in [(0, 111), (3, 444), (4, 0)] {
        assert_eq!(
            guest.call("test_guarded", U32(input)).unwrap(),
            U32(expected)
        );
    }
    assert_eq!(guest.call("test_post_trap", U32(2)).unwrap(), U32(333));
    guest.call_expect_trap("test_post_trap", U32(4));
    assert!(
        built.wasm().len() < 12000,
        "Wasm size {}",
        built.wasm().len()
    );
}

#[test]
fn aos_record_simd() {
    let source = r###"
import * as simd from "std/simd"

func f32_bits (x: F32): U32 =>
  let (b, _, _, _) = simd.f32_bits (x, 0.0, 0.0, 0.0)
  return b

type Vec2 = { x: F32, y: F32 }
type Vec4 is data = $Vec4 { x: F32, y: F32, z: F32, w: F32 }

io test_vec2_euler (n: U32): Array U32 =>
  let pos = @array.fill n { x: 0.0, y: 0.0 }
  let vel = @array.fill n { x: 0.0, y: 0.0 }
  if pos.length < n or vel.length < n:
    return #[]
  for i in 0 .. n:
    let fi = @u32.to_f32 i
    pos[i] := { x: fi, y: fi * 2.0 }
    vel[i] := { x: 0.5, y: -0.25 }
  let dt = 0.5
  for i in 0 .. n:
    let p = pos[i]
    let v = vel[i]
    pos[i] := { x: p.x + v.x * dt, y: p.y + v.y * dt }
  let out = @array.fill (n * 2) 0
  for i in 0 .. n:
    let base = i * 2
    if base < out.length and 2 <= out.length - base:
      out[base] := f32_bits pos[i].x
      out[base + 1] := f32_bits pos[i].y
  return out

io test_vec4_nominal (n: U32): Array U32 =>
  let pos = @array.fill n ($Vec4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
  let vel = @array.fill n ($Vec4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
  if pos.length < n or vel.length < n:
    return #[]
  for i in 0 .. n:
    let fi = @u32.to_f32 i
    pos[i] := $Vec4 { x: fi, y: fi + 1.0, z: fi + 2.0, w: fi + 3.0 }
    vel[i] := $Vec4 { x: 1.0, y: 2.0, z: 3.0, w: 4.0 }
  let dt = 0.25
  for i in 0 .. n:
    let $Vec4 { x: px, y: py, z: pz, w: pw } = pos[i]
    let $Vec4 { x: vx, y: vy, z: vz, w: vw } = vel[i]
    pos[i] := $Vec4 { x: px + vx * dt, y: py + vy * dt, z: pz + vz * dt, w: pw + vw * dt }
  // Also test scaling with NaN canonicalization (Inf * 0.0 -> 0x7fc00000)
  if n > 0:
    pos[0] := $Vec4 { x: 1.0 / 0.0, y: 2.0, z: 3.0, w: 4.0 }
  let zero = 0.0
  for i in 0 .. n:
    let $Vec4 { x: px, y: py, z: pz, w: pw } = pos[i]
    pos[i] := $Vec4 { x: px * zero, y: py * zero, z: pz * zero, w: pw * zero }
  let out = @array.fill (n * 4) 0
  for i in 0 .. n:
    let $Vec4 { x, y, z, w } = pos[i]
    let base = i * 4
    if base < out.length and 4 <= out.length - base:
      out[base] := f32_bits x
      out[base + 1] := f32_bits y
      out[base + 2] := f32_bits z
      out[base + 3] := f32_bits w
  return out
"###;
    let built = build(source, &BuildOptions::default());
    let stores = count_opcodes(built.wasm(), &[0xfd, 0x0b]);
    assert!(
        stores >= 10,
        "expected at least ten v128.store instructions, got {stores}"
    );
    let mut guest = GuestInstance::new(built.wasm()).unwrap();
    for n in [0, 1, 2, 3, 7, 11, 25] {
        let got = as_words(guest.call("test_vec2_euler", U32(n)).unwrap());
        assert_eq!(got.len(), n as usize * 2);
        for (i, row) in got.chunks_exact(2).enumerate() {
            assert_eq!(
                row,
                [
                    (i as f32 + 0.25).to_bits(),
                    (i as f32 * 2.0 - 0.125).to_bits()
                ],
                "n={n}, row={i}"
            );
        }
    }
    for n in [1, 3, 5, 13] {
        let got = as_words(guest.call("test_vec4_nominal", U32(n)).unwrap());
        assert_eq!(got.len(), n as usize * 4);
        assert_eq!(got[0], 0x7fc00000);
        assert!(got[1..].iter().all(|&word| word == 0), "n={n}: {got:x?}");
    }
}
