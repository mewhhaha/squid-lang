"""Non-escaping arrays use a pointer and a length, including after rebinding."""

from pathlib import Path
import re
import subprocess
import tempfile
import unittest

from support import COMPILER, ROOT, cli, generation_checks
from test_wave28_streams_guards import emitted_body


TYPES = """
type Vec3 is data = $Vec3 { x: U32, y: U32, z: U32 }
type Pair is data = $Pair { a: U32, b: U32 }
type Quad is data = $Quad { a: U32, b: U32, c: U32, d: U32 }
type Rows is data = $Rows { items: #[Pair] }
"""

FIXED = TYPES + """
@[inline]
func read_y (xs: #[Vec3]) -> (i: U32): U32 => xs[i].y

@[noinline]
func literal (x: U32): U32 =>
  let xs = #[$Vec3 { x, y: 2, z: 3 }, $Vec3 { x: 4, y: 5, z: 6 }]
  xs[0].y := self + x
  xs := @storage.swap self 0 1
  let y = read_y xs 1
  let view = &xs[..]
  return view[0].z * 100 + y * 10 + view[1].x

@[noinline]
func filled (i: U32): U32 =>
  let rows = @array.fill 16 ($Vec3 { x: 1, y: 2, z: 3 })
  rows[i].y := 10
  let sum = 0u32
  for row in rows:
    sum := self + row.x + row.y + row.z
  return sum

@[noinline]
func generated (bias: U32): U32 =>
  let rows = @array.generate 16 (func i => $Vec3 { x: i, y: bias + i, z: 9 })
  let sum = 0u32
  for i in 0..rows.length:
    sum := self + rows[i].x + rows[i].y + rows[i].z
  return sum

@[noinline]
func tuples (i: U32): U32 =>
  let xs = #[(1u32, 2u32), (3, 4)]
  let ys = @array.fill 16 (0u32, 7u32)
  let zs = @array.generate 16 (func j => (j, j + 1))
  let (a, b) = xs[i]
  let (c, d) = ys[i]
  let (e, f) = zs[i]
  return a + b + c + d + e + f

@[noinline]
func pair (i: U32): U32 =>
  let xs = @array.fill 8 ($Pair { a: 0, b: 7 })
  return xs[i].a + xs[i].b

@[noinline]
func choices (i: U32): U32 =>
  let xs: #[Maybe Pair] = @array.fill 8 ($Just ($Pair { a: 10, b: i }))
  xs[0] := $Nothing
  return case xs[i] of
    $Nothing => 0
    $Just p => p.a + p.b

io fixed (x: U32): #[U32] =>
  return #[literal x, filled x, generated x, tuples (x & 1), pair x, choices x]
"""

DYNAMIC = TYPES + """
@[noinline]
func scalar_fill (n: U32): U32 =>
  let a = @array.fill n 3u32
  let sum = a.length
  for i in 0..a.length:
    sum := self + a[i]
  return sum

@[noinline]
func scalar_generate (n: U32): U32 =>
  let a = @array.generate n (func i => i + n)
  let sum = @storage.length a
  for x in a:
    sum := self + x
  return sum

@[noinline]
func record_fill (n: U32): U32 =>
  let a = @array.fill n ($Quad { a: 0, b: 7, c: 1, d: 2 })
  let sum = a.length
  for i in 0..a.length:
    a[i].c := self + i
    sum := self + a[i].b + a[i].c
  return sum

@[noinline]
func record_generate (n: U32): U32 =>
  let a = @array.generate n (func i => $Quad { a: i, b: n, c: 1, d: 2 })
  let view = &a[..]
  let sum = view.length
  for x in view:
    sum := self + x.a + x.b + x.d
  return sum

@[noinline]
func local_rows (n: U32): U32 =>
  let rows = $Rows { items: @array.fill n ($Pair { a: 0, b: 7 }) }
  if n == 0: return rows.items.length
  rows.items[n - 1].a := n
  return rows.items[n - 1].a + rows.items[0].b + rows.items.length

io dynamic (n: U32): #[U32] =>
  return #[scalar_fill n, scalar_generate n, record_fill n, record_generate n, local_rows n]

io at_limit (i: U32): U32 =>
  let xs = @array.fill 4096 ($Quad { a: 0, b: 7, c: 1, d: 2 })
  return xs[i].b

io over_limit (i: U32): U32 =>
  let xs = @array.generate 4097 (func j => $Quad { a: j, b: 7, c: 1, d: 2 })
  return xs[i].a

io append_slice (n: U32): #[U32] =>
  let xs = @array.generate n (func i => i + 10)
  let middle = &xs[1..(n - 1)]
  let out = #[42u32]
  for x in middle:
    out := self.push x
  return out

io large (n: U32): U32 =>
  let sum = 0u32
  for i in 0..64:
    sum := self + scalar_fill (n + i)
  return sum

io scratch (n: U32): U32 =>
  let sum = 0u32
  for i in 0..2000:
    let a = @array.fill n i
    sum := self + a[n - 1]
  return sum
"""

