"""Automatic Structure-of-Arrays (SoA) promotion for non-escaping record arrays."""

import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile
import unittest

from support import COMPILER, ROOT, cli, generation_checks


PARTICLE_SUITE = """
type Particle is data = $Particle {
  x: F32,
  y: F32,
  z: F32,
  vx: F32,
  vy: F32,
  vz: F32,
  mass: F32,
  flags: U32
}

type Mixed is data = $Mixed {
  a: U8,
  x: F64,
  b: U8,
  y: F64
}

type Item is data = $Item {
  a: U32,
  b: I32,
  c: U64,
  d: U32
}

@[noinline]
func particle_integrate_and_sum (n: U32) -> (dt: F32): U32 =>
  let pts = @array.generate n (func i =>
    let fi = U32.to_f32 i
    return $Particle {
      x: fi,
      y: fi * 2.0,
      z: fi * 3.0,
      vx: 0.5,
      vy: -0.25,
      vz: 1.0,
      mass: 1.0,
      flags: i ^ 0x55u32
    })
  for i in 0..n:
    pts[i].x := self + pts[i].vx * dt
    pts[i].y := self + pts[i].vy * dt
  let total = 0.0
  for p in pts:
    total := self + p.x
  return F32.to_bits total

@[noinline]
func particle_index_only_x (n: U32): U32 =>
  let pts = @array.generate n (func i =>
    let fi = U32.to_f32 i
    return $Particle {
      x: fi + 1.0,
      y: fi * 2.0,
      z: fi * 3.0,
      vx: 0.5,
      vy: 0.25,
      vz: 1.0,
      mass: 2.0,
      flags: i + 7
    })
  let total = 0.0
  for i in 0..n:
    total := self + pts[i].x
  return F32.to_bits total

@[noinline]
func mixed_padded_fixed (k: U32): U64 =>
  let rows = @array.fill 64 ($Mixed { a: 3u8, x: 1.5f64, b: 9u8, y: -2.25f64 })
  if k < 64:
    rows[k].a := 42u8
    rows[k].y := 7.5f64
  let acc = 0u64
  for r in rows:
    acc := self + U32.to_u64 (U8.to_u32 r.a) + U32.to_u64 (U8.to_u32 r.b) + F64.to_bits r.x + F64.to_bits r.y
  return acc

@[noinline]
func mixed_padded_dynamic (n: U32): U64 =>
  let rows = @array.generate n (func i => $Mixed {
    a: U32.to_u8 (i & 255),
    x: U32.to_f64 i,
    b: U32.to_u8 ((i * 3) & 255),
    y: U32.to_f64 (i + 1)
  })
  let acc = 0u64
  for r in rows:
    acc := self + U32.to_u64 (U8.to_u32 r.a) + U32.to_u64 (U8.to_u32 r.b) + F64.to_bits r.x + F64.to_bits r.y
  return acc

@[noinline]
func integer_simd_cols (n: U32) -> (k: U32): #[U64] =>
  let items = @array.generate n (func i => $Item {
    a: i + 0xfffffff0u32,
    b: U32.to_i32 i - 5i32,
    c: U32.to_u64 i * 0x100000001u64,
    d: i * 3 + 1
  })
  for i in 0..n:
    items[i].a := self + items[i].d * k
  let sum_a = 0u32
  for it in items:
    sum_a := self + it.a
  let xor_c = 0u64
  for it in items:
    xor_c := self ^ it.c
  let sum_range = 0u32
  for i in 0..n:
    sum_range := self + items[i].a
  return #[U32.to_u64 sum_a, xor_c, U32.to_u64 sum_range]

@[noinline]
func whole_elem_and_branches (n: U32) -> (flag: U32): U32 =>
  let pts = #[
    { x: 1u32, y: 2u32, tag: 10u8 },
    { x: 3u32, y: 4u32, tag: 20u8 },
    { x: 5u32, y: 6u32, tag: 30u8 },
    { x: 7u32, y: 8u32, tag: 40u8 }
  ]
  if flag == 1:
    pts[0].x := 100u32
  else:
    pts[1].y := 200u32
  let saved = pts[2]
  pts[3] := { x: saved.x + 1, y: saved.y + 2, tag: saved.tag + 3u8 }
  let { x, y, tag } = pts[3]
  let base = pts[0].x + pts[1].y + x + y + U8.to_u32 tag
  return case flag of
    0 => base + n
    _ => base + n * 2

io run_particle (n: U32): U32 => particle_integrate_and_sum n 0.5
io run_index_x (n: U32): U32 => particle_index_only_x n
io run_mixed_fixed (k: U32): U64 => mixed_padded_fixed k
io run_mixed_dyn (n: U32): U64 => mixed_padded_dynamic n
io run_int_cols (n: U32): #[U64] => integer_simd_cols n 7u32
io run_whole (packed: U32): U32 => whole_elem_and_branches (packed >> 1) (packed & 1)

io static_soa_fixed (k: U32): U64 =>
  let rows = @array.fill 64 ($Mixed { a: 3u8, x: 1.5f64, b: 9u8, y: -2.25f64 })
  if k < 64:
    rows[k].a := 42u8
    rows[k].y := 7.5f64
  let acc = 0u64
  for r in rows:
    acc := self + U32.to_u64 (U8.to_u32 r.a) + U32.to_u64 (U8.to_u32 r.b) + F64.to_bits r.x + F64.to_bits r.y
  return acc
"""

