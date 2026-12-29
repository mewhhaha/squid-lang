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


class IndexNiche(unittest.TestCase):
    setUp = test_index_proofs.IndexProofs.setUp
    compile = test_index_proofs.IndexProofs.compile
    # Builds with one and two frontend workers and compares the entire module.
    build = test_wave28_index_proofs.Wave28IndexProofs.build

    def guests(self, source, cases, **entries):
        modules = []
        entries["run"] = cases
        for runtime in (False, True):
            self.assertIn("index_dynamic=0 ", self.build(source, runtime))
            wat = subprocess.run(
                ["wasm2wat", "--enable-all", self.module], capture_output=True,
                text=True, timeout=30, check=True).stdout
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
                             r"i32\.const 3\s+i32\.shl\s+local\.get \d+\s+call \$runtime\.open_array")

    def test_maximum_payload(self):
        for wat in self.guests(EDGE, [(0, 10), (1, 20), (2, 0xfffffffe)]):
            self.assertNotRegex(named_body(wat, "run"), r"i32\.const -2\s+i32\.(?:eq|ne)\b")

    def test_index_stays_guest_only(self):
        message = self.compile("io bad (p: Maybe (Index 4)): U32 => 0\n", rejection="entry_type")
        self.assertIn("Index proofs cannot cross the host ABI", message)
