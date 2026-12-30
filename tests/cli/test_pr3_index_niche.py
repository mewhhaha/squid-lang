"""Branded slot tables keep the length proof and use a single sentinel word."""

import re
import subprocess
import unittest

import test_index_proofs
import test_wave28_index_proofs
from support import cli
from test_codegen import named_body


SLOTS = """import * as index from "std/index"

@[noinline]
func lookup (values: #[n; U32]) -> (slots: #[n; Maybe (Index n)]) -> (k: Index n): U32 =>
  case slots[k] of
    $Just idx => values[idx]
    $Nothing => 0

func table (values: #[n; U32]) -> (p: U32): U32 =>
  let slots = index.empty_slots values
  let $Just k = index.checked values p else:
    return 0
  let $Just start = index.first values else:
    return 0
  slots[start] := index.last values
  return lookup values slots k

io run (p: U32): U32 =>
  let values: #[4; U32] = #[11, 22, 33, 44]
  return table values p
"""

WINDOW = """import * as index from "std/index"

func window (view: SizedView n U32) -> (p: U32): U32 =>
  let slots = index.empty_slots_view view
  for i in index.all_view view:
    slots[i] := index.checked_view view p
  let $Just k = index.checked_view view 0 else:
    return 0
  return case slots[k] of
    $Nothing => 0
    $Just i => view[i]

io run (p: U32): U32 =>
  let xs = #[13, 17, 19, 23, 29]
  let view = &xs[1..4]
  return @storage.with_indices view (func domain => window domain p)
"""

NAV = """import * as index from "std/index"

func read (values: #[n; U32]) -> (m: Maybe (Index n)): U32 =>
  case m of
    $Nothing => 0
    $Just i => values[i]

func navigate (values: own #[n; U32]) -> (p: U32): #[U32] =>
  let start = index.first values
  let end = index.last values
  let $Just i = index.checked values p else:
    return #[read values start, read values end]
  let before = read values (index.prev values i)
  let after = read values (index.next values i)
  let parent = read values (index.heap_parent values i)
  let left = read values (index.heap_left values i)
  let right = read values (index.heap_right values i)
  let $Just last = end else:
    return #[]
  let swapped = index.swap i last values
  return #[before, after, parent, left, right, swapped[i], swapped[last]]

io run (p: U32): #[U32] =>
  let xs: #[6; U32] = #[1, 2, 3, 4, 5, 6]
  return navigate xs p

io small (n: U32): #[U32] =>
  let xs = @array.fill (n & 1) 7u32
  return @storage.with_indices xs (func (own domain) => navigate domain 0)
"""

NESTED = """import * as index from "std/index"

func nested (values: #[n; U32]) -> (p: U32): U32 =>
  let slots: #[n; Maybe (Maybe (Index n))] = @array.fill (@storage.length values) $Nothing
  let $Just k = index.first values else:
    return 0
  if p != 0:
    slots[k] := $Just (index.checked values p)
  return case slots[k] of
    $Nothing => 10
    $Just $Nothing => 20
    $Just ($Just i) => values[i]

io run (p: U32): U32 =>
  let xs: #[3; U32] = #[7, 31, 47]
  return nested xs p
"""

# Exercise the exact carrier at the largest valid index without allocating
# an array of 2**32 - 1 elements. The outer Maybe needs a separate tag.
EDGE = """type Position = 0..=0xfffffffe
io run (p: U32): U32 =>
  let slots: #[Maybe (Maybe Position)] = @array.fill 3 $Nothing
  slots[1] := $Just $Nothing
  slots[2] := $Just ($Just 0xfffffffe)
  if p >= slots.length:
    return 30
  return case slots[p] of
    $Nothing => 10
    $Just $Nothing => 20
    $Just ($Just i) => i
"""


def show_program(shape, read, setup, argument):
    carrier = re.sub(r"\ba\b", "U32", shape)
    return f"""import * as index from "std/index"
type Show a is trait = {{ show: {shape} -> U32 }}
func show (value: {shape}): U32 where {{ Show a }} => Show.show value
func word (value: {carrier}): U32 =>
  {read}
const U32.Show: Show U32 = {{ show: word }}
io run (p: U32): U32 =>
  {setup}
  return show {argument}
"""


INDEX_SETUP = "let xs: #[3; U32] = #[11, 22, 33]"
DOMAIN_SETUP = """let x: 0..=10 = p & 7
  let m: Maybe (0..=10) = $Just x"""