BOUNDS = TYPES + """
io words (n: U32): U32 =>
  let xs = @array.fill n 9u32
  return xs.length

io quads (n: U32): U32 =>
  let xs = @array.generate n (func i => $Quad { a: 0, b: 1, c: 2, d: i })
  return @storage.length xs

io read_end (n: U32): U32 =>
  let a = @array.fill n 1u32
  return a[n]

io write_end (n: U32): U32 =>
  let a = @array.generate n (func i => i)
  a[n] := 2
  return a.length

io field_end (n: U32): U32 =>
  let a = @array.fill n ($Pair { a: 0, b: 7 })
  a[n].b := 3
  return a.length

io first (n: U32): U32 =>
  let xs = @array.generate n (func i => i + 1)
  return xs[0]

io subview (n: U32): U32 =>
  let a = @array.generate n (func i => i + 3)
  let v = &a[1..n]
  return v.length * 100 + v[0]

io lanes (n: U32): U32 =>
  let bytes = @array.fill n 1u8
  return @bytes.load_u32_le bytes 1

io empty_generator (n: U32): U32 =>
  let xs = @array.generate n (func i => 1u32 / i)
  return xs.length
"""

INVARIANTS = """
@[invariant(abs x <= 1.0)]
type Limited is data = $Limited { x: F32, y: U32 }

@[noinline]
func changed (raw: U32): U32 =>
  let xs = @array.fill 8 ($Limited { x: 0.0, y: 7 })
  xs[3].x := F32.from_bits raw
  return F32.to_bits xs[3].x

io update (raw: U32): U32 => changed raw

io invalid (n: U32): U32 =>
  let xs = @array.fill n ($Limited { x: 1.0, y: 3 })
  xs[0].x := 2.0
  return xs.length

io construct (raw: U32): U32 =>
  let xs = @array.generate 4 (func i => $Limited { x: F32.from_bits raw, y: i })
  return xs[2].y

io empty_fill (raw: U32): U32 =>
  let xs = @array.fill (raw & 1) ($Limited { x: F32.from_bits raw, y: 7 })
  return xs.length
"""

ESCAPES = TYPES + """
@[noinline]
func returned (n: U32): #[Pair] =>
  let xs = @array.fill n ($Pair { a: n, b: 7 })
  return xs

@[noinline]
func wrapped (n: U32): Rows =>
  let xs = @array.generate n (func i => $Pair { a: n, b: i })
  let rows = $Rows { items: xs }
  return rows

@[noinline]
func captured (n: U32): U32 =>
  let xs = @array.fill n 11u32
  let reader = func (i: U32): U32 => xs[i] + i
  return reader (n - 1)

@[noinline]
func nested (n: U32): U32 =>
  let rows = #[#[n], #[n + 1]]
  return rows[n & 1][0]

io escape (n: U32): #[U32] =>
  let xs = returned n
  let rows = wrapped n
  return #[xs[n - 1].a, xs[0].b, rows.items[n - 1].b, captured n, nested n]
"""

