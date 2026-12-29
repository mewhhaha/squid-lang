"""Finite field proofs must survive storage, without trusting arbitrary F32 bits."""

import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from support import COMPILER, ROOT, cli
from test_wave27_simd_float import f32_bits as bits
from test_wave28_streams_guards import emitted_body


NEG_ZERO = 0x80000000
MAX = 0x7F7FFFFF
NAN = 0x7FC00000
NONFINITE = (0xFFC12345, NAN, 0x7F800000, 0xFF800000)

TYPES = """
@[invariant(abs x <= 1.0, abs y <= 1.0, abs z <= 1.0, abs w <= 1.0)]
type UnitQuat is data = $UnitQuat { x: F32, y: F32, z: F32, w: F32 }

@[invariant(is_finite x, is_finite y and is_finite z)]
type FiniteVec3 is data = $FiniteVec3 { x: F32, y: F32, z: F32 }

@[invariant(x >= -100.0 and x <= 100.0)]
type Limited is data = $Limited { x: F32 }
"""

MATH = TYPES + """
@[noinline]
func dot (q: UnitQuat): F32 => q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w

@[noinline]
func product (a: UnitQuat) -> (b: UnitQuat): #[U32] =>
  let $UnitQuat { x, y, z, w } = a
  return #[F32.to_bits (w * b.x + x * b.w + y * b.z - z * b.y),
           F32.to_bits (w * b.y - x * b.z + y * b.w + z * b.x),
           F32.to_bits (w * b.z + x * b.y - y * b.x + z * b.w),
           F32.to_bits (w * b.w - x * b.x - y * b.y - z * b.z)]

@[noinline]
func rows (qs: #[UnitQuat]): #[U32] =>
  let out: #[U32] = #[]
  for i in 0..qs.length:
    let q = qs[i]
    out := self.push (F32.to_bits (qs[i].x * q.y + q.z * q.w))
  return out

@[noinline]
func total (qs: #[UnitQuat]): F32 =>
  let sum = 0.0
  for i in 0..qs.length:
    sum := sum + qs[i].x * qs[i].x
  return sum

@[noinline]
func proven (q: UnitQuat): UnitQuat =>
  let r = $UnitQuat { w: 1.0, x: q.y * 0.5, z: -0.0, y: -1.0 }
  r.w := q.x
  return r

@[noinline]
func blend (q: UnitQuat) -> (r: UnitQuat): F32 =>
  let cross = q.y * r.z - q.z * r.y
  let row = q.x * r.x + q.y * r.y + q.z * r.z + q.w * r.w
  return cross + (row - cross) * 0.5

io math (raw: U32): #[U32] =>
  let x = F32.from_bits raw
  let q = $UnitQuat { x, y: 0.5, z: 0.5, w: 0.5 }
  let r = proven q
  let qs = #[q, r]
  return #[F32.to_bits (dot q), F32.to_bits r.z, F32.to_bits (total qs), F32.to_bits (blend q r)]

io multiply (raw: U32): #[U32] =>
  let q = $UnitQuat { x: F32.from_bits raw, y: 0.5, z: 0.5, w: 0.5 }
  return product q q

io elements (raw: U32): #[U32] =>
  let q = $UnitQuat { x: F32.from_bits raw, y: 0.5, z: 0.5, w: 0.5 }
  return rows #[q, proven q]

@[noinline]
func rounded (v: FiniteVec3): #[U32] =>
  let lo = F32.min v.x v.y
  let hi = F32.max v.x v.z
  return #[F32.to_bits (floor v.x), F32.to_bits (ceil v.x), F32.to_bits (F32.trunc v.x),
           F32.to_bits (abs v.x), F32.to_bits (lo * 0.5), F32.to_bits (hi * 0.5)]

@[noinline]
func overflow (v: FiniteVec3): U32 => F32.to_bits (v.x * 2.0 - v.x * 2.0)

@[noinline]
func added (v: FiniteVec3): U32 =>
  let twice = v.x + v.y
  return F32.to_bits (twice - twice)

io finite (raw: U32): #[U32] =>
  let v = $FiniteVec3 { x: F32.from_bits raw, y: 0.0, z: 1.0 }
  return rounded v

io large (raw: U32): #[U32] =>
  let x = F32.from_bits raw
  let v = $FiniteVec3 { x, y: x, z: x }
  return #[overflow v, added v]

@[noinline]
func limited_math (a: Limited): F32 => a.x * a.x + a.x

io limited (raw: U32): U32 =>
  let a = $Limited { x: F32.from_bits raw }
  return F32.to_bits (limited_math a)
"""

