use super::helpers::{as_words, build, count_opcodes, lcg};
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{AbiValue::U32, GuestInstance};

fn simd_guest(source: &str) -> GuestInstance {
    let built = build(source, &BuildOptions::default());
    assert!(
        count_opcodes(built.wasm(), &[0xfd]) > 0,
        "expected SIMD in code"
    );
    GuestInstance::new(built.wasm()).unwrap()
}

fn canonical_bits(value: f32) -> u32 {
    if value.is_nan() {
        0x7fc00000
    } else {
        value.to_bits()
    }
}
#[test]
fn coalesced_maybe_vec3() {
    let source = r###"import * as simd from "std/simd"

func f32_bits (x: F32): U32 =>
  let (b, _, _, _) = simd.f32_bits (x, 0.0, 0.0, 0.0)
  return b

type Vec3 is data = $Vec3 { x: F32, y: F32, z: F32 }

io contig_step (packed: U32): #[U32] =>
  let n = packed & 255
  let steps = (packed >> 8) & 255
  let mode = (packed >> 16) & 255
  let pos: #[Maybe Vec3] = @array.fill n $Nothing
  let vlen = if mode == 3 and n > 0 then n - 1 else n
  let vel: #[Maybe Vec3] = @array.fill vlen $Nothing
  if pos.length < n or vel.length < vlen:
    return #[]
  let zero = U32.to_f32 (packed & 0)
  let inf = 1.0 / zero
  for i in 0 .. n:
    let f = U32.to_f32 (i + 1)
    let present = if mode == 1 then ((i % 5) != 2 and (i % 7) != 0) else true
    if present:
      let y0 = if i == 5 and mode != 2 then inf else f * 2.0
      pos[i] := $Just ($Vec3 { x: f, y: y0, z: f * 0.25 })
      if i < vlen:
        let vy0 = if i == 5 and mode != 2 then (if mode == 1 then inf else 0.0 - inf) else 0.5
        vel[i] := $Just ($Vec3 { x: 0.25, y: vy0, z: 0.125 })
  if mode == 1:
    if steps > 0:
      if pos.length < n or vel.length < n:
        return @panic "oob"
      for _ in 0 .. steps:
        for i in 0 .. n:
          if let $Just ($Vec3 { x, y, z }) = pos[i]:
            if let $Just ($Vec3 { x: vx, y: vy, z: vz }) = vel[i]:
              pos[i] := $Just ($Vec3 { x: x - vx, y: y - vy, z: z - vz })
  else:
    if mode == 2:
      if steps > 0:
        if pos.length < n:
          return @panic "oob"
        for _ in 0 .. steps:
          for i in 0 .. n:
            if let $Just ($Vec3 { x, y, z }) = pos[i]:
              if let $Just ($Vec3 { x: vx, y: vy, z: vz }) = pos[i]:
                pos[i] := $Just ($Vec3 { x: x + vx, y: y + vy, z: z + vz })
    else:
      if steps > 0:
        if pos.length < n or vel.length < n:
          return @panic "oob"
        for _ in 0 .. steps:
          for i in 0 .. n:
            if let $Just ($Vec3 { x, y, z }) = pos[i]:
              if let $Just ($Vec3 { x: vx, y: vy, z: vz }) = vel[i]:
                pos[i] := $Just ($Vec3 { x: x + vx, y: y + vy, z: z + vz })
  let out = @array.fill (n * 4) 0
  if pos.length < n:
    return out
  for i in 0 .. n:
    let b = i * 4
    if b < out.length and 4 <= out.length - b:
      case pos[i] of
        $Just ($Vec3 { x, y, z }) =>
          out[b] := 1
          out[b + 1] := f32_bits x
          out[b + 2] := f32_bits y
          out[b + 3] := f32_bits z
        $Nothing =>
          out[b] := 0
  return out

io indirect_step (packed: U32): #[U32] =>
  let n = packed & 255
  let m = (packed >> 8) & 255
  let steps = (packed >> 16) & 15
  let mode = (packed >> 20) & 15
  let pos: #[Maybe Vec3] = @array.fill n $Nothing
  let vel: #[Maybe Vec3] = @array.fill n $Nothing
  if pos.length < n or vel.length < n:
    return #[]
  let zero = U32.to_f32 (packed & 0)
  let inf = 1.0 / zero
  for i in 0 .. n:
    let f = U32.to_f32 (i + 1)
    if (i % 9) != 4:
      let y0 = if i == 6 and mode < 4 then inf else f * 2.0
      let vy0 = if i == 6 and mode < 4 then 0.0 - inf else 0.5
      pos[i] := $Just ($Vec3 { x: f, y: y0, z: f * 0.25 })
      vel[i] := $Just ($Vec3 { x: 0.25, y: vy0, z: 0.125 })
  let ids = @array.fill m 0
  if ids.length < m:
    return #[]
  for k in 0 .. m:
    let id_v = if mode == 0 or mode == 4 then (3 + k)
      else if mode == 1 or mode == 5 then (k * 2)
      else if mode == 2 then (if k < 4 then 2 else if k < 6 then 0 else if k < 8 then 1 else (k % n))
      else if mode == 3 then (m - 1 - k)
      else (if k + 1 == m then n else k)
    ids[k] := id_v
  if mode == 4 or mode == 5:
    for _ in 0 .. steps:
      for k in 0 .. m:
        let id = ids[k]
        if id >= pos.length:
          return @panic "oob"
        if let $Just ($Vec3 { x, y, z }) = pos[id]:
          if let $Just ($Vec3 { x: vx, y: vy, z: vz }) = pos[id]:
            pos[id] := $Just ($Vec3 { x: x + vx, y: y + vy, z: z + vz })
  else:
    for _ in 0 .. steps:
      for k in 0 .. m:
        let id = ids[k]
        if id >= pos.length or id >= vel.length:
          return @panic "oob"
        if let $Just ($Vec3 { x, y, z }) = pos[id]:
          if let $Just ($Vec3 { x: vx, y: vy, z: vz }) = vel[id]:
            pos[id] := $Just ($Vec3 { x: x + vx, y: y + vy, z: z + vz })
  let out = @array.fill (n * 4) 0
  if pos.length < n:
    return out
  for i in 0 .. n:
    let b = i * 4
    if b < out.length and 4 <= out.length - b:
      case pos[i] of
        $Just ($Vec3 { x, y, z }) =>
          out[b] := 1
          out[b + 1] := f32_bits x
          out[b + 2] := f32_bits y
          out[b + 3] := f32_bits z
        $Nothing =>
          out[b] := 0
  return out
"###;
    let mut guest = simd_guest(source);
    for mode in [0, 1, 2] {
        for steps in [1, 2, 5] {
            for n in [0, 1, 3, 4, 5, 8, 9, 16, 19] {
                let got = as_words(
                    guest
                        .call("contig_step", U32(mode << 16 | steps << 8 | n))
                        .unwrap(),
                );
                assert_eq!(got.len(), n as usize * 4);
                for (i, row) in got.chunks_exact(4).enumerate() {
                    let present = mode != 1 || (i % 5 != 2 && i % 7 != 0);
                    assert_eq!(row[0], u32::from(present));
                    if !present {
                        continue;
                    }
                    let f = (i + 1) as f32;
                    let special = i == 5 && mode != 2;
                    let mut pos = [f, if special { f32::INFINITY } else { f * 2.0 }, f * 0.25];
                    let vel = [
                        0.25,
                        if special {
                            if mode == 1 {
                                f32::INFINITY
                            } else {
                                f32::NEG_INFINITY
                            }
                        } else {
                            0.5
                        },
                        0.125,
                    ];
                    for _ in 0..steps {
                        for (p, v) in pos.iter_mut().zip(vel) {
                            *p = match mode {
                                1 => *p - v,
                                2 => *p + *p,
                                _ => *p + v,
                            };
                        }
                    }
                    assert_eq!(
                        row[1..],
                        pos.map(canonical_bits),
                        "mode={mode}, n={n}, steps={steps}, row={i}"
                    );
                }
            }
        }
    }
    guest.call_expect_trap("contig_step", U32(3 << 16 | 2 << 8 | 9));

    for (n, m, steps, mode) in [
        (20, 13, 4, 0),
        (20, 4, 2, 0),
        (20, 1, 3, 0),
        (20, 10, 4, 1),
        (20, 9, 3, 1),
        (12, 11, 4, 2),
        (12, 9, 3, 3),
        (20, 12, 3, 4),
        (20, 9, 3, 5),
    ] {
        let packed = (mode << 20 | steps << 16 | m << 8 | n) as u32;
        let got = as_words(guest.call("indirect_step", U32(packed)).unwrap());
        assert_eq!(got.len(), n * 4);
        let mut pos = Vec::new();
        let mut vel = Vec::new();
        for i in 0..n {
            let f = (i + 1) as f32;
            let special = i == 6 && mode < 4;
            pos.push((i % 9 != 4).then_some([
                f,
                if special { f32::INFINITY } else { f * 2.0 },
                f * 0.25,
            ]));
            vel.push((i % 9 != 4).then_some([
                0.25,
                if special { f32::NEG_INFINITY } else { 0.5 },
                0.125,
            ]));
        }
        let ids: Vec<_> = (0..m)
            .map(|k| match mode {
                0 | 4 => 3 + k,
                1 | 5 => k * 2,
                2 => match k {
                    0..=3 => 2,
                    4..=5 => 0,
                    6..=7 => 1,
                    _ => k % n,
                },
                _ => m - 1 - k,
            })
            .collect();
        for _ in 0..steps {
            for &id in &ids {
                let velocity = if mode >= 4 { pos[id] } else { vel[id] };
                if let (Some(p), Some(v)) = (pos[id], velocity) {
                    pos[id] = Some([p[0] + v[0], p[1] + v[1], p[2] + v[2]]);
                }
            }
        }
        for (i, (p, row)) in pos.into_iter().zip(got.chunks_exact(4)).enumerate() {
            assert_eq!(row[0], u32::from(p.is_some()), "mode={mode}, row={i}");
            if let Some(p) = p {
                assert_eq!(row[1..], p.map(canonical_bits), "mode={mode}, row={i}");
            }
        }
    }
    guest.call_expect_trap("indirect_step", U32(6 << 20 | 2 << 16 | 9 << 8 | 12));
}

