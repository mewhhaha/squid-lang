"""Wave 27-A. Check the emitted operations and their observable results."""

from pathlib import Path
import struct
import subprocess
import tempfile
import unittest

from support import COMPILER, ROOT, cli
from test_codegen import named_body


def f32_bits(value):
    return struct.unpack("<I", struct.pack("<f", value))[0]


class Wave27SimdFloat(unittest.TestCase):
    def build(self, source):
        work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        path = work / "wave27.sq"
        path.write_text(source)
        serial = work / "serial.wasm"
        parallel = work / "parallel.wasm"
        for workers, output in [("1", serial), ("2", parallel)]:
            proc = subprocess.run(
                [COMPILER, "build-project", path, output, "--std-root", ROOT / "std",
                 "--prelude", ROOT / "std/prelude.sq", "--runtime-index-checks",
                 "--frontend-workers", workers],
                capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(serial.read_bytes(), parallel.read_bytes())
        wat = subprocess.check_output(["wasm2wat", "--enable-all", serial], text=True, timeout=30)
        return serial, wat

    def test_three_quadruples_and_uniform_splat(self):
        # The same local numbering in separate functions must not alias
        # across lane kinds. Each of the three permutations is used thrice.
        source = ""
        for name, ty, lane, one in [("floats", "F32", "f32", "1.0"), ("words", "U32", "u32", "1u32")]:
            source += f"""
io {name} (a: {ty}): {ty} =>
  let b = a + {one}
  let c = b + {one}
  let d = c + {one}
  let x = (a, b, c, d)
  let y = (b, c, d, a)
  let z = (c, d, a, b)
  let p = @simd.{lane}x4.add (@simd.{lane}x4.mul x y) z
  let q = @simd.{lane}x4.add (@simd.{lane}x4.mul y z) x
  let r = @simd.{lane}x4.add (@simd.{lane}x4.mul z x) y
  let (i, j, k, l) = @simd.{lane}x4.add p (@simd.{lane}x4.add q r)
  return i + j * b + k * c + l * d
"""
        source += """
io uniform (a: F32): F32 =>
  let x = (a, a, a, a)
  let (i, j, k, l) = @simd.f32x4.add x (@simd.f32x4.mul x x)
  return i + j + k + l
"""
        module, wat = self.build(source)
        for name, kind, seed, expected, packs, replacements in [
            ("floats", "f32x4", "1.0", "252.0", 3, 9),
            ("words", "i32x4", "1", "252", 3, 9),
            ("uniform", "f32x4", "2.0", "24.0", 1, 0),
        ]:
            body = named_body(wat, name)
            self.assertEqual(body.count(kind + ".splat"), packs, body)
            self.assertEqual(body.count(kind + ".replace_lane"), replacements, body)
            self.assertNotIn("relaxed_madd", body)
            self.assertEqual(cli("run", module, name, seed), expected)
        # Wrapped lanes [-1, 0, 1, 2] exercise integer rather than float arithmetic.
        self.assertEqual(cli("run", module, "words", "4294967295"), "4294967294")

    def test_branch_dominance_and_loop_carries(self):
        module, wat = self.build("""
io branch_pack (a: F32): F32 =>
  let b = a + 1.0
  let x = (a, b, a, b)
  let bonus = 0.0
  if a > 0.0:
    let (i, j, k, l) = @simd.f32x4.mul x x
    bonus := i + j + k + l
  let (p, q, r, s) = @simd.f32x4.add x x
  return bonus + p + q + r + s

io carried (n: U32): U32 =>
  let a = 1u32
  let total = 0u32
  for i in 0..n:
    let x = (a, i, a, i)
    let (p, q, r, s) = @simd.u32x4.add x x
    total := total + p + q + r + s
    a := a + 3
  return total
""")
        branch = named_body(wat, "branch_pack")
        self.assertIn("if ", branch)
        self.assertEqual(branch.count("f32x4.splat"), 2, branch)
        self.assertEqual(branch.count("f32x4.replace_lane"), 4, branch)
        self.assertEqual(cli("run", module, "branch_pack", "-2.0"), "-12.0")
        self.assertEqual(cli("run", module, "branch_pack", "2.0"), "46.0")
        for n in (0, 1, 7, 37):
            expected = sum(4 * (1 + 4 * i) for i in range(n))
            self.assertEqual(cli("run", module, "carried", str(n)), str(expected))

    def test_guarded_normalization_and_pure_return_bounds(self):
        module, wat = self.build("""
@[noinline]
func dot2 (x: F32) -> (y: F32): F32 =>
  let first = x * x
  return first + y * y

io chain (n: U32): U32 =>
  let x = U32.to_f32 n * 0.5
  let y = x + 1.0
  let squared = dot2 x y
  return F32.to_bits (squared + 0.25)

io helpers (n: U32): U32 =>
  let x = U32.to_f32 n
  let d = F32.length3 x 4.0 0.0
  let y = F32.lerp 1.0 d 0.5
  return F32.to_bits (y + 0.25)

io normalize (x: F32): U32 =>
  let d = x * x + x * x
  if d >= 1.17549435e-38 and is_finite d:
    let length = sqrt d
    return F32.to_bits (x / length)
  return 0u32

io guarded (d: F32): U32 =>
  let v = if d > 1e-6 and d < 1e20 then 6.0 / sqrt d else -0.0
  return F32.to_bits (v * 0.5)

io rounded (n: U32): U32 =>
  let x = U32.to_f32 n * 0.25
  return F32.to_bits (floor x + ceil x + trunc (-x))

io clipped (x: F32): U32 =>
  if x == x:
    let y = F32.clamp 0.0 1.0 x
    return F32.to_bits (y * 0.5)
  return 0u32
""")
        for name in ("chain", "helpers", "normalize", "guarded", "rounded", "clipped"):
            with self.subTest(name=name):
                body = named_body(wat, name)
                self.assertEqual(body.count("f32.const nan"), 0, body)
        self.assertIn("call $named.dot2#", named_body(wat, "chain"))
        self.assertIn("f32.add", named_body(wat, "chain"))
        self.assertIn("f32.div", named_body(wat, "normalize"))
        self.assertIn("f32.sqrt", named_body(wat, "guarded"))
        for name, arg, result in [
            ("chain", "4", 13.25), ("chain", "0", 1.25),
            ("helpers", "3", 3.25),
            ("normalize", "1.0", 0.7071067690849304), ("normalize", "0.0", 0.0),
            ("normalize", "3e38", 0.0), ("guarded", "4.0", 1.5),
            ("guarded", "-1.0", -0.0), ("guarded", "1e25", -0.0),
            ("rounded", "7", 2.0), ("clipped", "5.0", 0.5), ("clipped", "0.5", 0.25),
        ]:
            self.assertEqual(cli("run", module, name, arg), str(f32_bits(result)), (name, arg))

    def test_overflow_unordered_guards_and_exact_bits(self):
        module, wat = self.build("""
@[noinline]
func twice (x: F32): F32 => x * 2.0

io overflow (bits: U32): U32 =>
  let x = F32.from_bits bits
  let y = twice x
  return F32.to_bits (y - y)

io ordered (bits: U32): U32 =>
  let d = F32.from_bits bits
  if d > 0.0 and d == d:
    return F32.to_bits (d / sqrt d)
  return F32.to_bits (d + 1.0)

io after_guard (bits: U32): U32 =>
  let d = F32.from_bits bits
  let x = if d > 0.0 and d < 4.0 then sqrt d else 1.0
  return F32.to_bits (x / d)

io exact (z: F32): #[U32] =>
  let large = 3.402823466e38 * 2.0
  let via_call = twice 3.402823466e38
  let sum = 3.402823466e38 + 3.402823466e38
  let payload = F32.from_bits 0xffc12345u32
  let negative = -z
  return #[
    F32.to_bits (large - large),
    F32.to_bits (via_call - via_call),
    F32.to_bits (sum - sum),
    F32.to_bits (z / z),
    F32.to_bits (sqrt (z - 1.0)),
    F32.to_bits (payload + 1.0),
    F32.to_bits (negative * 0.5),
    F32.to_bits (sqrt negative),
    F32.to_bits (min z negative),
    F32.to_bits (max negative z),
    F32.to_bits (F32.clamp 0.0 1.0 payload + 1.0),
    F32.to_bits payload,
  ]
""")
        nan = 0x7FC00000
        neg_zero = 0x80000000
        self.assertIn("f32.const nan", named_body(wat, "overflow"))
        self.assertEqual(cli("run", module, "overflow", str(0x7F7FFFFF)), str(nan))
        for bits in (0x7F800000, 0xFFC12345):
            self.assertEqual(cli("run", module, "ordered", str(bits)), str(nan))
        self.assertEqual(cli("run", module, "after_guard", str(0xFFC12345)), str(nan))
        expected = [nan] * 6 + [neg_zero, neg_zero, neg_zero, 0, nan, 0xFFC12345]
        self.assertEqual(cli("run", module, "exact", "0.0"), f"#{expected}")