WRITES = TYPES + """
type Outer is data = $Outer { inner: UnitQuat }

@[invariant(at < 4 and abs x <= 1.5, buf.length == count)]
type Mixed is data = $Mixed { at: U32, x: F32, buf: #[U32], count: U32 }

func unit (): UnitQuat => $UnitQuat { x: 0.0, y: 0.0, z: 0.0, w: 1.0 }

io update (raw: U32): U32 =>
  let q = unit ()
  q.x := F32.from_bits raw
  return F32.to_bits q.x

io invalid (raw: U32): U32 =>
  let q = unit ()
  q.x := 2.0
  return raw

io divide (raw: U32): U32 =>
  let v = $FiniteVec3 { x: 1.0, y: 1.0, z: 1.0 }
  v.x := 0.0 / 0.0
  return raw

io nested (raw: U32): U32 =>
  let o = $Outer { inner: unit () }
  o.inner.x := F32.from_bits raw
  return F32.to_bits o.inner.x

io rollback (raw: U32): #[U32] =>
  let qs = #[unit (), unit ()]
  let during = fork qs:
    qs[1].y := F32.from_bits raw
    return F32.to_bits qs[1].y
  return #[during, F32.to_bits qs[1].y]

io rewritten (raw: U32): U32 =>
  let a = F32.from_bits raw
  let qs = @array.fill 16 ($UnitQuat { x: a, y: 0.0, z: 0.0, w: 0.0 })
  for i in 0..qs.length:
    let $UnitQuat { x, y, z, w } = qs[i]
    qs[i] := $UnitQuat { x: x + x, y: y + y, z: z + z, w: w + w }
  return F32.to_bits qs[0].x

io mixed (raw: U32): U32 =>
  let m = $Mixed { count: 4, buf: #[4, 5, 6, 7], x: F32.from_bits raw, at: 2 }
  return m.buf[m.at]

io index (at: U32): U32 =>
  let m = $Mixed { x: 1.0, at, buf: #[4, 5, 6, 7], count: 4 }
  return m.at

io rounded_bound (raw: U32): U32 =>
  let m = $Mixed { at: 2, count: 0, buf: #[], x: 2.0 }
  return raw

io clamped (raw: U32): U32 =>
  let x = F32.clamp (-1.0) 1.0 (F32.from_bits raw)
  let q = $UnitQuat { x, y: 0.0, z: 0.0, w: 1.0 }
  return F32.to_bits q.x
"""

SAMPLE = """
@[invariant(abs x <= 1.0)]
type Sample is data = $Sample { x: F32 }
"""

DECODE = 'import * as flat from "std/flat"\n' + SAMPLE + """
type Wrap is data = $Wrap { inner: Sample }

io single (raw: U32): U32 =>
  let sample: Maybe Sample = flat.decode #[raw]
  let $Just s = sample else: return 99
  return F32.to_bits s.x

io wire (raw: U32): U32 =>
  let sample: Maybe Sample = flat.decode_wire #[raw]
  let $Just s = sample else: return 99
  return F32.to_bits s.x

io batch (raw: U32): U32 =>
  let samples: Maybe #[Sample] = flat.decode_batch #[0, raw]
  let $Just xs = samples else: return 99
  return F32.to_bits xs[1].x

io nested (raw: U32): U32 =>
  let wrapped: Maybe Wrap = flat.decode #[raw]
  let $Just w = wrapped else: return 99
  return F32.to_bits w.inner.x
"""


