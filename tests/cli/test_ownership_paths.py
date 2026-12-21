"""Ownership transfers must agree with the paths the guest actually reads."""

import json
from pathlib import Path
import subprocess
import tempfile
import textwrap
import unittest

from support import COMPILER, ROOT, cli

FIXTURES = ROOT / "compiler-goose/tests/fixtures"
SOURCE = (FIXTURES / "ownership_paths.sq").read_text()
GUARDS = (FIXTURES / "ownership_guards.sq").read_text()
FIELD_RANGES = (FIXTURES / "ownership_field_ranges.sq").read_text()
MULTIPLE = (FIXTURES / "ownership_multiple.sq").read_text()
RANGES = (FIXTURES / "ownership_ranges.sq").read_text()


class OwnershipPaths(unittest.TestCase):
    def setUp(self):
        self.work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.module = self.work / "paths.wasm"

    def compile(self, source, rejected=None, prelude=None):
        path = self.work / "entry.sq"
        path.write_text(source)
        policy = "--require-index-proofs"
        if rejected:
            policy = "--runtime-index-checks"
        result = subprocess.run(
            [COMPILER, "build-project", path, self.module, "--std-root", ROOT / "std",
             "--prelude", prelude or ROOT / "std/prelude.sq", policy],
            capture_output=True, text=True, timeout=60)
        if rejected:
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(json.loads(result.stdout.splitlines()[0])["code"], rejected)
        else:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_guest(self):
        for borrow in ["&frame.events[..]", "frame.events"]:
            for order, tail in [("i != j", 21), ("i < j", 0)]:
                with self.subTest(borrow=borrow, order=order):
                    self.compile(SOURCE.replace("&frame.events[..]", borrow).replace("i != j", order))
                    self.assertEqual(cli("run", self.module, "run", "0"), f"#[12, 2, 2, 6, 20, {tail}]")
                    self.assertEqual(cli("run", self.module, "run", "1"), "#[12, 3, 1, 6, 0, 0]")

    def test_return_guards(self):
        for condition, left, right in [
            ("i == j", 20, 21), ("j == i", 20, 21),
            ("i >= j", 20, 0), ("i <= j", 0, 21),
            ("not (i != j)", 20, 21),
            ("(i <= j and j <= i)", 20, 21),
            ("@u32.eq i j", 20, 21),
        ]:
            with self.subTest(condition=condition):
                self.compile(GUARDS.replace("i == j", condition))
                for n, result in [(0, 0), (1, left), (4, right), (5, 0), (2, 0), (8, 0)]:
                    self.assertEqual(cli("run", self.module, "run", str(n)), str(result))

    def test_only_the_surviving_path_supplies_evidence(self):
        check = "if i >= grid.length or j >= grid.length or i == j: return 0"
        bounds = "if i >= grid.length or j >= grid.length: return 0\n  "
        for branch in [
            "if i != j:\n    let x = 1\n  else:\n    return 0",
            "if i == j: return 0",
            'if i == j: @panic "same row"',
        ]:
            self.compile(GUARDS.replace(check, bounds + branch))
        function, entry = GUARDS.split("\nio run", 1)
        before, body = function.split(check + "\n", 1)
        other = before + bounds + "if i == j:\n    return 0\n  else:\n"
        self.compile(other + textwrap.indent(body, "  ") + "\nio run" + entry)
        for transfer in ("continue", "break"):
            loop = before + bounds + f"for k in 0..1:\n    if i == j: {transfer}\n"
            self.compile(loop + textwrap.indent(body, "  ") + "  return 0\n\nio run" + entry)
            self.compile(loop + body + "\nio run" + entry, "aliased_update")
        for branch in [
            "if i == j and i == 0: return 0",
            "if i != j: return 0",
            "if i < j: return 0",
            "if i == j:\n    let x = 1",
            "if i == 0:\n    if i == j: return 0",
            "if i == j:\n    if i == 0: return 0",
            "if i == j: return 0\n  let j = i",
            "if i == j: return 0\n  j := i",
        ]:
            with self.subTest(branch=branch):
                self.compile(GUARDS.replace(check, bounds + branch), "aliased_update")

    def test_return_guard_resolves_the_operator(self):
        prelude = self.work / "prelude.sq"
        prelude.write_text((ROOT / "std/prelude.sq").read_text().replace(
            "pub const U32.eq = @u32.eq", "pub const U32.eq = @u32.ne"))
        self.compile(GUARDS, "aliased_update", prelude)
        self.compile(GUARDS.replace("i == j", "@u32.eq i j"), prelude=prelude)

    def test_disjoint_requires_evidence(self):
        for old, new in [
            ("i != j", "i <= j"),
            ("i != j", "i == j"),
            ("i != j", "(i != j or i == 0)"),
            ("let left = grid[i]", "let left = grid[j]"),
            ("let left = grid[i]", "let j = i\n    let left = grid[i]"),
            ("let grid: #[#[1; U32]] = #[#[11], #[12]]",
             "let row: #[1; U32] = #[11]\n  let grid = #[row, row]"),
            ("grid[j][0] := self + 3", "grid[i][0] := self + 3"),
            ("events[1] := 3", "events[0] := 3"),
            ("events[1] := self + 1", "events[0] := 9"),
            ("events[1] := self + 1", "events[n] := 9"),
            ("events[1] := self + 1", "events := self.push 4"),
            ("events[1] := self + 1", "let pair = (first, 3)\n  events[1] := 4"),
            ("events[1] := self + 1", "let all = events\n  events[1] := 4\n  let other = all[1]"),
            ("grid[j][0] := self + 3", "let j = i\n    grid[j][0] := 9"),
            ("&events[0..1]", "&events[0..2]"),
            ("events[1] := self + 1", "let rest = &events[1..]\n  events[1] := 4\n  let other = rest[0]"),
        ]:
            with self.subTest(change=new):
                self.assertIn(old, SOURCE)
                rejection = "aliased_update"
                if "push" in new:
                    rejection = "own_argument"
                self.compile(SOURCE.replace(old, new), rejection)

    def test_reads_of_a_record_field(self):
        self.compile(FIELD_RANGES)
        self.assertEqual(cli("run", self.module, "run", "7"), "128")
        for old, new, holder in [
            ("state.xs[2] := n", "state.xs[1] := n", "first"),
            ("state.xs[2] := self + 1", "state.xs[3] := 6", "last"),
            ("state.xs[0] := 42", "state.xs[4] := 42", "last"),
        ]:
            with self.subTest(change=new):
                self.compile(FIELD_RANGES.replace(old, new), "aliased_update")
                result = cli("check", self.work / "entry.sq", "--explain-proofs", "--json", status=1)
                self.assertIn(f"borrow held by `{holder}`", json.loads(result.splitlines()[0])["message"])
        self.compile(FIELD_RANGES.replace("state.n := 42", "state.xs := self.push 1"), "own_argument")

    def test_escaped_field_reader_does_not_restore_storage(self):
        prefix = FIELD_RANGES.split("  state.xs[2] := n")[0]
        source = prefix + """  let pair = (last, 1)
  if first.length < 2: return 0
  let a = first[1]
  state.xs[3] := n
  let (view, k) = pair
  if view.length == 0: return 0
  return a + view[0] + k
"""
        self.compile(source, "aliased_update")
        self.compile(source.replace("state.xs[3] := n",
                                    "if state.ys.length < 1: return 0\n  state.ys[0] := n"))

    def test_record_alias_across_sibling_update(self):
        prefix = FIELD_RANGES.split("  let last")[0]
        self.compile(prefix + """  let alias = state
  state.n := 42
  if first.length < 2: return 0
  let a = first[1]
  state.xs[3] := n
  if alias.xs.length < 5: return 0
  return a + alias.xs[3]
""", "aliased_update")

    def test_whole_field_blocks_an_indexed_write(self):
        for alias in ("state.xs", "&state.xs[..]"):
            with self.subTest(alias=alias):
                source = FIELD_RANGES.replace("&state.xs[3..]", alias)
                self.compile(source, "aliased_update")

    def test_loop_keeps_other_field_readers(self):
        prefix = FIELD_RANGES.split("  state.xs[2] := n")[0]
        source = prefix + """  for x in first:
    state.n := self + x
  if state.xs.length < 5 or last.length < 2: return 0
  state.xs[2] := n
  return state.n + last[0] + state.xs[2]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "48")
        self.compile(source.replace("state.xs[2] := n", "state.xs[3] := n"), "aliased_update")

    def test_multiple_readers(self):
        for source in [MULTIPLE, MULTIPLE.replace(
            "let first = &xs[0..2]\n  let last = &xs[3..5]",
            "let last = &xs[3..5]\n  let first = &xs[0..2]")]:
            self.compile(source)
            self.assertEqual(cli("run", self.module, "run", "7"), "128")

    def test_overlapping_reader_outlives_two_others(self):
        source = MULTIPLE.replace("let last =", "let middle = &xs[1..2]\n  let last =")
        source = source.replace("xs := self.push 1", "if middle.length == 0: return 0\n  xs := self.push middle[0]")
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "138")
        self.compile(source.replace("xs[3] := 53", "xs[1] := 53"), "aliased_update")

    def test_multiple_rows(self):
        source = """func edit (i: U32) -> (j: U32) -> (k: U32): U32 =>
  let grid: #[#[1; U32]] = #[#[11], #[12], #[13]]
  if i >= grid.length or j >= grid.length or k >= grid.length: return 0
  if i == k or j == k: return 1
  let left = grid[i]
  let right = grid[j]
  grid[k][0] := 6
  grid[k][0] := self + 3
  return left[0] + right[0] + grid[k][0]