IEEE_SUITE = """
type FloatPair is data = $FloatPair { a: F32, b: F32, c: F64, d: F64 }

@[noinline]
func signed_zero_and_nan (n: U32) -> (bits_a: U32) -> (bits_b: U32): #[U64] =>
  let fa = F32.from_bits bits_a
  let fb = F32.from_bits bits_b
  let rows = @array.fill n ($FloatPair { a: fa, b: fb, c: -0.0f64, d: -0.0f64 })
  for i in 0..n:
    rows[i].a := self + rows[i].b
  let a0 = F32.to_bits rows[0].a
  let a_last = F32.to_bits rows[n - 1].a
  let c0 = F64.to_bits rows[0].c
  let d_last = F64.to_bits rows[n - 1].d
  let sum_a = -0.0
  for r in rows:
    sum_a := self + r.a
  let sum_c = -0.0f64
  for r in rows:
    sum_c := self + r.c
  return #[U32.to_u64 a0, U32.to_u64 a_last, c0, d_last, U32.to_u64 (F32.to_bits sum_a), F64.to_bits sum_c]

io run_neg_zero (n: U32): #[U64] => signed_zero_and_nan n 0x80000000u32 0x80000000u32
io run_inf_nan (n: U32): #[U64] => signed_zero_and_nan n 0x7f800000u32 0xff800000u32
io run_payload_nan (n: U32): #[U64] => signed_zero_and_nan n 0x7fc12345u32 0x3f800000u32
"""

BOUNDS_SUITE = """
type Pair is data = $Pair { x: F32, y: U32 }

io read_oob (packed: U32): U32 =>
  let n = packed >> 8
  let idx = packed & 255
  let xs = @array.generate n (func i => $Pair { x: U32.to_f32 i, y: i })
  return xs[idx].y

io write_oob (packed: U32): U32 =>
  let n = packed >> 8
  let idx = packed & 255
  let xs = @array.generate n (func i => $Pair { x: U32.to_f32 i, y: i })
  xs[idx].y := 99u32
  return xs[0].y

io whole_write_oob (packed: U32): U32 =>
  let n = packed >> 8
  let idx = packed & 255
  let xs = @array.generate n (func i => $Pair { x: U32.to_f32 i, y: i })
  xs[idx] := $Pair { x: 1.0, y: 2u32 }
  return xs[0].y

io simd_oob (packed: U32): U32 =>
  let n = packed >> 8
  let limit = packed & 255
  let xs = @array.generate n (func i => $Pair { x: U32.to_f32 i, y: i })
  for i in 0..limit:
    xs[i].y := self + 1u32
  let s = 0u32
  for p in xs:
    s := self + p.y
  return s

io huge_alloc (n: U32): U32 =>
  let xs = @array.fill n ($Pair { x: 1.0, y: 2u32 })
  if n > 0:
    return xs.length + xs[0].y
  return xs.length

io oob_before_rhs (packed: U32): U32 =>
  let n = packed >> 16
  let idx = (packed >> 8) & 255
  let denom = packed & 255
  let xs = @array.fill n ($Pair { x: 1.0, y: 2u32 })
  xs[idx].y := 10u32 / denom
  return xs[0].y
"""

