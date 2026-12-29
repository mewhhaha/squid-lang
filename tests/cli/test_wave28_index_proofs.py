"""Wave 28-C. Execute both policies and check that workers agree byte for byte."""

import json
import platform
import re
import subprocess
import unittest

import test_index_proofs as reference
from support import COMPILER, ROOT, cli


CHECK = """func check_ok (ok: Bool): Unit =>
  if not ok: return @panic "bad"
  return ()
"""

ROWS = """type Span is data = $Span { start: U32, count: U32 }
func total (rows: own #[Span]) -> (buf: own #[U32]): U32 =>
  for row in rows:
    check_ok (row.start <= buf.length and row.count <= buf.length - row.start)
  let sum = 0u32
  for row in rows:
    for i in 0..row.count:
      sum := self + buf[row.start + i]
  return sum
io run (n: U32): U32 =>
  return total #[$Span {start: 0, count: 1}, $Span {start: n, count: 2}] #[3, 5, 7]
"""

GRID = """func adjacent (buf: #[U32]) -> (cell: U32) -> (width: U32): U32 =>
  let n = buf.length
  if cell >= n or width == 0 or width > n or n % width != 0: return 0
  let x = cell % width
  let sum = 0u32
  if x > 0: sum := self + buf[cell - 1]
  if x + 1 < width: sum := self + buf[cell + 1]
  if cell >= width: sum := self + buf[cell - width]
  if cell < n - width: sum := self + buf[cell + width]
  return sum
io run (cell: U32): U32 => adjacent #[1, 2, 4, 8, 16, 32] cell 3
"""