io run (n: U32): U32 => edit 0 n 2
"""
        self.compile(source)
        for n, result in enumerate([31, 32, 1, 0]):
            self.assertEqual(cli("run", self.module, "run", str(n)), str(result))
        for condition in ["i == k", "j == k"]:
            self.compile(source.replace("i == k or j == k", condition), "aliased_update")

    def test_suffix_needs_a_strict_lower_write(self):
        source = RANGES.replace("&xs[lo..hi]", "&xs[lo..]")
        check = "i >= lo and i < hi"
        self.compile(source.replace(check, "i >= lo"))
        for condition in ["i > lo", "i == lo", "i < lo", "i < hi", check]:
            self.compile(source.replace(check, condition), "aliased_update")

    def test_each_live_reader_must_exclude_each_write(self):
        for old, new, holder in [
            ("xs[2] := n", "xs[1] := n", "first"),
            ("xs[2] := n", "xs[3] := n", "last"),
            ("xs[2] := self + 1", "xs[0] := 2", "first"),
            ("xs[2] := self + 1", "xs[4] := 2", "last"),
            ("xs[0] := 42", "xs[3] := 42", "last"),
        ]:
            with self.subTest(change=new):
                self.compile(MULTIPLE.replace(old, new), "aliased_update")
                result = cli("check", self.work / "entry.sq", "--explain-proofs", "--json", status=1)
                diag = json.loads(result.splitlines()[0])
                self.assertIn(f"borrow held by `{holder}`", diag["message"])
        self.compile(MULTIPLE.replace("xs[0] := 42", "xs := self.push 1"), "own_argument")

    def test_escaped_reader_prevents_restoration(self):
        source = """io run (n: U32): U32 =>
  let xs = #[10, 11, 12, 13, 14]
  let first = &xs[0..2]
  let last = &xs[3..5]
  let pair = (last, 1)
  if first.length < 2: return 0
  let a = first[1]
  xs[3] := n
  let (view, k) = pair
  if view.length == 0: return 0
  return a + view[0] + k
