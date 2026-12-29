"""Wave 27-C. Match strict decisions to the checks in the executed guest."""

import re
import subprocess
import unittest

import test_index_proofs as reference
from support import cli


class Wave27IndexProofs(unittest.TestCase):
    # The standard harness uses --require-index-proofs for strict mode.
    setUp = reference.IndexProofs.setUp
    compile = reference.IndexProofs.compile

    def bounds_traps(self):
        wat = subprocess.run(
            ["wasm2wat", "--enable-all", str(self.module)],
            check=True, text=True, capture_output=True, timeout=30,
        ).stdout
        bodies = re.split(r"\n  (?=\(func )", wat)[1:]
        guest = [body for body in bodies if not body.startswith("(func $runtime.")]
        self.assertTrue(guest)
        return sum(len(re.findall(r"i32\.ge_u\s+if[^\n]*\n\s+unreachable", body))
                   for body in guest)

    def accepted(self, source, cases):
        for runtime in (False, True):
            with self.subTest(runtime=runtime):
                self.assertIn("index_dynamic=0 ", self.compile(source, runtime=runtime))
                self.assertEqual(self.bounds_traps(), 0)
                for arg, expected in cases:
                    self.assertEqual(cli("run", self.module, "run", str(arg)), str(expected))

    def rejected(self, source, arg):
        self.compile(source, rejection="index_proof_required")
        self.compile(source, runtime=True)
        self.assertGreater(self.bounds_traps(), 0)
        cli("run", self.module, "run", str(arg), status=3)

    def test_fill_swap_and_branch(self):
        source = """io run (n: U32): U32 =>
  if n < 2: return 0
  let target = Array.create n 7u32
  let table = Array.create n 0xffffffffu32
  for i in 0..n:
    if i != 0:
      table[i] := i
  let saved = table[0]
  table[0] := table[1]
  table[1] := saved
  if n > 2:
    table[0] := n - 1
  let id = table[0]
  if id != 0xffffffff:
    return target[id]
  return 0
"""
        for op in ("!=", "<"):
            with self.subTest(op=op):
                self.accepted(source.replace("id !=", f"id {op}"), [(1, 0), (2, 7), (5, 7)])

    def test_missing_guard_wrong_marker_and_bad_write(self):
        source = """io run (n: U32): U32 =>
  if n == 0: return 0
  let target = Array.create n 7u32
  let table = Array.create n 0xffffffffu32
  let id = table[0]
  if id != 0xffffffff: return target[id]
  return 0
"""
        self.rejected(source.replace("if id != 0xffffffff: ", "").replace(
            "return target[id]\n  return 0", "return target[id]"), 3)
        self.rejected(source.replace("id != 0xffffffff", "id != 99"), 3)
        for write in ("table[0] := n", "if n == 3: table[0] := n",
                      "for i in 0..n:\n    table[i] := n\n    break"):
            with self.subTest(write=write):
                self.rejected(source.replace("let id =", write + "\n  let id ="), 3)

    def test_scan_growth_and_shrink(self):
        source = """func lookup (slots: &[U32]) -> (dense: own #[U32]): U32 =>
  for id in slots:
    if id != 0xffffffff and id >= dense.length: return 0
  dense := self.push 80
  dense := self.push 90
  let sum = 0u32
  for id in slots:
    if id != 0xffffffff:
      sum := self + dense[id]
  return sum

io run (id: U32): U32 =>
  let slots = #[0xffffffffu32, id]
  return lookup (&slots[..]) #[11, 22, 33]
"""
        for push in ("self.push", "@storage.push self"):
            with self.subTest(push=push):
                self.accepted(source.replace("self.push", push),
                              [(1, 22), (2, 33), (3, 0), (0xffffffff, 0)])
        self.rejected(source.replace("dense := self.push 90",
                                     "use last <- @storage.pop dense\n  use previous <- @storage.pop dense"), 2)
        for shrink in ("dense := self.truncate 1", "let (short, _) = dense.pop"):
            bad = source.replace("dense := self.push 80\n  dense := self.push 90", shrink)
            if "short" in shrink:
                bad = bad.replace("dense[id]", "short[id]")
            with self.subTest(shrink=shrink):
                self.rejected(bad, 2)
        self.rejected(source.replace("id != 0xffffffff and", "id != 7 and")
                      .replace("#[0xffffffffu32, id]", "#[0u32, id]"), 7)

    def test_common_domain_and_non_max_marker(self):
        source = """func read (slots: #[U32]) -> (values: #[U32]) -> (limit: U32): U32 =>
  if limit > values.length: return 0
  for id in slots:
    if id != 99 and id >= limit: return 0
  let sum = 0u32
  for id in slots:
    if id != 99: sum := self + values[id]
  return sum
io run (id: U32): U32 => read #[99, id] #[3, 6, 9] 2
"""
        self.accepted(source, [(0, 3), (1, 6), (2, 0), (99, 0)])
        self.rejected(source.replace("if id != 99: sum", "if id != 98: sum"), 1)

    def test_heap_parent_children_and_reverse_map(self):
        source = """func sift (n: U32) -> (count: U32): U32 =>
  if count == 0 or count > n: return 0
  let heap = Array.create n 0u32
  let pos_of = Array.create n 0xffffffffu32
  for i in 0..n:
    heap[i] := i
  let pos = count - 1
  for 0..32:
    if pos == 0: break
    let parent = (pos - 1) / 2
    let node = heap[parent]
    heap[pos] := node
    pos_of[node] := pos
    pos := parent
  let sum = 0u32
  for 0..32:
    let left = pos * 2 + 1
    if left >= count: break
    let right = left + 1
    let node = heap[left]
    sum := self + node
    if right < count:
      sum := self + heap[right]
    pos := left
  let slot = pos_of[0]
  if slot != 0xffffffff:
    sum := self + heap[slot]
  return sum
io run (n: U32): U32 => sift n n
"""
        for parent in ("(pos - 1) / 2", "(pos - 1) >> 1"):
            with self.subTest(parent=parent):
                self.accepted(source.replace("(pos - 1) / 2", parent),
                              [(0, 0), (1, 0), (4, 3), (7, 8)])

    def test_two_slot_markers(self):
        source = """io run (n: U32): U32 =>
  if n == 0: return 0
  let values = Array.create n 17u32
  let slots = Array.create n n
  let closed = n + 1
  if n == 2:
    slots[0] := closed
  if n > 2:
    slots[0] := 0
  let slot = slots[0]
  if slot == closed: return 1
  if slot == n: return 2
  return values[slot]
"""
        self.accepted(source, [(1, 2), (2, 1), (3, 17)])
        self.rejected(source.replace("  if slot == closed: return 1\n", ""), 2)
        self.rejected(source.replace("  if slot == n: return 2\n", ""), 1)

    def test_half_range_covers_both_children(self):
        source = """func children (heap: #[U32]) -> (pos: U32): U32 =>
  let end = heap.length
  if end == 0: return 0
  if pos >= (end - 1) / 2: return 0
  let left = pos * 2 + 1
  return heap[left] + heap[left + 1]
io run (pos: U32): U32 => children #[10, 20, 30, 40] pos
"""
        self.accepted(source, [(0, 50), (1, 0), (0x80000000, 0)])
        self.rejected(source.replace("(end - 1) / 2", "end / 2"), 1)

    def test_heap_underflow_and_unchecked_child(self):
        self.rejected("""io run (pos: U32): U32 =>
  let heap = #[1u32, 2, 3]
  if pos >= heap.length: return 0
  return heap[(pos - 1) / 2]
""", 0)
        self.rejected("""func child (xs: &[U8]) -> (pos: U32): U32 =>
  if pos >= xs.length: return 0
  return U8.to_u32 xs[pos * 2 + 1]
io run (pos: U32): U32 =>
  let xs = #[1u8, 2, 3]
  return child (&xs[..]) pos
""", 1)

    def test_checked_pair_and_wrapping_end(self):
        source = """func checked (xs: #[U32]) -> (start: U32) -> (count: U32): (U32, U32) =>
  if start > xs.length or count > xs.length - start:
    @panic "bad span"
  return (start, count)

func read (xs: #[U32]) -> (start: U32) -> (count: U32): U32 =>
  let (base, width) = checked xs start count
  let sum = 0u32
  for i in 0..width:
    sum := self + xs[base + i]
  return sum
io run (start: U32): U32 => read #[3, 5, 7, 11] start 2
"""
        self.accepted(source, [(0, 8), (1, 12), (2, 18)])
        self.rejected(source.replace("start > xs.length or count > xs.length - start",
                                     "start + count > xs.length"), 0xffffffff)
        self.rejected(source.replace('    @panic "bad span"', '    return (start, count)'), 3)
        self.rejected(source.replace("return (start, count)", "return (start, count + 1)"), 2)

    def test_extension_across_growing_loop(self):
        source = """func grow (out: own #[U32]) -> (value: U32): #[U32] =>
  out := @storage.push self value
  return out

func write (out: own #[U32]) -> (n: U32): U32 =>
  let base = out.length
  out := @storage.extend self #[1u32, 2, 3]
  for i in 0..n:
    out := grow self i
  out[base + 2] := n
  return out[base + 2] + out.length
io run (n: U32): U32 => write #[9] n
"""
        for step in ("grow self i", "self.push i"):
            with self.subTest(step=step):
                self.accepted(source.replace("grow self i", step), [(0, 4), (3, 10)])
        self.rejected(source.replace("grow self i", "self.truncate 1"), 1)
        # With zero iterations, popping before the extension leaves base + 2
        # exactly at the end. Only the extension's own invalidation may pass.
        self.rejected(source.replace("  out := @storage.extend",
                                     "  use removed <- @storage.pop out\n  out := @storage.extend"), 0)

    def test_two_sequential_streams(self):
        source = """func pad (count: U32) -> (out: own #[U32]): #[U32] =>
  for 0..count:
    out := self.push 0u32
  return out

func write (out: own #[U32]) -> (first: U32) -> (second: U32): U32 =>
  let base = out.length
  out := pad first self
  for i in 0..first:
    out[base + i] := 3
  out := pad second self
  let sum = 0u32
  for i in 0..second:
    out[base + first + i] := 5
    sum := self + out[base + first + i]
  return sum + out.length
io run (n: U32): U32 => write #[9] n 2
"""
        self.accepted(source, [(0, 13), (3, 16)])
        self.rejected(source.replace("for 0..count:", "for 1..count:"), 3)
        self.rejected(source.replace("out := pad second self", "out := self.reserve second"), 3)

    def test_combined_stream_width_must_not_wrap(self):
        source = """func pad (count: U32) -> (out: own #[U32]): #[U32] =>
  for 0..count:
    out := self.push 0u32
  return out

func reserve_rows (count: U32) -> (out: own #[U32]): #[U32] =>
  if count == 0: return out
  return pad count out

func write (out: own #[U32]) -> (first: U32) -> (second: U32): U32 =>
  let width = first + second
  if width < first: return 0
  let base = out.length
  out := reserve_rows width self
  for i in 0..second:
    out[base + first + i] := 5
  return out.length

io run (n: U32): U32 => write #[9] n 2
"""
        self.accepted(source, [(0, 3), (3, 6), (0xfffffffe, 0)])
        self.rejected(source.replace("  if width < first: return 0\n", ""), 0xfffffffe)
        self.rejected(source.replace("count == 0", "count == 5"), 3)

    def test_forwarded_span_predicate(self):
        source = """func fits (start: U32) -> (xs: #[U32]) -> (count: U32): Bool =>
  return start <= xs.length and count <= xs.length - start

func check (xs: #[U32]) -> (start: U32) -> (count: U32): Bool =>
  return fits start xs count

func read (xs: #[U32]) -> (start: U32) -> (count: U32): U32 =>
  if not (check xs start count): return 0
  let sum = 0u32
  for i in 0..count:
    sum := self + xs[start + i]
  return sum
io run (start: U32): U32 => read #[3, 5, 7] start 2
"""
        self.accepted(source, [(0, 8), (1, 12), (2, 0), (0xffffffff, 0)])
        self.rejected(source.replace("start <= xs.length and ", ""), 4)

    def test_fixed_width_and_disagreeing_exits(self):
        source = """func grow (out: own #[U32]) -> (n: U32): #[U32] =>
  out := self.push n
  return out.push 0u32

func write (out: own #[U32]) -> (n: U32): U32 =>
  let base = out.length
  out := grow self n
  out[base + 0] := 10
  out[base + 1] := n
  return out[base] + out[base + 1]
io run (n: U32): U32 => write #[42] n
"""
        self.accepted(source, [(0, 10), (7, 17)])
        self.rejected(source.replace("return out.push", "if n == 7: return out\n  return out.push"), 7)
        self.rejected(source.replace("base + 1", "base + 2"), 7)
