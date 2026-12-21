"""Check both sides of index proofs, including the emitted guest code."""

import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from support import COMPILER, HERE, ROOT, cli

FIXTURES = ROOT / "compiler-goose/tests/fixtures"
PATHS = (FIXTURES / "index_proof_paths.sq").read_text()


class IndexProofs(unittest.TestCase):
    def setUp(self):
        self.work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.module = self.work / "out.wasm"

    def compile(self, source, runtime=False, rejection=None):
        entry = self.work / "entry.sq"
        entry.write_text(source)
        policy = "--require-index-proofs"
        if runtime:
            policy = "--runtime-index-checks"
        result = subprocess.run(
            [COMPILER, "build-project", entry, self.module, "--std-root", ROOT / "std",
             "--prelude", ROOT / "std/prelude.sq", policy, "--report-alloc"],
            capture_output=True, text=True, timeout=30)
        if rejection:
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(json.loads(result.stdout.splitlines()[0])["code"], rejection)
        else:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stderr

    def test_paths(self):
        self.compile(PATHS)
        for n, expected in [
            (0, [0, 0, 0, 0, 0, 0, 2, 0, 0]),
            (1, [1, 0, 0, 1, 0, 0, 4, 0, 1]),
            (3, [3, 0, 2, 1, 2, 6, 8, 3, 1]),
            (5, [3, 5, 2, 1, 2, 11, 12, 10, 1]),
            (11, [3, 5, 2, 1, 2, 58, 24, 55, 1]),
        ]:
            self.assertEqual(cli("run", self.module, "run", str(n)), "#" + str(expected))

    def test_missing_evidence(self):
        for old, new in [
            ("face.glyphs[mid]", "face.glyphs[high]"),
            ("found := k", "found := k + 1"),
            ("found != 4294967295", "found != 0"),
            ("ys := self.push", "if i != 0: ys := self.push"),
            ("i := self + 1", "i := self + 2"),
            ("b > xs.length", "b > 100"),
            ("(xs.length - 2) / 3", "(xs.length - 2) / 2"),
            ("2 + i * 3 + 2", "2 + i * 3 + 3"),
            ("then min rows xs[1] else 0", "then min rows xs[1] else 1"),
            ("result[3 +", "result[4 +"),
            ("  if xs.length > 10000: return 0\n", ""),
            ("triple xs (i * 3)", "triple xs (i * 3) + triple xs (i * 3 + 1)"),
            ("array.is_empty xs", "not (array.is_empty xs)"),
            ("xs.is_empty or", "xs.is_empty and"),
        ]:
            with self.subTest(change=new):
                self.assertEqual(PATHS.count(old), 1)
                self.compile(PATHS.replace(old, new), rejection="index_proof_required")

    def test_predicate_identity_and_replacement(self):
        self.compile("""func is_empty (xs: #[U32]): Bool => xs.length == 1
io run (xs: #[U32]): U32 =>
  if is_empty xs: return 0
  return xs[0]
""", rejection="index_proof_required")
        self.compile("""io run (xs: #[U32]) -> (ys: #[U32]): U32 =>
  let values = xs
  if values.is_empty: return 0
  values := ys
  return values[0]
""", rejection="index_proof_required")

    def test_saved_copy_count(self):
        source = """func append values -> (destination: own #[F32]): #[F32] =>
  let count = values.length
  for i in 0..count:
    destination := @storage.push self (values.at i)
  return destination

io run (xs: #[F32]): F32 =>
  if xs.length < 2: return 0.0
  let ys: #[F32] = #[]
  let out = append xs ys
  return out[1]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "#[10.0, 20.0]"), "20.0")
        self.compile(source.replace("values.length", "values.length / 2"),
                     rejection="index_proof_required")

    def test_guarded_packet_count(self):
        source = """io run (xs: #[U32]): U32 =>
  let plen = xs.length
  if plen < 2: return 0
  let count = xs[0]
  let rows = (plen - 2) / 2
  if count > rows: return 0
  let total = 0
  for i in count / 4 * 4..count:
    let at = 2 + i * 2
    total := self + xs[at] + xs[at + 1]
  return total
"""
        self.compile(source)
        for count, expected in [(0, "0"), (1, "7"), (2, "18"), (3, "0")]:
            result = cli("run", self.module, "run", f"#[{count}, 0, 3, 4, 5, 6]")
            self.assertEqual(result, expected)
        self.compile(source.replace("count > rows", "count > rows + 1"),
                     rejection="index_proof_required")

    def test_handler_can_grow_empty_capture(self):
        source = (HERE / "handler_collected_indices.sq").read_text()
        self.compile(source, rejection="index_proof_required")
        self.compile(source, runtime=True)
        self.assertEqual(cli("run", self.module, "run", "17"), "17")

    def test_sort_budget(self):
        source = (FIXTURES / "radix_indices.sq").read_text()
        self.compile(source)
        baseline = self.module.read_bytes()
        imports = "".join(f'import * as p{i} from "./pad{i}"\n' for i in range(64))
        for count in (1, 128):
            padding = "".join(f"pub const a{i} = {i}\n" for i in range(count))
            for i in range(64):
                (self.work / f"pad{i}.sq").write_text(padding)
            log = self.compile(imports + source, runtime=True)
            if count == 1:
                self.assertEqual(self.module.read_bytes(), baseline)
            else:
                self.assertIn("budget=1", log)
                self.assertIn("index_dynamic=0 ", log)