FORK = TYPES + """
io rollback (n: U32): #[U32] =>
  let xs = @array.generate n (func i => $Pair { a: i, b: 7 })
  let during = fork xs:
    xs[0].b := 99
    xs := @storage.swap self 0 1
    return xs[0].a * 100 + xs[1].b
  return #[during, xs[0].a, xs[0].b, xs[1].a, xs[1].b]
"""

TAIL = """
@[noinline]
func tail (n: U32) -> (k: U32) -> (sum: U32): U32 =>
  if k == 0: return sum
  let a = @array.fill n k
  return tail n (k - 1) (sum + a[n - 1])

@[noinline]
func tail_fixed (k: U32) -> (sum: U32): U32 =>
  if k == 0: return sum
  let a = @array.fill 256 k
  return tail_fixed (k - 1) (sum + a[255])

@[noinline]
func tail_generate (n: U32) -> (k: U32) -> (sum: U32): U32 =>
  if k == 0: return sum
  let a = @array.generate n (func i => k + i)
  return tail_generate n (k - 1) (sum + a[n - 1] - (n - 1))

@[noinline]
func carry (xs: own #[U32]) -> (k: U32): U32 =>
  if k == 0: return xs[15]
  let next = @array.fill 16 (xs[15] + 1)
  return carry (own next) (k - 1)

io tco (n: U32): U32 => tail n 10000 0
io constant (k: U32): U32 => tail_fixed k 0
io generated (n: U32): U32 => tail_generate n 10000 0
io owned (k: U32): U32 => carry (@array.fill 16 7u32) k
"""

FILLS = """
io repeated (n: U32): U32 =>
  let xs = @array.fill n 0x01010101u32
  return xs[n - 1]

io widths (n: U32): #[U32] =>
  let bytes = @array.fill n 0x7fu8
  let a = @array.fill n 0xababu16
  let b = @array.fill n 0x2727272727272727u64
  let c = @array.fill 16 0xffffffffu32
  let d = @array.fill n (F32.from_bits 0x80000000u32)
  return #[U8.to_u32 bytes[0], U16.to_u32 a[n - 1], U64.to_u32 b[n - 1], c[15], F32.to_bits d[n - 1]]
"""