class Wave28IndexProofs(unittest.TestCase):
    setUp = reference.IndexProofs.setUp

    def bounds_traps(self):
        wat = subprocess.run(
            ["wasm2wat", "--enable-all", self.module], capture_output=True,
            text=True, timeout=30, check=True).stdout
        bodies = re.split(r"\n  (?=\(func )", wat)[1:]
        guest = [body for body in bodies if not body.startswith("(func $runtime.")]
        self.assertTrue(guest)
        # A slice checks ordering and the exclusive end together. A lone
        # gt_u also protects the allocation limit and must stay in the code.
        trap = r"i32\.(?:ge_u|gt_u\s+i32\.or)\s+if[^\n]*\n\s+unreachable"
        return sum(len(re.findall(trap, body)) for body in guest)

    def build(self, source, runtime, reject=False):
        entry = self.work / "entry.sq"
        entry.write_text(source)
        policy = "--require-index-proofs"
        if runtime:
            policy = "--runtime-index-checks"
        outputs = []
        for workers in (1, 2):
            result = subprocess.run(
                [COMPILER, "build-project", entry, self.module, "--std-root", ROOT / "std",
                 "--prelude", ROOT / "std/prelude.sq", policy, "--report-alloc",
                 "--frontend-workers", str(workers)],
                capture_output=True, text=True, timeout=30)
            if reject:
                self.assertNotEqual(result.returncode, 0)
                diag = json.loads(result.stdout.splitlines()[0])
                self.assertEqual(diag["code"], "index_proof_required", diag)
                outputs.append(diag)
            else:
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                outputs.append(self.module.read_bytes())
        self.assertEqual(outputs[0], outputs[1])
        return result.stderr

    def accepted(self, source, cases):
        for runtime in (False, True):
            with self.subTest(runtime=runtime):
                self.assertIn("index_dynamic=0 ", self.build(source, runtime))
                self.assertEqual(self.bounds_traps(), 0)
                for arg, expected in cases:
                    self.assertEqual(cli("run", self.module, "run", str(arg)), str(expected))

    def rejected(self, source, arg):
        self.build(source, False, reject=True)
        self.build(source, True)
        self.assertGreater(self.bounds_traps(), 0)
        cli("run", self.module, "run", str(arg), status=3)

    def test_normal_return_requires_true(self):
        source = """func demand (code: U32) -> (ok: Bool): Unit =>
  if not ok: return @panic "bad"
  return ()
func read (buf: #[U32]) -> (start: U32) -> (count: U32): U32 =>
  demand start (start <= buf.length and count <= buf.length - start)
  let sum = 0u32
  for k in 0..count:
    sum := self + buf[start + k]
  return sum
io run (n: U32): U32 => read #[2, 3, 5] n 2
"""
        self.accepted(source, [(0, 5), (1, 8)])
        cli("run", self.module, "run", "2", status=3)
        self.rejected(source.replace("if not ok:", "if not ok and code == 0:"), 2)

    def test_asserted_scan(self):
        self.accepted(CHECK + ROWS, [(0, 11), (1, 15)])
        self.rejected(CHECK.replace('return @panic "bad"', 'return ()') + ROWS, 2)
        for edit in ("rows[1] := $Span {start: 2, count: 2}", "buf := self.truncate 2"):
            with self.subTest(edit=edit):
                self.rejected(CHECK + ROWS.replace("let sum", edit + "\n  let sum"), 1)
        self.rejected(CHECK + ROWS.replace("    check_ok", "    if row.start == 2: continue\n    check_ok"), 2)
        # A wrapped end of 1 passes the weaker check even though the first offset traps.
        self.rejected(CHECK + ROWS.replace(
            "row.start <= buf.length and row.count <= buf.length - row.start",
            "row.start + row.count <= buf.length"), 0xffffffff)
        self.rejected(CHECK + ROWS.replace("let sum",
                      "rows := self.push ($Span {start: 3, count: 1})\n  let sum"), 1)

    def test_indexed_row_after_scan(self):
        indexed = ROWS.replace("for row in rows:\n    for i",
                               "for t in 0..rows.length:\n    let row = rows[t]\n    for i")
        source = CHECK + indexed
        self.accepted(source, [(0, 11), (1, 15)])
        self.accepted(indexed.replace(
            "check_ok (row.start <= buf.length and row.count <= buf.length - row.start)",
            "if row.start > buf.length or row.count > buf.length - row.start:\n      return 0"),
            [(1, 15), (2, 0)])
        for edit in ("rows[1] := $Span {start: 2, count: 2}", "buf := self.truncate 2"):
            with self.subTest(edit=edit):
                self.rejected(source.replace("let sum", edit + "\n  let sum"), 1)
        other = source.replace("let sum", "let other = Array.create rows.length ($Span {start: 3, count: 1})\n  let sum")
        self.rejected(other.replace("rows[t]", "other[t]"), 1)

    def test_projected_scan_slice(self):
        (self.work / "check.sq").write_text("pub " + CHECK)
        source = """import * as verify from "./check"
type Span is data = $Span { start: U32, count: U32 }
type Row is data = $Row { a: Span, b: Span }
type Frame is data = $Frame { rows: #[Row], buf: #[U32] }
func read (f: Frame): U32 =>
  for r in f.rows:
    verify.check_ok (r.a.count <= 8 and r.a.start <= f.buf.length and r.a.count <= f.buf.length - r.a.start)
  let buf = f.buf
  let sum = 0u32
  for r in f.rows:
    let part = &buf[r.a.start..r.a.start + r.a.count]
    for v in part:
      sum := self + v
  return sum
io run (n: U32): U32 =>
  let r = $Row {a: $Span {start: 1, count: n}, b: $Span {start: 2, count: n}}
  return read ($Frame {rows: #[r], buf: #[2, 3, 5]})
"""
        self.accepted(source, [(0, 0), (1, 3), (2, 8)])
        wrong = source.replace("buf[r.a.start..r.a.start", "buf[r.b.start..r.b.start")
        self.rejected(wrong, 2)

    def test_pop_and_child_merge(self):
        source = """func sift (n: U32) -> (count: U32) -> (left: U32): U32 =>
  if count == 0 or count > n: return 0
  let heap = Array.create n 0u32
  let target = Array.create n 7u32
  count := self - 1
  let moved = heap[count]
  if left >= count: return target[moved]
  let child = left
  if left + 1 < count:
    if n > 2: child := left + 1
  return target[heap[child]] + child
io run (n: U32): U32 => sift n n 1
"""
        self.accepted(source, [(0, 0), (1, 7), (3, 8), (4, 9)])
        self.rejected(source.replace("count == 0 or ", ""), 0)
        self.rejected(source.replace("if left + 1 < count:", "if n > 1:")
                      .replace("count := self - 1", "count := self - 0")
                      .replace("let moved = heap[count]", "let moved = heap[0]")
                      .replace("if n > 2:", "if n > 1:"), 2)
        self.rejected(source.replace(" or count > n", "").replace("sift n n 1", "sift n (n + 1) 1"), 3)

    def test_zero_seed_and_invalid_write(self):
        source = """io run (n: U32): U32 =>
  let heap = Array.create n 0u32
  let target = Array.create n 9u32
  if n == 0: return 0
  if n > 1: heap[0] := n - 1
  return target[heap[0]]
"""
        self.accepted(source, [(0, 0), (1, 9), (3, 9)])
        self.rejected(source.replace("  if n == 0: return 0\n", ""), 0)
        self.rejected(source.replace(":= n - 1", ":= n"), 2)

    def test_grid_edges(self):
        self.accepted(GRID, [(0, 10), (1, 21), (2, 34), (4, 42), (5, 20), (6, 0)])
        for test, cell in (("x > 0", 0), ("x + 1 < width", 5),
                           ("cell >= width", 0), ("cell < n - width", 4)):
            with self.subTest(test=test):
                self.rejected(GRID.replace("if " + test + ":", "if true:"), cell)
        self.rejected(GRID.replace(" or n % width != 0", "").replace("cell 3", "cell 4"), 5)
        self.rejected(GRID.replace(" or width > n or n % width != 0", "")
                      .replace("cell 3", "cell 7"), 0)

    def test_paired_directions(self):
        source = GRID[:GRID.index("  if x > 0")] + """  for dir in 0..4:
    let valid = if dir == 0 then x > 0 else if dir == 1 then x + 1 < width else if dir == 2 then cell >= width else cell < n - width
    if not valid: continue
    let next = if dir == 0 then cell - 1 else if dir == 1 then cell + 1 else if dir == 2 then cell - width else cell + width
    sum := self + buf[next]
  return sum
io run (cell: U32): U32 => adjacent #[1, 2, 4, 8, 16, 32] cell 3
"""
        self.accepted(source, [(0, 10), (1, 21), (5, 20)])
        self.rejected(source.replace("then cell - width", "then cell + width"), 5)

    def test_nonzero_range_cursor(self):
        source = """func walk (xs: #[U32]) -> (cursor: U32): U32 =>
  let end = xs.length
  let sum = 0u32
  for _ in cursor..end:
    let v = xs[cursor]
    if v == 0: break
    sum := self + v
    cursor := self + 1
  return sum
io run (n: U32): U32 => walk #[1, 2, 4, 8] n
"""
        self.accepted(source, [(0, 15), (1, 14), (3, 8), (4, 0), (0xffffffff, 0)])
        self.rejected(source.replace("self + 1", "self + 2"), 1)
        self.rejected(source.replace("cursor..end", "0..end"), 2)
        self.rejected(source.replace("    let v", "    if cursor == 1:\n      cursor := self + 3\n      continue\n    let v"), 1)

    def test_projected_cursor(self):
        source = """type State is data = $State { xs: #[U32] }
func walk (s: State) -> (cursor: U32): U32 =>
  let end = s.xs.length
  let sum = 0u32
  for _ in cursor..end:
    let v = s.xs[cursor]
    if v == 0: break
    sum := self + v
    cursor := self + 1
  return sum
io run (n: U32): U32 => walk ($State {xs: #[1, 2, 4, 0, 8]}) n
"""
        cases = [(1, 6), (3, 0), (4, 8), (5, 0)]
        self.accepted(source, cases)
        self.accepted(source.replace("s.xs[cursor]", "s.xs.at cursor"), cases)
        self.rejected(source.replace("cursor..end", "cursor..(end + 1)"), 4)

    def test_two_markers_and_reinsertion(self):
        source = """func lookup (n: U32) -> (pos: U32): U32 =>
  if n == 0 or pos >= n: return 0
  let values = Array.create n 23u32
  let slots = Array.create n n
  let closed = n + 1
  if n == 2: slots[0] := closed
  if n > 2: slots[0] := pos
  let slot = slots[0]
  if slot == closed: return 1
  let k = slot
  if k == n: k := pos
  return values[k]
io run (n: U32): U32 => lookup n 0
"""
        self.accepted(source, [(0, 0), (1, 23), (2, 1), (3, 23)])
        self.rejected(source.replace("  if slot == closed: return 1\n", ""), 2)
        self.rejected(source.replace("if k == n:", "if k == closed:"), 1)
        self.rejected(source.replace("k := pos", "k := n + 2"), 1)

    def test_bounded_countdown(self):
        source = """func pop (buf: #[U32]) -> (count: U32): U32 =>
  if count > buf.length: return 0
  let sum = 0u32
  for _ in 0..8:
    if count == 0: break
    count := self - 1
    sum := self + buf[count]
  return sum
io run (n: U32): U32 => pop #[1, 2, 4] n
"""
        self.accepted(source, [(0, 0), (2, 3), (3, 7), (4, 0)])
        self.rejected(source.replace("  if count > buf.length: return 0\n", ""), 4)
        self.rejected(source.replace("    if count == 0: break\n", ""), 0)

    def test_completed_comparison_read(self):
        # The comparison must retain its check. Once it succeeds the
        # stored ID is valid on every later iteration and at loop exit.
        source = """func probe (n: U32) -> (id: U32): U32 =>
  if n == 0: return 0
  let values = Array.create n 9u32
  let heap = Array.create n 0u32
  for _ in 0..2:
    if values[id] > 0 and n > 0:
      heap[0] := id
  return values[heap[0]]
io run (id: U32): U32 => probe 3 id
"""
        self.build(source, False, reject=True)
        self.assertIn("index_dynamic=1 ", self.build(source, True))
        self.assertEqual(self.bounds_traps(), 1)
        self.assertEqual(cli("run", self.module, "run", "2"), "9")
        cli("run", self.module, "run", "3", status=3)
        self.rejected(source.replace("values[id] > 0 and n > 0", "id > 0 or values[id] > 0"), 3)

    def test_last_matching_row(self):
        source = """type Frame is data = $Frame { rows: #[U32] }
func read (f: Frame) -> (limit: U32): U32 =>
  let count = f.rows.length
  let last = 0u32
  for i in 0..count:
    if f.rows[i] <= limit:
      last := i + 1
  let sum = 0u32
  for i in 0..last:
    sum := self + f.rows[i]
  return sum
io run (n: U32): U32 => read ($Frame {rows: #[3, 5, 7]}) n
"""
        self.accepted(source, [(0, 0), (3, 3), (6, 8), (7, 15)])
        self.rejected(source.replace("i + 1", "i + 2"), 7)

    def test_parallel_assertion_scan(self):
        # Exceed the 16K Core node fork threshold using independent
        # validation callers, with the asserting leaf in a separate unit.
        (self.work / "check.sq").write_text("pub " + CHECK)
        imports = []
        calls = []
        for i in range(10):
            imports.append(f'import * as p{i} from "./part{i}"')
            calls.append(f"p{i}.part n")
            part = 'import { check_ok } from "./check"\n' + ROWS.replace("io run", "pub func part")
            part += "".join(
                f"pub func sum{j} (xs: #[U32]): U32 =>\n"
                "  let sum = 0u32\n"
                "  for i in 0..xs.length:\n"
                "    sum := self + xs[i]\n"
                "  return sum\n" for j in range(110))
            (self.work / f"part{i}.sq").write_text(part)
        source = "\n".join(imports) + "\nio run (n: U32): U32 => " + " + ".join(calls) + "\n"
        stats = self.build(source, True)
        if platform.system() == "Linux":
            self.assertIn("budget=1 workers=2", stats)
        self.assertIn("index_dynamic=0 ", stats)
        self.assertEqual(self.bounds_traps(), 0)
        self.assertEqual(cli("run", self.module, "run", "1"), "150")

    def test_assertion_with_bound_result(self):
        source = """func verified (ok: Bool) -> (code: U32): U32 =>
  if not ok: return @panic "bad"
  return code
func read (xs: #[U32]) -> (i: U32): U32 =>
  let bonus = verified (i < xs.length) 5
  return xs[i] + bonus
io run (n: U32): U32 => read #[2, 4] n
"""
        self.accepted(source, [(0, 7), (1, 9)])
        self.rejected(source.replace('return @panic "bad"', 'return 0'), 2)
