"""Ownership transfers must agree with the paths the guest actually reads."""

import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from support import COMPILER, ROOT, cli

SOURCE = (ROOT / "compiler-goose/tests/fixtures/ownership_paths.sq").read_text()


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

    def test_explain_live_borrow_after_a_write(self):
        path = self.work / "overlap.sq"
        path.write_text(SOURCE.replace("events[1] := self + 1", "events[0] := 4"))
        result = cli("check", path, "--explain-proofs", "--json", status=1)
        diag = json.loads(result.splitlines()[0])
        self.assertEqual(diag["code"], "aliased_update")
        self.assertEqual(diag["origin_kind"], "borrowed")
        self.assertIn("borrow held by `first`", diag["message"])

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