class FiniteInvariants(unittest.TestCase):
    def setUp(self):
        work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.source = work / "entry.sq"
        self.module = work / "out.wasm"

    def compile(self, source, workers=1, *, strict=False):
        self.source.write_text(source)
        args = [COMPILER, "build-project", self.source, self.module, "--std-root", ROOT / "std",
                "--prelude", ROOT / "std/prelude.sq", "--frontend-workers", str(workers)]
        if not strict:
            args.append("--runtime-index-checks")
        return subprocess.run(args, capture_output=True, text=True, timeout=60)

    def strict_violation(self, source):
        result = self.compile(source, strict=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("array_bounds", result.stdout)
        self.assertIn("representation invariant", result.stdout)

    def build(self, source):
        outputs = []
        for workers in (1, 8):
            result = self.compile(source, workers)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            outputs.append(self.module.read_bytes())
        self.assertEqual(*outputs)
        return subprocess.check_output(["wasm2wat", "--enable-all", self.module],
                                       text=True, timeout=30)

    def traps(self, entry, words):
        for word in words:
            with self.subTest(entry=entry, word=hex(word)):
                cli("run", self.module, entry, str(word), status=3)

    def expect(self, entry, word, expected):
        value = cli("run", self.module, entry, str(word))
        if isinstance(expected, list):
            expected = f"#{expected}"
        self.assertEqual(value, str(expected))

    def test_arithmetic(self):
        wat = self.build(MATH)
        for name in ("dot", "product", "rows", "total", "proven", "rounded", "limited_math", "blend"):
            code = emitted_body(wat, name)
            self.assertIn("f32.mul", code, name)
            self.assertNotIn("f32.const nan", code, name)
        for name in ("overflow", "added"):
            self.assertIn("f32.const nan", emitted_body(wat, name))
        self.assertNotRegex(emitted_body(wat, "proven"), r"f32\.(abs|le|ge)\b")
        self.expect("math", bits(.5), [bits(1), NEG_ZERO, bits(.3125), bits(.1875)])
        self.expect("multiply", bits(.5), [bits(.5)] * 3 + [bits(-.5)])
        self.expect("elements", bits(.5), [bits(.5), bits(-.25)])
        self.expect("finite", bits(-1.25), list(map(bits, [-2, -1, -1, 1.25, -.625, .5])))
        self.expect("large", MAX, [NAN, NAN])
        for x in (-100, 100):
            self.expect("limited", bits(x), bits(x * x + x))
        self.traps("limited", (*NONFINITE, bits(-100.1), bits(100.1)))
        self.traps("math", (*NONFINITE, bits(-1.0001), bits(1.0001)))
        self.traps("finite", NONFINITE)

    def test_updates_and_mixed_atoms(self):
        self.build(WRITES)
        for name in ("update", "nested", "rollback"):
            self.traps(name, (*NONFINITE, bits(2), bits(-2)))
        self.expect("update", NEG_ZERO, NEG_ZERO)
        self.expect("nested", bits(-1), bits(-1))
        self.expect("rollback", bits(.75), [bits(.75), 0])
        for name in ("invalid", "divide", "rounded_bound"):
            self.traps(name, [0])
        self.expect("rewritten", bits(.5), bits(1))
        self.traps("rewritten", [bits(.75)])
        self.expect("mixed", bits(1.5), 6)
        self.traps("mixed", (*NONFINITE, bits(1.5001)))
        self.traps("index", [4])
        # Prelude min/max select their second argument on unordered input.
        self.traps("clamped", [NAN])
        self.expect("clamped", MAX, bits(1))

    def test_boxed_cross_module(self):
        # Exceed the 32-word unboxed accumulator limit. The bounded field
        # is deliberately last, and the initializer uses a different order.
        fields = ", ".join(f"f{i}: F32" for i in range(32))
        values = ", ".join(f"f{i}: 0.0" for i in range(32))
        (self.source.parent / "wide.sq").write_text(f"""
const LIMIT: F32 = 1024.0
@[invariant(x >= -LIMIT and x <= LIMIT)]
pub type Wide is data = $Wide {{ {fields}, x: F32 }}

pub func wide (x: F32): Wide => $Wide {{ x, {values} }}
""")
        wat = self.build("""import { Wide, wide } from "./wide"
@[noinline]
func transform (v: Wide): F32 =>
  let $Wide { x } = v
  return x * v.x - v.x

io run (raw: U32): U32 => F32.to_bits (transform (wide (F32.from_bits raw)))
""")
        code = emitted_body(wat, "transform")
        self.assertIn("f32.mul", code)
        self.assertNotIn("f32.const nan", code)
        self.expect("run", bits(-1024), bits(1024 * 1025))
        self.traps("run", (*NONFINITE, bits(1025), bits(-1025)))

    def test_constant_projection_and_zero(self):
        declaration = """
const ZERO: F32 = 0.0
@[invariant(abs x <= ZERO)]
pub type Zero is data = $Zero { x: F32 }
pub const BAD = $Zero { x: 1.0 }
"""
        entry = """
io bad (n: U32): U32 => F32.to_bits BAD.x
io zero (raw: U32): U32 =>
  let z = $Zero { x: F32.from_bits raw }
  return F32.to_bits z.x
"""
        (self.source.parent / "zero.sq").write_text(declaration)
        for prefix in (declaration, 'import { Zero, BAD } from "./zero"\n'):
            with self.subTest(prefix=prefix):
                self.strict_violation(prefix + entry)
                wat = self.build(prefix + entry)
                self.assertIn("f32.le", emitted_body(wat, "zero"))
                self.traps("bad", [0])
                self.traps("zero", [1, NEG_ZERO + 1, NAN])
                self.expect("zero", NEG_ZERO, NEG_ZERO)

    def test_constant_arithmetic(self):
        zero = """@[invariant(abs x <= 0.0)]
pub type Zero is data = $Zero { x: F32 }
"""
        entry = "io run (n: U32): U32 => F32.to_bits BAD.x\n"
        named = zero + "pub const BAD = $Zero { x: A }\n"
        for expr in ("0.5 + 0.5", "2.0 * 0.5", "0.0 / 0.0", "1.0 / 0.0", "F32.sqrt (-1.0)"):
            scalar = f"pub const A: F32 = {expr}\n"
            direct = zero + f"pub const BAD = $Zero {{ x: {expr} }}\n"
            (self.source.parent / "scalar.sq").write_text(scalar)
            (self.source.parent / "record.sq").write_text(direct)
            for case, prefix in (
                ("direct", direct),
                ("local scalar", scalar + named),
                ("imported scalar", 'import { A } from "./scalar"\n' + named),
                ("imported record", 'import { Zero, BAD } from "./record"\n'),
            ):
                with self.subTest(expr=expr, case=case):
                    source = prefix + entry
                    self.strict_violation(source)
                    result = self.compile(source)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.traps("run", [0])

    def test_constant_float_operations(self):
        def source(expr):
            return f"""@[invariant(abs x <= 0.0)]
type Zero is data = $Zero {{ x: F32 }}
const VALUE = $Zero {{ x: {expr} }}
io run (n: U32): U32 => F32.to_bits VALUE.x
"""

        for expr in ("abs (-1.0)", "floor (-0.5)", "ceil 0.5", "trunc 1.5",
                     "U32.to_f32 1u32", "I32.to_f32 (-1i32)", "F32.min 1.0 2.0",
                     "max 0.0 1.0", "F32.max 0.0 (0.0 / 0.0)"):
            with self.subTest(expr=expr):
                self.strict_violation(source(expr))

        for expr, expected in (
            ("0.5 - 0.5", 0),
            # Rounding to binary32 after addition loses the low bit.
            ("(16777216.0 + 1.0) - 16777216.0", 0),
            ("I32.to_f32 (-1i32) + 1.0", 0),
            ("F32.min (0.0 / 0.0) (-0.0)", NEG_ZERO),
            ("max 0.0 (-0.0)", NEG_ZERO),
        ):
            with self.subTest(expr=expr):
                result = self.compile(source(expr), strict=True)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.expect("run", 0, expected)

    def test_constant_field_sources(self):
        (self.source.parent / "input.sq").write_text("pub const VALUE: F32 = 0.5\n")
        source = """
@[invariant(x >= 0.0 and x <= 1.0)]
type Positive is data = $Positive { x: F32 }
const BAD = $Positive { x: -VALUE }
io bad (n: U32): U32 => F32.to_bits BAD.x
"""
        for prefix in ("const VALUE: F32 = 0.5\n", 'import { VALUE } from "./input"\n'):
            with self.subTest(prefix=prefix):
                self.strict_violation(prefix + source)
                self.build(prefix + source)
                self.traps("bad", [0])
        for raw in ("0xffc12345u32", "0x7f800000u32", "0xff800000u32"):
            with self.subTest(raw=raw):
                self.strict_violation(f"""
@[invariant(is_finite x)]
type Finite is data = $Finite {{ x: F32 }}
const BAD = $Finite {{ x: F32.from_bits {raw} }}
io bad (n: U32): U32 => F32.to_bits BAD.x
""")

    def test_shared_field_requires_every_variant(self):
        wat = self.build("""
type Choice is data =
  | @[invariant(abs x <= 1.0)] $Small { x: F32 }
  | $Other { x: F32 }

@[noinline]
func difference (v: Choice): U32 => F32.to_bits (v.x - v.x)

io select (raw: U32): U32 =>
  let x = F32.from_bits raw
  let v = if raw == 0 then $Small { x } else $Other { x }
  return difference v
""")
        self.assertIn("f32.const nan", emitted_body(wat, "difference"))
        self.expect("select", 0x7F800000, NAN)

    def test_flat_inputs(self):
        self.build(DECODE)
        for name in ("single", "wire", "batch", "nested"):
            self.expect(name, NEG_ZERO, NEG_ZERO)
            self.expect(name, bits(1), bits(1))
            for word in (*NONFINITE, bits(1.0001), bits(-1.0001)):
                with self.subTest(entry=name, word=hex(word)):
                    self.expect(name, word, 99)

    def test_constructor_value_and_fields_builder(self):
        self.build(SAMPLE + """
io indirect (raw: U32): U32 =>
  let mk = $Sample
  let s = mk (F32.from_bits raw)
  return F32.to_bits s.x

io built (raw: U32): U32 =>
  let s: Sample = #for field in #fields Sample:
    return F32.from_bits raw
  return F32.to_bits s.x
""")
        for name in ("indirect", "built"):
            self.traps(name, (*NONFINITE, bits(2)))
            self.expect(name, NEG_ZERO, NEG_ZERO)
            self.expect(name, bits(.5), bits(.5))

    def test_alias_bounds(self):
        source = """
type Scalar = F32
type Alias = Scalar
const C: Scalar = 1.0
const D: Alias = 0.5
@[invariant(abs x <= C, y >= -D and y <= D)]
type Pair is data = $Pair { x: F32, y: F32 }
io run (raw: U32): U32 =>
  let p = $Pair { x: 1.0, y: F32.from_bits raw }
  return F32.to_bits p.y
"""
        result = self.compile(source, strict=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.expect("run", bits(-.5), bits(-.5))
        self.traps("run", [bits(.75)])
        result = self.compile("""
type Big = F64
const B: Big = 1.0
@[invariant(abs x <= B)]
type Bad is data = $Bad { x: F32 }
io run (n: U32): U32 => n
""")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("finite nonnegative F32 bound", result.stdout)

    def test_atom_capacity(self):
        for separator in (" and ", ", "):
            for count in (32, 33):
                with self.subTest(separator=separator, count=count):
                    facts = separator.join(f"is_finite x{i}" for i in range(count))
                    fields = ", ".join(f"x{i}: F32" for i in range(count))
                    values = ", ".join(f"x{i}: 0.0" for i in range(count - 1))
                    result = self.compile(f"""@[invariant({facts})]
type Many is data = $Many {{ {fields} }}
io run (raw: U32): U32 =>
  let m = $Many {{ {values}, x{count - 1}: F32.from_bits raw }}
  return F32.to_bits m.x{count - 1}
""")
                    if count == 32:
                        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                        self.expect("run", NEG_ZERO, NEG_ZERO)
                        self.traps("run", [NAN])
                    else:
                        self.assertNotEqual(result.returncode, 0)
                        self.assertIn("unsupported_attribute", result.stdout)

    def test_inward_check_elision(self):
        wat = self.build("""
@[invariant(abs x <= 1.5)]
type Bounded is data = $Bounded { x: F32 }
@[invariant(x >= 0.0 and x <= 1.0)]
type Positive is data = $Positive { x: F32 }
io inside (n: U32): U32 =>
  let b = $Bounded { x: 1.0 }
  return F32.to_bits b.x
io outside (n: U32): U32 =>
  let b = $Bounded { x: 1.75 }
  return F32.to_bits b.x
io negative (n: U32): U32 =>
  let p = $Positive { x: -0.5 }
  return F32.to_bits p.x
""")
        self.assertNotRegex(emitted_body(wat, "inside"), r"f32\.(abs|le|ge)\b")
        self.expect("inside", 0, bits(1))
        self.traps("outside", [0])
        self.traps("negative", [0])

    def test_rejections(self):
        for atom, reason in [
            ("abs x <= -1.0", "nonnegative"), ("abs x <= NaN", "finite"),
            ("abs x <= Inf", "finite"), ("abs x <= 1e39", "finite"),
            ("abs x <= 1.0f64", "finite"), ("x >= -1.0 and x <= 1e39", "finite"),
            ("is_finite u", "F32"), ("abs u <= 1.0", "F32"),
            ("x >= 5.0 and x <= 2.0", "lo <= hi"),
            ("x >= 1.0", "lo <= hi"), ("is_finite missing", "Unknown field"),
        ]:
            with self.subTest(atom=atom):
                proc = self.compile(f"""@[invariant({atom})]
type Bad is data = $Bad {{ x: F32, u: U32 }}
io run (n: U32): U32 => n
""")
                self.assertNotEqual(proc.returncode, 0)
                diag = json.loads(proc.stdout.splitlines()[0])
                self.assertEqual(diag["code"], "unsupported_attribute", diag)
                self.assertIn(reason, proc.stdout)

    def test_staged_constructor(self):
        proc = self.compile(TYPES + """
func make (x: F32): Limited => $Limited { x }
io run (n: U32): U32 =>
  let bad = #run (make 101.0)
  return F32.to_bits bad.x
""")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("invariant", proc.stdout)