NEGATIVE_SUITE = """
@[invariant(abs x <= 1.0)]
type UnitF is data = $UnitF { x: F32, y: F32 }

type Pair is data = $Pair { x: U32, y: U32 }

type Held is data = $Held { a: #[U32], b: U32 }

@[noinline]
func view_stays_aos (n: U32): U32 =>
  let xs = @array.generate n (func i => $Pair { x: i, y: i + 1 })
  let v = &xs[..]
  let sum = 0u32
  for p in v:
    sum := self + p.x
  return sum

@[noinline]
func swap_stays_aos (n: U32): U32 =>
  let xs = @array.generate n (func i => $Pair { x: i, y: i + 1 })
  if n >= 2:
    xs := @storage.swap self 0 (n - 1)
  return xs[0].x + xs[n - 1].y

@[noinline]
func escape_stays_owner (n: U32): #[Pair] =>
  let xs = @array.generate n (func i => $Pair { x: i, y: i + 1 })
  return xs

@[noinline]
func held_stays_owner (n: U32): U32 =>
  let xs = @array.fill n ($Held { a: #[1u32, 2u32], b: 5u32 })
  return xs[0].b + xs[0].a[1]

@[noinline]
func invariant_stays_aos (bits: U32): U32 =>
  let xs = @array.fill 4 ($UnitF { x: 0.5, y: 0.25 })
  xs[1].x := F32.from_bits bits
  return F32.to_bits xs[1].x

@[noinline]
func fork_rollback_safe (n: U32): #[U32] =>
  let xs = @array.generate n (func i => $Pair { x: i, y: i + 10 })
  let during = fork xs:
    xs[0].x := 999u32
    xs[n - 1].y := 888u32
    return xs[0].x + xs[n - 1].y
  return #[during, xs[0].x, xs[n - 1].y]

io run_view (n: U32): U32 => view_stays_aos n
io run_swap (n: U32): U32 => swap_stays_aos n
io run_escape (n: U32): U32 => (escape_stays_owner n).length
io run_held (n: U32): U32 => held_stays_owner n
io run_inv (bits: U32): U32 => invariant_stays_aos bits
io run_fork (n: U32): #[U32] => fork_rollback_safe n
"""


def _f32_bits(val: float) -> int:
    return struct.unpack("<I", struct.pack("<f", val))[0]


def _f64_bits(val: float) -> int:
    return struct.unpack("<Q", struct.pack("<d", val))[0]


def _f32_add(a: float, b: float) -> float:
    return struct.unpack("<f", struct.pack("<f", a + b))[0]


def _f32_mul(a: float, b: float) -> float:
    return struct.unpack("<f", struct.pack("<f", a * b))[0]


def _disassemble(wasm_path: Path) -> str:
    wasm2wat = shutil.which("wasm2wat")
    if wasm2wat:
        return subprocess.check_output([wasm2wat, "--enable-all", str(wasm_path)], text=True, timeout=30)
    wasm_opt = shutil.which("wasm-opt") or str(Path.home() / ".local/bin/wasm-opt")
    return subprocess.check_output([wasm_opt, "--all-features", "--print", str(wasm_path)], text=True, timeout=30)


def _func_body(wat: str, name: str) -> str:
    for prefix in (f"$worker.{name}", f"$named.{name}"):
        m = re.search(rf"^[ ]{{1,2}}\(func {re.escape(prefix)}(?:\b|#\d+).*?(?=^[ ]{{1,2}}\((?:func|export|table|memory|global|elem|data) |\Z)", wat, re.M | re.S)
        if m:
            return m.group()
    raise AssertionError(f"Function {name!r} not found in WAT")