class DirectArrays(unittest.TestCase):
    def build(self, source):
        work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        entry = work / "entry.sq"
        entry.write_text(source)
        self.module = work / "out.wasm"
        outputs = []
        for workers in (1, 8):
            result = subprocess.run(
                [COMPILER, "build-project", entry, self.module, "--std-root", ROOT / "std",
                 "--prelude", ROOT / "std/prelude.sq", "--runtime-index-checks", "--report-alloc",
                 "--stack-mb", "1", "--heap-mb", "4", "--frontend-workers", str(workers)],
                capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            if workers == 1:
                self.report = result.stderr
            outputs.append(self.module.read_bytes())
        self.assertEqual(*outputs)
        return subprocess.check_output(["wasm2wat", "--enable-all", self.module],
                                       text=True, timeout=30)

    def allocation(self, name, tier):
        pattern = rf"(?m)^alloc: {re.escape(name)}(?:@\d+|\.<expr>) \(\d+ B\) -> {tier} "
        self.assertRegex(self.report, pattern)

    def direct(self, wat, *names, opens=0):
        for name in names:
            with self.subTest(function=name):
                tier = "stack-direct"
                if opens:
                    tier = "direct"
                self.allocation(name, tier)
                body = emitted_body(wat, name)
                self.assertEqual(generation_checks(body), 0, body)
                self.assertNotRegex(body, r"call \$(?:check|runtime\.(?:open_heap|open|create))\b")
                self.assertEqual(body.count("call $runtime.open_array"), opens, body)

    def expect(self, entry, arg, result):
        expected = f"#{result}" if isinstance(result, list) else str(result)
        self.assertEqual(cli("run", self.module, entry, str(arg)), expected)

    def traps(self, entry, *args):
        for arg in args:
            with self.subTest(entry=entry, arg=arg):
                cli("run", self.module, entry, str(arg), status=3)

    def test_fixed_aggregates(self):
        wat = self.build(FIXED)
        self.direct(wat, "literal", "filled", "generated", "pair", "choices", opens=1)
        self.direct(wat, "tuples", opens=3)
        self.expect("fixed", 3, [653, 104, 432, 17, 7, 13])
        self.expect("fixed", 0, [620, 104, 384, 11, 7, 0])

    def test_fixed_aggregate_heap_spill(self):
        wat = self.build(TYPES + """
io fixed_large (n: U32): U32 =>
  let xs = @array.fill n 7u32
  let ys = @array.fill 4096 ($Quad { a: 1, b: n, c: 2, d: 3 })
  return xs[n - 1] + ys[4095].b

io fixed_small (n: U32): U32 =>
  let xs = @array.fill n 7u32
  let ys = @array.fill 100 ($Quad { a: 1, b: n, c: 2, d: 3 })
  return xs[n - 1] + ys[99].b

@[noinline]
func direct_record_escape (n: U32): Rows =>
  let rows = $Rows { items: @array.generate n (func i => $Pair { a: n, b: i }) }
  return rows

io call_escape (n: U32): U32 =>
  let rows = direct_record_escape n
  return rows.items[n - 1].b
""")
        self.direct(wat, "fixed_large", "fixed_small", opens=2)
        self.allocation("direct_record_escape", "runtime-heap")
        self.expect("fixed_large", 250000, 250007)
        self.expect("fixed_small", 262000, 262007)
        self.expect("call_escape", 17, 16)

    def test_boxed_snapshot_and_generator_scratch(self):
        # Plain data can stay unboxed through 32 words.
        fields = ", ".join(f"f{i}: U32" for i in range(33))
        values = ", ".join(f"f{i}: i + {i}" for i in range(33))
        wat = self.build(f"""
type Wide is data = $Wide {{ {fields} }}
@[noinline]
func boxed (n: U32): U32 =>
  let xs = @array.generate n (func i => $Wide {{ {values} }})
  let saved = xs[1]
  xs[1].f32 := 99
  xs := @storage.swap self 0 1
  let copies = @array.fill 3 saved
  let literal = #[xs[0], copies[2]]
  return saved.f32 + literal[0].f32 + literal[1].f32 + xs[n - 1].f31

io run (n: U32): U32 => boxed n

io traverse (n: U32): U32 =>
  let xs = @array.generate n (func i => $Wide {{ {values} }})
  let sum = 0u32
  for x in xs:
    sum := self + x.f0
  return sum

@[noinline]
func owner_rows (n: U32): #[Wide] =>
  let xs = @array.generate n (func i => $Wide {{ {values} }})
  return xs

io owner_traverse (n: U32): U32 =>
  let xs = owner_rows n
  let sum = 0u32
  for x in xs:
    sum := self + x.f0
  return sum

io carried (n: U32): U32 =>
  let xs = owner_rows n
  let last = xs[0]
  for x in xs:
    if x.f0 == n - 1: break
    if x.f0 % 2 == 0: continue
    last := x
  return last.f0
""")
        self.direct(wat, "boxed", opens=3)
        self.direct(wat, "traverse", opens=1)
        self.allocation("owner_rows", "runtime-heap")
        self.expect("run", 10000, 33 + 99 + 33 + 10030)
        self.expect("traverse", 10000, 49995000)
        self.expect("owner_traverse", 10000, 49995000)
        self.expect("carried", 10000, 9997)

    def test_outlined_generator_scratch(self):
        fields = ", ".join(f"f{i}: U32" for i in range(64))
        values = ", ".join(f"f{i}: i + 0" for i in range(64))
        self.build(f"""
type Wide is data = $Wide {{ {fields} }}
io outlined (n: U32): U32 =>
  let xs = @array.generate n (func i => $Wide {{ {values} }})
  return xs[n - 1].f63
""")
        self.allocation("outlined", "runtime-heap")
        self.expect("outlined", 10000, 9999)

    def test_self_tail_reclamation(self):
        self.build(TAIL)
        for n in (256, 4096):
            self.expect("tco", n, 50005000)
            self.expect("generated", n, 50005000)
        self.expect("constant", 10000, 50005000)
        self.expect("owned", 256, 263)

    def test_repeated_byte_fills(self):
        wat = self.build(FILLS)
        self.direct(wat, "repeated", opens=1)
        self.assertIn("memory.fill", emitted_body(wat, "repeated"))
        self.expect("repeated", 20000, 0x01010101)
        self.expect("widths", 17, [0x7F, 0xABAB, 0x27272727, 0xFFFFFFFF, 0x80000000])

    def test_dynamic_lengths_and_reclamation(self):
        wat = self.build(DYNAMIC)
        self.direct(wat, "at_limit", "scalar_fill", "scalar_generate", "record_fill",
                    "record_generate", "local_rows", "over_limit", opens=1)
        self.expect("at_limit", 4095, 7)
        self.expect("over_limit", 4096, 4096)
        self.assertEqual(emitted_body(wat, "append_slice").count("memory.copy"), 1)
        self.expect("append_slice", 2, [42])
        self.expect("append_slice", 6, [42, 11, 12, 13, 14])
        for n in (0, 1, 17, 1000, 16384, 16385, 20000):
            with self.subTest(n=n):
                indices = n * (n - 1) // 2
                rows = 0
                if n:
                    rows = 2 * n + 7
                self.expect("dynamic", n, [4 * n, indices + n * (n + 1), indices + 9 * n,
                                           indices + n * (n + 3), rows])
        # Each call uses over 2 MiB. Two unreleased blocks exceed the heap budget.
        n = 524289
        self.expect("large", n, 4 * (64 * n + sum(range(64))))
        self.expect("scratch", 4096, sum(range(2000)))

    def test_capacity_bounds_and_empty(self):
        self.build(BOUNDS)
        for n in (0, 1, 17, 1000, 20000):
            self.expect("words", n, n)
            self.expect("quads", n, n)
        self.traps("words", 0x10000000, 0x40000001)
        self.traps("quads", 0x04000000, 0x20000000)
        for entry in ("read_end", "write_end", "field_end"):
            self.traps(entry, 0, 1, 17, 20000)
        self.traps("first", 0)
        self.expect("first", 1, 1)
        self.traps("subview", 0, 1)
        self.expect("subview", 17, 1604)
        self.traps("lanes", 0, 3, 4)
        self.expect("lanes", 5, 0x01010101)
        self.expect("empty_generator", 0, 0)
        self.traps("empty_generator", 1)

    def test_invariants(self):
        wat = self.build(INVARIANTS)
        self.direct(wat, "changed", opens=1)
        self.expect("update", 0x3F800000, 0x3F800000)
        self.expect("construct", 0x3F800000, 2)
        for name in ("update", "construct", "empty_fill"):
            self.traps(name, 0x40000000, 0x7FC00000)
        self.traps("invalid", 17)

    def test_owner_fallback(self):
        wat = self.build(ESCAPES)
        for name in ("returned", "wrapped", "captured"):
            self.allocation(name, "runtime-heap")
            self.assertIn("call $runtime.open_array", emitted_body(wat, name), name)
        # Two row owners and one outer owner, even though no row escapes.
        self.assertEqual(emitted_body(wat, "nested").count("call $runtime.open_array"), 3)
        self.expect("escape", 17, [17, 7, 16, 27, 18])

    def test_fork_rollback(self):
        self.build(FORK)
        self.expect("rollback", 17, [199, 0, 7, 1, 7])
        self.expect("rollback", 20000, [199, 0, 7, 1, 7])