TRAITS = """import { Eq } from "std/equality"
import { Hash } from "std/hash"
import { Ord } from "std/ord"
import { Format } from "std/text"
import * as text from "std/text"
import * as index from "std/index"

io run (p: U32): U32 =>
  let xs: #[3; U32] = #[11, 22, 33]
  let m = index.checked xs p
  let end = index.last xs
  let $Just i = m else:
    let none: Maybe U32 = $Nothing
    return if text.equal (Format.format m) "$Nothing" and (Ord.cmp m end).is_less and Hash.hash m == Hash.hash none then 9 else 99
  let $Just j = end else:
    return 99
  if not (Eq.eq i i and Eq.eq m ($Just i)):
    return 99
  if (Ord.cmp i j).is_less != (p < 2) or (Ord.cmp m end).is_equal != (p == 2):
    return 99
  if Hash.hash i != Hash.hash p or Hash.hash m != Hash.hash ($Just p):
    return 99
  if not (text.equal (Format.format i) (Format.format p) and text.equal (Format.format m) (Format.format ($Just p))):
    return 99
  return xs[i]
"""

FIXED = """import * as index from "std/index"
io run (p: U32): U32 =>
  let xs: #[3; U32] = #[11, p, 33]
  let [a, b, c] = index.all xs
  let [first, ..., last] = index.all xs
  return xs[a] + xs[b] + xs[c] + xs[first] + xs[last]
"""

BORROW = """import * as index from "std/index"
io run (p: U32): U32 =>
  let xs: #[1; #[U32]] = #[#[11, p]]
  let [row] = xs
  let $Just i = index.first xs else:
    return 0
  let ys = index.swap i i xs
  return row.length + ys[i].length
"""

ROLLBACK = """import * as index from "std/index"
io run (p: U32): #[U32] =>
  let xs: #[2; #[U32]] = #[#[11, p], #[22]]
  let [a, b] = index.all xs
  let during = fork xs:
    xs := index.swap a b self
    return xs[a].length
  let before = xs[a].length
  let ys = index.swap a b xs
  return #[during, before, ys[a].length, ys[b].length]
"""


def spark_program(element, source, item):
    return f"""import * as index from "std/index"
@[noinline]
func copy (ids: #[n; {element}]): #[{element}] =>
  return @spark #[i | i <- ids]
func total (xs: #[n; U32]): U32 =>
  let ids = copy {source}
  let sum = 0u32
  for i in ids:
    sum := self * 31 + {item}
  return sum
io run (p: U32): U32 =>
  let xs = @array.generate p (func i => i + 1)
  return @storage.with_indices xs (func domain => total domain)
"""