class Pr7AutoSoaTests(unittest.TestCase):
    def build(self, source: str, extra_args=None) -> str:
        work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        entry = work / "entry.sq"
        entry.write_text(source, encoding="utf-8")
        self.module = work / "out.wasm"
        cmd = [
            str(COMPILER), "build-project", str(entry), str(self.module),
            "--std-root", str(ROOT / "std"),
            "--prelude", str(ROOT / "std/prelude.sq"),
            "--runtime-index-checks", "--report-alloc",
            "--stack-mb", "1", "--heap-mb", "4",
        ]
        if extra_args:
            cmd.extend(extra_args)
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.report = proc.stderr
        return _disassemble(self.module)

    def expect(self, entry: str, arg: int, result):
        expected = f"#{result}" if isinstance(result, list) else str(result)
        self.assertEqual(cli("run", str(self.module), entry, str(arg)), expected)

    def traps(self, entry: str, *args: int):
        for arg in args:
            with self.subTest(entry=entry, arg=arg):
                cli("run", str(self.module), entry, str(arg), status=3)

    def assert_soa(self, fn_name: str, extra_pat: str = ""):
        pattern = rf"(?m)^alloc: {re.escape(fn_name)}(?:@\d+|\.<expr>) \(\d+ B\) -> direct \(soa-{extra_pat}"
        self.assertRegex(self.report, pattern)

    def test_soa_promotion_simd_and_padding_elimination(self):
        wat = self.build(PARTICLE_SUITE)
        for fn in ("particle_integrate_and_sum", "particle_index_only_x",
                   "mixed_padded_fixed", "mixed_padded_dynamic",
                   "integer_simd_cols", "whole_elem_and_branches"):
            self.assert_soa(fn)
            body = _func_body(wat, fn)
            self.assertEqual(generation_checks(body), 0, f"{fn} had generation checks:\n{body}")

        # Verify 4-wide F32 SIMD column integration on Particle SoA planes.
        pbody = _func_body(wat, "particle_integrate_and_sum")
        self.assertIn("f32x4.mul", pbody)
        self.assertIn("f32x4.add", pbody)
        self.assertIn("v128.load", pbody)
        self.assertIn("v128.store", pbody)

        # Verify integer SoA SIMD column update + reduction.
        ibody = _func_body(wat, "integer_simd_cols")
        self.assertIn("i32x4.mul", ibody)
        self.assertIn("i32x4.add", ibody)
        self.assertIn("v128.xor", ibody)

        # Verify padding elimination: 64 * Mixed (AoS 32 B = 2048 B, SoA 64+512+64+512 = 1152 B).
        self.assertRegex(self.report, r"(?m)^alloc: mixed_padded_fixed@\d+ \(1152 B\) -> direct \(soa-spill-safe\)")

        # Verify exact numerical results across tail & SIMD sizes.
        for n in (0, 1, 2, 3, 4, 5, 7, 8, 9, 15, 16, 17, 129):
            with self.subTest(n=n):
                exp_p = 0.0
                exp_x = 0.0
                for i in range(n):
                    fi = float(i)
                    exp_p = _f32_add(exp_p, _f32_add(fi, _f32_mul(0.5, 0.5)))
                    exp_x = _f32_add(exp_x, _f32_add(fi, 1.0))
                self.expect("run_particle", n, _f32_bits(exp_p))
                self.expect("run_index_x", n, _f32_bits(exp_x))

                exp_m = 0
                for i in range(n):
                    exp_m = (exp_m + (i & 255) + ((i * 3) & 255) + _f64_bits(float(i)) + _f64_bits(float(i + 1))) & 0xFFFFFFFFFFFFFFFF
                self.expect("run_mixed_dyn", n, exp_m)

                sum_a = 0
                xor_c = 0
                for i in range(n):
                    a = (i + 0xFFFFFFF0 + ((i * 3 + 1) * 7)) & 0xFFFFFFFF
                    sum_a = (sum_a + a) & 0xFFFFFFFF
                    xor_c ^= (i * 0x100000001) & 0xFFFFFFFFFFFFFFFF
                self.expect("run_int_cols", n, [sum_a, xor_c, sum_a])

        # Fixed mixed record with conditional branch update.
        for k in (0, 17, 63, 64):
            exp = 0
            for i in range(64):
                a = 42 if i == k else 3
                y = 7.5 if i == k else -2.25
                exp = (exp + a + 9 + _f64_bits(1.5) + _f64_bits(y)) & 0xFFFFFFFFFFFFFFFF
            self.expect("run_mixed_fixed", k, exp)

        # Whole element read/write, destructuring, and branch/match merges.
        self.expect("run_whole", (10 << 1) | 0, 1 + 200 + 6 + 8 + 33 + 10)
        self.expect("run_whole", (10 << 1) | 1, 100 + 4 + 6 + 8 + 33 + 20)

    def test_ieee754_signed_zero_and_canonical_nan(self):
        self.build(IEEE_SUITE)
        self.assert_soa("signed_zero_and_nan")
        neg_zero_f32 = 0x80000000
        neg_zero_f64 = 0x8000000000000000
        canon_nan_f32 = 0x7FC00000

        for n in (1, 3, 4, 7, 8, 9, 17):
            with self.subTest(case="neg_zero", n=n):
                self.expect("run_neg_zero", n, [neg_zero_f32, neg_zero_f32, neg_zero_f64, neg_zero_f64, neg_zero_f32, neg_zero_f64])
            with self.subTest(case="inf_minus_inf_canon_nan", n=n):
                self.expect("run_inf_nan", n, [canon_nan_f32, canon_nan_f32, neg_zero_f64, neg_zero_f64, canon_nan_f32, neg_zero_f64])
            with self.subTest(case="payload_nan_canon", n=n):
                self.expect("run_payload_nan", n, [canon_nan_f32, canon_nan_f32, neg_zero_f64, neg_zero_f64, canon_nan_f32, neg_zero_f64])

    def test_bounds_traps_and_overflow_guards(self):
        self.build(BOUNDS_SUITE)
        self.expect("read_oob", (5 << 8) | 3, 3)
        self.traps("read_oob", (0 << 8) | 0, (5 << 8) | 5)
        self.expect("write_oob", (5 << 8) | 0, 99)
        self.traps("write_oob", (0 << 8) | 0, (5 << 8) | 5)
        self.expect("whole_write_oob", (5 << 8) | 0, 2)
        self.traps("whole_write_oob", (5 << 8) | 5)
        self.expect("simd_oob", (5 << 8) | 5, 10 + 5)
        self.expect("simd_oob", (5 << 8) | 4, 10 + 4)
        self.traps("simd_oob", (5 << 8) | 6, (8 << 8) | 9)
        self.expect("huge_alloc", 0, 0)
        self.expect("huge_alloc", 1, 3)
        self.traps("huge_alloc", 0x20000000, 0xFFFFFFFF)
        # Bounds check must trap BEFORE evaluating RHS divide-by-zero; in-bounds divides by zero too.
        self.expect("oob_before_rhs", (4 << 16) | (0 << 8) | 2, 5)
        self.traps("oob_before_rhs", (4 << 16) | (4 << 8) | 0, (4 << 16) | (0 << 8) | 0)

    def test_negative_controls_stay_aos_or_owner(self):
        self.build(NEGATIVE_SUITE)
        for fn in ("view_stays_aos", "swap_stays_aos", "escape_stays_owner",
                   "held_stays_owner", "invariant_stays_aos", "fork_rollback_safe"):
            self.assertNotRegex(
                self.report,
                rf"(?m)^alloc: {re.escape(fn)}(?:@\d+|\.<expr>) .* -> direct \(soa-",
                f"{fn} must NOT promote to direct (soa-*):\n{self.report}",
            )
        self.expect("run_view", 5, 10)
        self.expect("run_swap", 5, 4 + 1)
        self.expect("run_escape", 5, 5)
        self.expect("run_held", 5, 7)
        self.expect("run_inv", 0x3F000000, 0x3F000000)
        self.traps("run_inv", 0x40000000, 0x7FC00000)
        self.expect("run_fork", 5, [999 + 888, 0, 14])

    def test_memory64_single_shot_and_worker_determinism(self):
        # Memory64
        self.build(PARTICLE_SUITE, ["--memory64"])
        exp17 = 0.0
        for i in range(17):
            exp17 = _f32_add(exp17, _f32_add(float(i), 0.25))
        self.expect("run_particle", 17, _f32_bits(exp17))
        xor17 = 0
        for i in range(17):
            xor17 ^= (i * 0x100000001) & 0xFFFFFFFFFFFFFFFF
        sum17 = sum((i + 0xFFFFFFF0 + (i * 3 + 1) * 7) & 0xFFFFFFFF for i in range(17)) & 0xFFFFFFFF
        self.expect("run_int_cols", 17, [sum17, xor17, sum17])

        # Single-shot static .bss SoA
        self.build(PARTICLE_SUITE, ["--single-shot"])
        self.assert_soa("static_soa_fixed", r"static-bss")
        exp64 = 0
        for i in range(64):
            a = 42 if i == 5 else 3
            y = 7.5 if i == 5 else -2.25
            exp64 = (exp64 + a + 9 + _f64_bits(1.5) + _f64_bits(y)) & 0xFFFFFFFFFFFFFFFF
        self.expect("static_soa_fixed", 5, exp64)

        # Deterministic byte-identical output across 1 vs 8 workers
        work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        src = work / "det.sq"
        out1 = work / "det1.wasm"
        out8 = work / "det8.wasm"
        src.write_text(PARTICLE_SUITE, encoding="utf-8")
        for workers, out in ((1, out1), (8, out8)):
            proc = subprocess.run([
                str(COMPILER), "build-project", str(src), str(out),
                "--std-root", str(ROOT / "std"),
                "--prelude", str(ROOT / "std/prelude.sq"),
                "--frontend-workers", str(workers),
                "--semantic-workers", str(workers),
            ], capture_output=True, text=True, timeout=60)
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(out1.read_bytes(), out8.read_bytes())


if __name__ == "__main__":
    unittest.main()
