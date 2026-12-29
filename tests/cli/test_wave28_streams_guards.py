"""Wave 28-B. Compare serial and parallel bytes, inspect WAT and run bit witnesses."""

import re
import unittest

from support import cli
from test_codegen import named_body
import test_wave27_simd_float as wave27


NAN = 0x7FC00000
INF = 0x7F800000
PAYLOAD = 0xFFC12345
NEG_ZERO = 0x80000000
bits = wave27.f32_bits


def emitted_body(wat, name):
    worker = re.search(rf"^  \(func \$worker\.{name} .*?(?=^  \()", wat, re.M | re.S)
    if worker:
        return worker.group()
    return named_body(wat, name)


class Wave28StreamsGuards(unittest.TestCase):
    # Shared temporary project, runtime index checks, workers 1 vs 2 and WAT.
    build = wave27.Wave27SimdFloat.build

    def test_wire_rows(self):
        for size in (4, 16):
            fields = ", ".join(f"f{i:02}: F32" for i in range(size))
            initial = ["-0.0", "F32.from_bits payload", "0.0 / z", "1.0"]
            initial += [f"{i}.0" for i in range(4, size)]
            values = ", ".join(f"f{i:02}: {value}" for i, value in enumerate(initial))
            stores = []
            for start in range(0, size, 4):
                lanes = ", ".join(f"r.f{i:02}" for i in range(start, start + 4))
                stores.append(f"    out := @simd.store self (pos + {start}) ({lanes})")
            module, wat = self.build(f"""
type Row is data = $Row {{ {fields} }}
@[noinline]
func stream (rows: #[Row]) -> (out: own #[F32]): #[F32] =>
  let pos = 0u32
  for r in rows:
{chr(10).join(stores)}
    pos := self + {size}
  return out

io run (payload: U32): #[U32] =>
  let z = 0.0
  let rows = @array.fill 2 ($Row {{ {values} }})
  let out = stream rows (@array.fill {size * 2} 0.0)
  let result: #[U32] = #[]
  for x in out:
    result := self.push (F32.to_bits x)
  return result
""")
            code = emitted_body(wat, "stream")
            self.assertGreaterEqual(code.count("v128.load"), size // 4, code)
            self.assertGreaterEqual(code.count("v128.store"), size // 4, code)
            self.assertNotIn("f32x4.replace_lane", code)
            self.assertNotIn("f32.load", code)
            expected = [NEG_ZERO, PAYLOAD, NAN, bits(1)] + [bits(i) for i in range(4, size)]
            self.assertEqual(cli("run", module, "run", str(PAYLOAD)), f"#{expected * 2}")

    def test_word_rows_and_mixed_conversion(self):
        module, wat = self.build("""
type Words is data = $Words { a: U32, b: U32, c: U32, d: U32 }
type Mixed is data = $Mixed { a: U32, b: F32, c: U32, d: F32 }

@[noinline]
func words (rows: #[Words]) -> (out: own #[U32]): #[U32] =>
  for r in rows:
    out := @simd.store self 0 (r.a, r.b, r.c, r.d)
  return out

@[noinline]
func mixed (rows: #[Mixed]) -> (out: own #[F32]): #[F32] =>
  for r in rows:
    out := @simd.store self 0 (U32.to_f32 r.a, r.b, U32.to_f32 r.c, r.d)
  return out

io run (n: U32): #[U32] =>
  let u = words #[$Words { a: n, b: n + 1, c: 3, d: 4 }] (@array.fill 4 0u32)
  let v = mixed #[$Mixed { a: n, b: -0.0, c: 42, d: F32.from_bits n }] (@array.fill 4 0.0)
  return #[u[0], u[1], u[2], u[3], F32.to_bits v[0], F32.to_bits v[1], F32.to_bits v[2], F32.to_bits v[3]]
""")
        words = emitted_body(wat, "words")
        mixed = emitted_body(wat, "mixed")
        for code in (words, mixed):
            self.assertIn("v128.load", code)
            self.assertIn("v128.store", code)
        self.assertNotIn("i32x4.replace_lane", words)
        self.assertEqual(mixed.count("f32.convert_i32_u"), 2, mixed)
        n = 0xFFFFFFFF
        expected = [n, 0, 3, 4, bits(n), NEG_ZERO, bits(42), n]
        self.assertEqual(cli("run", module, "run", str(n)), f"#{expected}")

    def test_permutation_conversion_snapshot_and_trap(self):
        module, wat = self.build("""
type Row is data = $Row { a: F32, b: F32, c: F32, d: F32 }
io shuffled (n: U32): #[U32] =>
  let rows = @array.fill 1 ($Row { a: -0.0, b: 2.0, c: F32.from_bits n, d: 4.0 })
  let out = @array.fill 8 0.0
  for r in rows:
    out := @simd.store self 0 (r.d, r.a, r.c, r.b)
    out := @simd.store self 4 (U32.to_f32 n, r.b, r.c, r.d)
  let result: #[U32] = #[]
  for x in out:
    result := self.push (F32.to_bits x)
  return result

io snapshot (n: U32): #[U32] =>
  let out = #[1.0, 2.0, 3.0, 4.0, 5.0]
  let old = out[0]
  out[0] := 9.0
  let value = fork out:
    out := @simd.store self n (out[0], old, out[2], out[1])
    return F32.to_bits out[1]
  return #[value, F32.to_bits out[0], F32.to_bits out[1], F32.to_bits out[4]]
""")
        self.assertIn("f32.convert_i32_u", emitted_body(wat, "shuffled"))
        self.assertIn("v128.store", emitted_body(wat, "snapshot"))
        expected = [bits(4), NEG_ZERO, PAYLOAD, bits(2), bits(PAYLOAD), bits(2), PAYLOAD, bits(4)]
        self.assertEqual(cli("run", module, "shuffled", str(PAYLOAD)), f"#{expected}")
        self.assertEqual(cli("run", module, "snapshot", "1"), f"#{[bits(i) for i in (9, 9, 2, 5)]}")
        cli("run", module, "snapshot", "2", status=3)

    def test_unit_quat_and_early_exit(self):
        module, wat = self.build("""
type Quat is data = $Quat { x: F32, y: F32, z: F32, w: F32 }
@[noinline]
func unit_quat (x: F32) -> (y: F32) -> (z: F32) -> (w: F32) =>
  let squared = x * x + y * y + z * z + w * w
  if squared == 1.0:
    return $Quat { x, y, z, w }
  if squared >= 1.17549435e-38 and is_finite squared:
    let ordinary = sqrt squared
    return $Quat { x: x / ordinary, y: y / ordinary, z: z / ordinary, w: w / ordinary }
  return $Quat { x: 0.0, y: 0.0, z: 0.0, w: 1.0 }

io quat (input: #[F32]): #[U32] =>
  let x = input[0]
  let y = input[1]
  let q = unit_quat x y (-0.0) 0.0
  return #[F32.to_bits q.x, F32.to_bits q.y, F32.to_bits q.z, F32.to_bits q.w]

io early (input: #[F32]): U32 =>
  let x = input[0]
  let y = input[1]
  let d = x * x + y * y
  if d <= 0.0 or not (is_finite d):
    return 0u32
  let length = sqrt d
  let u = x / length
  return F32.to_bits (u * u)
""")
        for name in ("unit_quat", "early"):
            code = emitted_body(wat, name)
            self.assertIn("f32.sqrt", code)
            self.assertIn("f32.div", code)
            self.assertNotIn("f32.const nan", code)
            self.assertNotIn("relaxed_madd", code)
        self.assertEqual(cli("run", module, "quat", "#[3.0, 4.0]"), f"#{[bits(.6), bits(.8), NEG_ZERO, 0]}")
        self.assertEqual(cli("run", module, "early", "#[2.0, 0.0]"), str(bits(1)))
        self.assertEqual(cli("run", module, "early", "#[1e38, 0.0]"), "0")

    def test_finite_max_abs_and_guarded_helper(self):
        module, wat = self.build("""
@[noinline]
func unit_scale (x: F32) -> (y: F32) -> (z: F32) =>
  if not (is_finite x and is_finite y and is_finite z):
    return 0.0
  return max (max (abs x) (abs y)) (abs z)

io direct (input: #[U32]): #[U32] =>
  let a = input[0]
  let b = input[1]
  let c = input[2]
  let x = F32.from_bits a
  let y = F32.from_bits b
  let z = F32.from_bits c
  if not (is_finite x and is_finite y and is_finite z):
    return #[]
  let scale = max (abs x) (max (abs y) (abs z))
  if scale == 0.0:
    return #[]
  let sx = x / scale
  let sy = y / scale
  let sz = z / scale
  let length = sqrt (sx * sx + sy * sy + sz * sz)
  return #[F32.to_bits (sx / length), F32.to_bits (sy / length), F32.to_bits (sz / length)]

io helper (input: #[F32]): U32 =>
  let x = input[0]
  let y = input[1]
  let z = input[2]
  let scale = unit_scale x y z
  if scale == 0.0:
    return 0u32
  let sx = x / scale
  let sy = y / scale
  let sz = z / scale
  let length = sqrt (sx * sx + sy * sy + sz * sz)
  return F32.to_bits (sx / length)
""")
        for name in ("direct", "helper"):
            code = emitted_body(wat, name)
            self.assertIn("f32.div", code)
            self.assertNotIn("f32.const nan", code)
        for x in (1, 0x7F7FFFFF):
            self.assertEqual(cli("run", module, "direct", f"#[{x}, {NEG_ZERO}, 0]"),
                             f"#{[bits(1), NEG_ZERO, 0]}")
        for x in (0, INF, PAYLOAD):
            self.assertEqual(cli("run", module, "direct", f"#[{x}, 0, 0]"), "#[]")
        self.assertEqual(cli("run", module, "helper", "#[3.0, 4.0, 0.0]"), str(bits(.6)))

    def test_loop_exits_and_positive_scale(self):
        module, wat = self.build("""
io norm (input: #[U32]): #[U32] =>
  let out: #[U32] = #[]
  for raw in input:
    let x = F32.from_bits raw
    let y = 1.0
    if not (is_finite x):
      continue
    let scale = max (abs x) (abs y)
    if scale > 0.0:
      let sx = x / scale
      out := self.push (F32.to_bits (sx * 0.5))
  return out

io roots (input: #[U32]): #[U32] =>
  let out: #[U32] = #[]
  for raw in input:
    let x = F32.from_bits raw
    if not (x >= 0.0 and is_finite x):
      break
    out := self.push (F32.to_bits (sqrt x))
  return out
""")
        for name, op in (("norm", "f32.div"), ("roots", "f32.sqrt")):
            code = emitted_body(wat, name)
            self.assertIn(op, code)
            self.assertNotIn("f32.const nan", code)
        values = f"#{[NEG_ZERO, bits(4), INF, PAYLOAD, bits(-2)]}"
        self.assertEqual(cli("run", module, "norm", values), f"#{[NEG_ZERO, bits(.5), bits(-.5)]}")
        self.assertEqual(cli("run", module, "roots", values), f"#{[NEG_ZERO, bits(2)]}")

    def test_ordered_clamp_join_and_loop(self):
        module, wat = self.build("""
io joined (raw: U32): U32 =>
  let x = F32.from_bits raw
  if x != x:
    return 7u32
  let y = if x < 0.0 then -1.0 else F32.clamp 0.0 1.0 x
  return F32.to_bits (y * 0.5)

io inverted (raw: U32): U32 =>
  let x = F32.from_bits raw
  let y = if not (x >= 0.0 and is_finite x) then 1.0 else sqrt x
  return F32.to_bits (y * 0.5)

io carried (n: U32): U32 =>
  let x = 1.0
  for i in 0..n:
    x := if i == 2 then -0.0 else x * 0.5
  return F32.to_bits (x * 0.5)
""")
        for name in ("joined", "inverted", "carried"):
            code = emitted_body(wat, name)
            self.assertIn("f32.mul", code)
            self.assertNotIn("f32.const nan", code)
        for raw, want in [(PAYLOAD, 7), (INF, bits(.5)), (bits(-2), bits(-.5)), (NEG_ZERO, NEG_ZERO)]:
            self.assertEqual(cli("run", module, "joined", str(raw)), str(want))
        for raw, want in [(PAYLOAD, bits(.5)), (INF, bits(.5)), (bits(4), bits(1)), (NEG_ZERO, NEG_ZERO)]:
            self.assertEqual(cli("run", module, "inverted", str(raw)), str(want))
        for n, want in [(0, bits(.5)), (2, bits(.125)), (4, NEG_ZERO)]:
            self.assertEqual(cli("run", module, "carried", str(n)), str(want))

    def test_unordered_overflow_and_missing_winner(self):
        module, wat = self.build("""
io unchecked (input: #[U32]): U32 =>
  let raw = input[0]
  let y = U32.to_f32 input[1]
  let z = U32.to_f32 input[2]
  let w = U32.to_f32 input[3]
  let x = F32.from_bits raw
  let scale = max (max (abs x) (abs y)) (max (abs z) (abs w))
  if scale == 0.0:
    return 0u32
  let sx = x / scale
  let sy = y / scale
  let sz = z / scale
  let sw = w / scale
  let length = sqrt (sx * sx + sy * sy + sz * sz + sw * sw)
  return F32.to_bits (sx / length)

io positive (raw: U32): U32 =>
  let x = F32.from_bits raw
  let y = 1.0
  let d = x * x + y * y
  if d > 0.0:
    return F32.to_bits (x / sqrt d)
  return 7u32

io missing (input: #[F32]): U32 =>
  let x = input[0]
  let y = input[1]
  if not (is_finite x and is_finite y):
    return 0u32
  let scale = max (abs x) (abs y)
  if scale == 0.0:
    return 0u32
  let sx = x / scale
  let length = sqrt (sx * sx)
  return F32.to_bits (sx / length)

io unordered (raw: U32): U32 =>
  let x = F32.from_bits raw
  if x < 0.0:
    return 7u32
  return F32.to_bits (sqrt x)

io overflow (raw: U32): U32 =>
  let x = F32.from_bits raw
  if not (is_finite x):
    return 7u32
  let d = x * x
  return F32.to_bits (d - d)

io escaped (input: #[U32]): U32 =>
  let raw = input[0]
  let n = input[1]
  let x = F32.from_bits raw
  for _ in 0..n:
    if not (is_finite x):
      break
  return F32.to_bits (x - x)
""")
        for name in ("unchecked", "positive", "missing", "unordered", "overflow", "escaped"):
            self.assertIn("f32.const nan", emitted_body(wat, name))
        for raw in (INF, PAYLOAD):
            self.assertEqual(cli("run", module, "unchecked", f"#[{raw}, 1, 1, 1]"), str(NAN))
            for n in ("0", "1"):
                self.assertEqual(cli("run", module, "escaped", f"#[{raw}, {n}]"), str(NAN))
        self.assertEqual(cli("run", module, "unordered", str(PAYLOAD)), str(NAN))
        self.assertEqual(cli("run", module, "overflow", str(bits(1e38))), str(NAN))
        self.assertEqual(cli("run", module, "positive", str(INF)), str(NAN))
        self.assertEqual(cli("run", module, "positive", str(bits(1e38))), "0")
        self.assertEqual(cli("run", module, "positive", str(NEG_ZERO)), str(NEG_ZERO))
        self.assertEqual(cli("run", module, "missing", "#[0.0, 1.0]"), str(NAN))