#[test]
fn rectangular_matmul() {
    let source = r###"import * as simd from "std/simd"

func f32_bits (x: F32): U32 =>
  let (b, _, _, _) = simd.f32_bits (x, 0.0, 0.0, 0.0)
  return b

io matmul_rect (packed: U32): #[U32] =>
  let rows = packed & 63
  let inner = (packed >> 6) & 63
  let cols = (packed >> 12) & 63
  let mode = (packed >> 18) & 15
  let a = @array.fill 4096 0.0
  let b = @array.fill 4096 0.0
  let c_len = if mode == 3 and rows > 0 and cols > 0 then rows * cols - 1 else 4096
  if c_len < rows * cols:
    return @panic "oob"
  let c = @array.fill 4096 0.0
  let zero = U32.to_f32 (packed & 0)
  let inf = 1.0 / zero
  for i in 0 .. (rows * inner):
    a[i] := U32.to_f32 ((i * 7 + 3) % 19) * 0.125
  for i in 0 .. (inner * cols):
    b[i] := U32.to_f32 ((i * 11 + 5) % 17) * 0.25
  if mode == 1 and rows >= 4 and inner >= 1 and cols >= 9:
    // Inject +Inf * 0.0 NaNs into all 4 rows in both SIMD col 2 and scalar tail col (cols - 1)
    a[0 * inner] := inf
    a[1 * inner] := inf
    a[2 * inner] := inf
    a[3 * inner] := inf
    b[2] := 0.0
    b[cols - 1] := 0.0
  if mode == 2:
    // Self-aliased c == b (square rows == inner == cols)
    for i in 0 .. rows:
      let row_a = i * inner
      let row_c = i * cols
      for k in 0 .. inner:
        let aik = a[row_a + k]
        let row_b = k * cols
        for j in 0 .. cols:
          b[row_c + j] := self + aik * b[row_b + j]
    let out = @array.fill (inner * cols) 0
    for i in 0 .. out.length:
      if i < b.length:
        out[i] := f32_bits b[i]
    return out
  for i in 0 .. rows:
    let row_a = i * inner
    let row_c = i * cols
    for k in 0 .. inner:
      let aik = a[row_a + k]
      let row_b = k * cols
      for j in 0 .. cols:
        c[row_c + j] := self + aik * b[row_b + j]
  let out = @array.fill (rows * cols) 0
  for i in 0 .. out.length:
    if i < c.length:
      out[i] := f32_bits c[i]
  return out
"###;
    let mut guest = simd_guest(source);
    fn reference(rows: usize, inner: usize, cols: usize, mode: u32) -> Vec<u32> {
        let mut a: Vec<_> = (0..rows * inner)
            .map(|i| ((i * 7 + 3) % 19) as f32 * 0.125)
            .collect();
        let mut b: Vec<_> = (0..inner * cols)
            .map(|i| ((i * 11 + 5) % 17) as f32 * 0.25)
            .collect();
        let mut c = vec![0.0; rows * cols];
        if mode == 1 {
            for row in 0..4 {
                a[row * inner] = f32::INFINITY;
            }
            b[2] = 0.0;
            b[cols - 1] = 0.0;
        }
        for row in 0..rows {
            for k in 0..inner {
                for col in 0..cols {
                    let product = a[row * inner + k] * b[k * cols + col];
                    let out = row * cols + col;
                    if mode == 2 {
                        b[out] += product;
                    } else {
                        c[out] += product;
                    }
                }
            }
        }
        let dst = if mode == 2 { b } else { c };
        dst.into_iter().map(canonical_bits).collect()
    }
    for (r, k, c) in [
        (1, 1, 1),
        (2, 3, 8),
        (3, 4, 16),
        (4, 1, 8),
        (4, 2, 9),
        (4, 5, 17),
        (5, 3, 15),
        (6, 4, 16),
        (7, 5, 24),
        (8, 6, 27),
        (9, 7, 7),
        (12, 13, 19),
    ] {
        let packed = (c << 12 | k << 6 | r) as u32;
        assert_eq!(
            as_words(guest.call("matmul_rect", U32(packed)).unwrap()),
            reference(r, k, c, 0),
            "{r}x{k}x{c}"
        );
    }
    let got = as_words(
        guest
            .call("matmul_rect", U32(1 << 18 | 11 << 12 | 5 << 6 | 6))
            .unwrap(),
    );
    assert_eq!(got, reference(6, 5, 11, 1));
    for row in 0..4 {
        assert_eq!(got[row * 11 + 2], 0x7fc00000);
        assert_eq!(got[row * 11 + 10], 0x7fc00000);
    }
    assert_eq!(
        as_words(
            guest
                .call("matmul_rect", U32(2 << 18 | 8 << 12 | 8 << 6 | 8))
                .unwrap()
        ),
        reference(8, 8, 8, 2)
    );
    guest.call_expect_trap("matmul_rect", U32(3 << 18 | 16 << 12 | 4 << 6 | 8));
}