class IndexNiche(unittest.TestCase):
    setUp = test_index_proofs.IndexProofs.setUp
    compile = test_index_proofs.IndexProofs.compile
    # Builds with one and two frontend workers and compares the entire module.
    build = test_wave28_index_proofs.Wave28IndexProofs.build

    def wat(self):
        return subprocess.run(
            ["wasm2wat", "--enable-all", self.module], capture_output=True,
            text=True, timeout=30, check=True).stdout

    def guests(self, source, cases, **entries):
        modules = []
        entries["run"] = cases
        for runtime in (False, True):
            self.assertIn("index_dynamic=0 ", self.build(source, runtime))
            wat = self.wat()
            bodies = re.split(r"\n  (?=\(func )", wat)[1:]
            for body in bodies:
                if not body.startswith("(func $runtime."):
                    self.assertNotRegex(body, r"i32\.ge_u\s+if[^\n]*\n\s+unreachable")
            for entry, examples in entries.items():
                for arg, expected in examples:
                    self.assertEqual(cli("run", self.module, entry, str(arg)), str(expected))
            modules.append(wat)
        return modules

    def test_slot_layout(self):
        for wat in self.guests(SLOTS, [(0, 44), (1, 0), (3, 0), (4, 0), (0xffffffff, 0)]):
            fill = named_body(wat, "empty_slots")
            # Tie -1 to the stored local, excluding the allocator's own -1.
            self.assertRegex(fill, r"(?s)i32\.const -1\s+local\.set (\d+)\b.*?"
                                   r"local\.get \1\s+i32\.store\s+local\.get \d+\s+"
                                   r"i32\.const 4\s+i32\.add")
            self.assertRegex(fill, r"i32\.const 2\s+i32\.shl\s+local\.get \d+\s+"
                                   r"call \$runtime\.open_array")
            lookup = named_body(wat, "lookup")
            self.assertRegex(lookup, r"i32\.const 2\s+i32\.shl\s+i32\.add\s+i32\.load\s")
            # A Just-first match branches away on equality.
            self.assertRegex(lookup, r"i32\.const -1\s+i32\.eq\s+br_if")

    def test_window(self):
        for wat in self.guests(WINDOW, [(0, 17), (2, 23), (3, 0), (0xffffffff, 0)]):
            # A Nothing-first match branches to Just on inequality.
            self.assertRegex(named_body(wat, "window"), r"i32\.const -1\s+i32\.ne\s+br_if")

    def test_navigation(self):
        # Previous, next, parent, left, right, then both ends of the swap.
        cases = [
            (0, "#[0, 2, 0, 2, 3, 6, 1]"),
            (1, "#[1, 3, 1, 4, 5, 6, 2]"),
            (2, "#[2, 4, 1, 6, 0, 6, 3]"),
            (5, "#[5, 0, 3, 0, 0, 6, 6]"),
            (0x80000000, "#[1, 6]"),
            (0xfffffffe, "#[1, 6]"),
            (0xffffffff, "#[1, 6]"),
        ]
        small = [(0, "#[0, 0]"), (1, "#[0, 0, 0, 0, 0, 7, 7]")]
        for wat in self.guests(NAV, cases, small=small):
            # Guard against wrapped children before doubling the position.
            for name in ("heap_left", "heap_right"):
                body = named_body(wat, name)
                self.assertLess(body.index("i32.ge_u"), body.index("i32.shl"))

    def test_nested(self):
        for wat in self.guests(NESTED, [(0, 10), (1, 31), (2, 47), (0xffffffff, 20)]):
            self.assertRegex(named_body(wat, "nested"),
                             r"i32\.const 3\s+i32\.shl\s+(?:local\.set \d+\s+local\.get \d+\s+)?local\.get \d+\s+call \$runtime\.open_array")

    def test_maximum_payload(self):
        for wat in self.guests(EDGE, [(0, 10), (1, 20), (2, 0xfffffffe)]):
            self.assertNotRegex(named_body(wat, "run"), r"i32\.const -2\s+i32\.(?:eq|ne)\b")

    def test_index_stays_guest_only(self):
        message = self.compile("io bad (p: Maybe (Index 4)): U32 => 0\n", rejection="entry_type")
        self.assertIn("Index proofs cannot cross the host ABI", message)

    def test_incompatible_trait_lifts(self):
        for setup, first, last in [(INDEX_SETUP, 'index.checked xs p', 'index.last xs'),
                                   (DOMAIN_SETUP, 'm', '$Nothing')]:
            for shape, source, arg in [
                ("Maybe a", "value", f"({first})"),
                ("#[Maybe a]", "value[0]", f"#[{first}, {last}]"),
                ("{ x: Maybe a }", "value.x", f"{{ x: {first} }}"),
            ]:
                read = f"return case {source} of\n    $Nothing => 9\n    $Just x => x"
                if source == "value[0]":
                    read = "if value.length == 0: return 7\n  " + read
                with self.subTest(setup=setup, shape=shape):
                    self.compile(show_program(shape, read, setup, arg),
                                 rejection="missing_implementation")

    def test_array_carrier_stride(self):
        read = "if value.length < 2: return 7\n  return value[1]"
        self.guests(show_program("#[a]", read, INDEX_SETUP, "(index.all xs)"), [(0, 1)])
        self.guests(show_program("#[a]", read, "let xs: #[0..=100000] = #[1, 2]", "xs"), [(0, 2)])
        for hi in (10, 1000):
            setup = f"let xs: #[0..={hi}] = #[1, 2]"
            with self.subTest(hi=hi):
                self.compile(show_program("#[a]", read, setup, "xs"),
                             rejection="missing_implementation")

    def test_plain_product_lift(self):
        setup = INDEX_SETUP + "\n  let $Just i = index.last xs else:\n    return 99"
        read = "let (x, y) = value\n  return x + y"
        self.guests(show_program("(a, a)", read, setup, "(i, i)"), [(0, 4)])

    def test_standard_traits(self):
        for runtime in (False, True):
            self.build(TRAITS, runtime)
            for p, expected in enumerate((11, 22, 33, 9)):
                self.assertEqual(cli("run", self.module, "run", str(p)), str(expected))

    def test_destructured_indices(self):
        self.guests(FIXED, [(0, 88), (13, 101)])

    def test_swap_rollback(self):
        self.guests(ROLLBACK, [(5, "#[1, 2, 1, 2]")])

    def test_destructured_row_keeps_borrow(self):
        self.compile(BORROW, rejection="own_argument")

    def test_spark_lanes(self):
        # Inspect the copy loop itself. Generating the input also uses SIMD.
        control = spark_program("U32", "xs", "i")
        branded = spark_program("Index n", "(index.all xs)", "xs[i]")
        sizes = (0, 1, 3, 4, 17, 65)
        for runtime in (False, True):
            self.build(control, runtime)
            expected = [cli("run", self.module, "run", str(n)) for n in sizes]
            self.build(branded, runtime)
            self.assertEqual([cli("run", self.module, "run", str(n)) for n in sizes], expected)
            body = named_body(self.wat(), "copy")
            self.assertIn("v128.load", body)
            self.assertIn("v128.store", body)

    def test_spark_preserves_narrow_stride(self):
        for hi, bits in [(10, 8), (1000, 16)]:
            self.build(f"""type Small = 0..={hi}
@[noinline]
func copy (ids: #[Small]): #[Small] =>
  return @spark #[i | i <- ids]
io run (n: U32): U32 =>
  let xs: #[Small] = @array.fill n 7
  let sum = 0u32
  for x in copy xs:
    sum := self + x
  return sum
""", False)
            body = named_body(self.wat(), "copy")
            self.assertNotIn("v128.load", body)
            self.assertIn(f"i32.store{bits}", body)
            self.assertEqual(cli("run", self.module, "run", "17"), "119")