"""
        for write in ["", "  xs[2] := 7\n"]:
            self.compile(source.replace("  let pair", write + "  let pair"), "aliased_update")
            self.compile(source.replace("  let pair", write + "  let pair").replace(
                "xs[3] := n", "xs[2] := n"), "aliased_update")

    def test_explain_live_borrow_after_a_write(self):
        path = self.work / "overlap.sq"
        path.write_text(SOURCE.replace("events[1] := self + 1", "events[0] := 4"))
        result = cli("check", path, "--explain-proofs", "--json", status=1)
        diag = json.loads(result.splitlines()[0])
        self.assertEqual(diag["code"], "aliased_update")
        self.assertEqual(diag["origin_kind"], "borrowed")
        self.assertIn("borrow held by `first`", diag["message"])

    def test_variable_slice_guards(self):
        overlap = "i >= lo and i < hi"
        for condition, expected in [
            (overlap, [33, 1, 1, 33]),
            ("hi > i and lo <= i", [33, 1, 1, 33]),
            ("not (i < lo or i >= hi)", [33, 1, 1, 33]),
            ("i >= lo", [33, 1, 1, 1]),
            ("i < hi", [1, 1, 1, 33]),
            ("hi != i", [1, 1, 1, 33]),
        ]:
            with self.subTest(condition=condition):
                self.compile(RANGES.replace(overlap, condition))
                for i, result in enumerate(expected):
                    self.assertEqual(cli("run", self.module, "run", str(i)), str(result))
        before, body = RANGES.split("if " + overlap + ": return 1\n", 1)
        writes, entry = body.split("\nio run", 1)
        self.compile(before + "if i < lo or hi <= i:\n" + textwrap.indent(writes, "  ")
                     + "  return 1\n\nio run" + entry)

    def test_variable_slice_rejects_possible_overlap(self):
        for old, new in [
            ("i >= lo", "i > lo"),
            ("i < hi", "i < lo"),
            ("i >= lo and i < hi", "i == lo"),
            ("i >= lo and i < hi", "i != lo"),
            ("i >= lo and i < hi", "i == hi"),
            ("i >= lo and i < hi", "not (i < lo or i == lo)"),
            ("i >= lo and i < hi", "i >= lo and i < hi and i == 0"),
            ("let view", "i := lo\n  let view"),
            ("let view", "let hi = xs.length\n  let view"),
            ("xs[i] := self + 2", "xs[lo] := 2"),
            ("xs[i] := self + 2", "let i = lo\n  xs[i] := 2"),
        ]:
            with self.subTest(change=new):
                self.compile(RANGES.replace(old, new), "aliased_update")

    def test_slice_guard_uses_resolved_comparison(self):
        prelude = self.work / "prelude.sq"
        prelude.write_text((ROOT / "std/prelude.sq").read_text().replace(
            "pub const U32.ge = @u32.ge", "pub const U32.ge = @u32.gt"))
        self.compile(RANGES, "aliased_update", prelude)
        self.compile(RANGES.replace("i >= lo", "@u32.ge i lo").replace(
            "i >= xs.length", "@u32.ge i xs.length"), prelude=prelude)

    def test_exclusive_end_and_last_read(self):
        source = SOURCE.replace(
            "let first = &events[0..1]\n  events[1] := 3\n  events[1] := self + 1",
            "if n >= events.length: return #[]\n  let first = &events[0..n]\n  events[n] := 3\n  events[n] := self + 1",
        ).replace("let pushed = append", "events := self.push 1\n  let pushed = append")
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "1"), "#[12, 3, 1, 6, 0, 0]")
        self.assertEqual(cli("run", self.module, "run", "0"), "#[]")

    def test_loop_exits(self):
        source = SOURCE.replace("if event != 0:", "if event == 0: continue\n    if event == 3: break\n    if event != 0:")
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "0"), "#[12, 2, 2, 6, 20, 21]")
        self.assertEqual(cli("run", self.module, "run", "3"), "#[12, 1, 6, 6, 0, 0]")

    def test_loan_cannot_be_restored_early(self):
        self.compile(SOURCE.replace("return frame", "let n = pending.length\n  return frame"),
                     "own_argument")
        self.compile(SOURCE.replace("frame.history := self.push event", "frame.events[0] := event"),
                     "aliased_update")
        self.compile(SOURCE.replace("return #[total,", "return #[frame.events[0] + total,"), "aliased_update")

    def test_guard_does_not_consume_or_lend_the_payload(self):
        self.compile(SOURCE.replace("value: own Maybe", "value: Maybe"), "own_argument")
        self.compile(SOURCE.replace("rows.length > 0", "(rows.push 7).length > 0"), "own_argument")

    def test_comparison_resolves_to_a_primitive(self):
        prelude = self.work / "prelude.sq"
        prelude.write_text((ROOT / "std/prelude.sq").read_text().replace(
            "pub const U32.ne = @u32.ne", "pub const U32.ne = @u32.eq"))
        self.compile(SOURCE, "aliased_update", prelude)

    def test_effect_needs_an_owner_to_retain_data(self):
        source = """type Store is effect = { put: #[U32] -> Unit }
func send (items: #[U32]): Unit ! { Store } =>
  use Store.put items
  return ()
io run (): U32 => 0
"""
        self.compile(source, "kept_value")
        self.compile(source.replace("items: #[U32]", "items: own #[U32]"))