#[test]
fn affine_lcg_initialization() {
    let source = r###"import * as simd from "std/simd"

func f32_bits (x: F32): U32 =>
  let (b, _, _, _) = simd.f32_bits (x, 0.0, 0.0, 0.0)
  return b

io init_u32_1step (packed: U32): #[U32] =>
  let start = packed & 255
  let end = (packed >> 8) & 255
  let cap = (packed >> 16) & 255
  let a = @array.fill cap 777
  let s: U32 = 98765
  if start < end:
    if end > a.length:
      return @panic "oob"
    for i in start .. end:
      s := self * 1664525 + 1013904223
      a[i] := s
  let out = @array.fill (cap + 1) 0
  if out.length <= cap or a.length < cap:
    return out
  for i in 0 .. cap:
    out[i] := a[i]
  out[cap] := s
  return out

io init_f32_2step (n: U32): #[U32] =>
  let a = @array.fill n 0.0
  let b = @array.fill n 0.0
  if a.length < n or b.length < n:
    return #[]
  let s: U32 = 12345
  for i in 0 .. n:
    s := self * 1664525 + 1013904223
    a[i] := U32.to_f32 (s & 1023) * 0.0009765625
    s := self * 1664525 + 1013904223
    b[i] := U32.to_f32 (s & 1023) * 0.0009765625
  let out = @array.fill (n * 2 + 1) 0
  let n2 = n * 2
  if out.length <= n2 or n > out.length or n > out.length - n:
    return out
  for i in 0 .. n:
    out[i] := f32_bits a[i]
    out[n + i] := f32_bits b[i]
  out[n2] := s
  return out
"###;
    let mut guest = simd_guest(source);
    for (start, end, cap) in [
        (0, 0, 0),
        (0, 1, 1),
        (0, 2, 2),
        (0, 3, 3),
        (0, 4, 4),
        (0, 5, 5),
        (0, 7, 7),
        (0, 8, 8),
        (0, 9, 9),
        (0, 16, 16),
        (0, 17, 17),
        (0, 65, 65),
        (3, 14, 18),
        (10, 4, 16),
    ] {
        let mut expected = vec![777; cap + 1];
        let mut state = 98765;
        for i in start..end {
            state = lcg(state);
            expected[i] = state;
        }
        expected[cap] = state;
        assert_eq!(
            as_words(
                guest
                    .call("init_u32_1step", U32((cap << 16 | end << 8 | start) as u32))
                    .unwrap()
            ),
            expected
        );
    }
    guest.call_expect_trap("init_u32_1step", U32(8 << 16 | 9 << 8));
    for n in [0, 1, 2, 3, 4, 5, 7, 8, 9, 16, 17, 65] {
        let mut expected = vec![0; n * 2 + 1];
        let mut state = 12345;
        for i in 0..n {
            state = lcg(state);
            expected[i] = ((state & 1023) as f32 / 1024.0).to_bits();
            state = lcg(state);
            expected[n + i] = ((state & 1023) as f32 / 1024.0).to_bits();
        }
        expected[n * 2] = state;
        assert_eq!(
            as_words(guest.call("init_f32_2step", U32(n as u32)).unwrap()),
            expected,
            "n={n}"
        );
    }
}

#[test]
fn dual_stream_escape_time() {
    let source = r###"io mandel_check (packed: U32): U32 =>
  let size = packed & 255
  let limit = (packed >> 8) & 255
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
        if it >= limit:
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
    let mut guest = simd_guest(source);
    fn reference(size: u32, limit: u32) -> u32 {
        let inv = 1.0 / size as f32;
        let mut total = 0;
        for py in 0..size {
            let ci = py as f32 * inv * 2.4 - 1.2;
            for px in 0..size {
                let cr = px as f32 * inv * 2.4 - 1.8;
                let (mut zr, mut zi) = (0.0f32, 0.0f32);
                for _ in 0..limit {
                    let zr2 = zr * zr;
                    let zi2 = zi * zi;
                    if zr2 + zi2 > 4.0 {
                        break;
                    }
                    (zr, zi) = (zr2 - zi2 + cr, 2.0 * zr * zi + ci);
                    total += 1;
                }
            }
        }
        total
    }
    for limit in [0, 1, 2, 10, 64] {
        for size in [1, 3, 4, 5, 7, 8, 9, 12, 15, 16, 17, 24, 32] {
            assert_eq!(
                guest.call("mandel_check", U32(limit << 8 | size)).unwrap(),
                U32(reference(size, limit)),
                "size={size}, limit={limit}"
            );
        }
    }
}
