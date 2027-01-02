"""Regression tests for fixed/frozen array entry_base LICM, --trust-owners generation reconstruction, and runtime flat-owner fast paths."""

import re
import subprocess
import tempfile
import unittest
from pathlib import Path

from support import COMPILER, ROOT, cli


def _extract_func(wat: str, pattern: str) -> str:
    matches = re.findall(rf"^  \(func \${pattern}.*?(?=^  \()", wat, re.M | re.S)
    if not matches:
        raise AssertionError(f"function matching {pattern!r} not found in WAT")
    return matches[0]


def _count_in_loop_param0_base_loads(body: str) -> int:
    depth = 0
    stack = []
    count = 0
    lines = body.splitlines()
    for i, line in enumerate(lines):
        s = line.strip()
        if s.startswith("loop"):
            stack.append(True)
            depth += 1
        elif s.startswith("block") or s.startswith("if"):
            stack.append(False)
        elif s.startswith("end"):
            if stack and stack.pop():
                depth -= 1
        if depth > 0 and "i32.load" in s and "offset=20480" in s:
            prev = lines[i - 1].strip() if i > 0 else ""
            if prev == "local.get 0":
                count += 1
    return count


class FixedRecordAndTrustGenTest(unittest.TestCase):
    def build_wat(self, name: str, source: str, *extra_args: str):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        sq = Path(tmp.name) / f"{name}.sq"
        wasm = Path(tmp.name) / f"{name}.wasm"
        sq.write_text(source)
        proc = subprocess.run(
            [
                COMPILER,
                "build-project",
                sq,
                wasm,
                "--std-root",
                ROOT / "std",
                "--prelude",
                ROOT / "std/prelude.sq",
                *extra_args,
            ],
            capture_output=True,
            text=True,
            timeout=60,
        )
        if proc.returncode != 0:
            raise AssertionError(f"build failed:\n{proc.stdout}\n{proc.stderr}")
        wat = subprocess.check_output(["wasm2wat", str(wasm)], text=True, timeout=30)
        return wasm, wat

    def test_fixed_state_entry_base_preserved_across_array_growing_calls(self):
        # `State` wraps `#[1; Box]` (fixed-length 1-element array).
        # Inside `drive`, every iteration calls `grow_other` (which grows a
        # separate dynamic array and mutates Area.table) while reading and
        # updating fields of `st`. `st`'s entry_base must hoist out of the loop!
        source = """
type Box is data = $Box { acc: U32, step: U32, buf: #[U32] }
type State is data = $State { inner: #[1; Box] }

func grow_other (own xs: #[U32]) -> (v: U32): #[U32] =>
  let a = xs.push v
  let b = a.push (v + 1)
  return b

func drive (st: State) -> (n: U32): U32 =>
  let tmp: #[U32] = #[0u32]
  let total = 0u32
  for i in 0u32..n:
    let b1 = st.inner[0]
    tmp := grow_other tmp (i + b1.step)
    let b2 = st.inner[0]
    total := self + b2.acc + b2.step + tmp.length
  return total

io run (n: U32): U32 =>
  let st = $State { inner: #[ $Box { acc: 5u32, step: 3u32, buf: #[1u32] } ] }
  return drive st n

io run2 (n: U32): U32 =>
  let st = $State { inner: #[ $Box { acc: 2u32, step: 4u32, buf: #[9u32] } ] }
  return drive st n
"""
        wasm, wat = self.build_wat("fixed_state", source, "--trust-owners", "--heap-mb", "512")
        drive_fn = _extract_func(wat, r"[^\s]*drive\b")
        self.assertEqual(_count_in_loop_param0_base_loads(drive_fn), 0, drive_fn)
        # For n=10: tmp.length after iter i is 1 + 2*(i+1) = 3,5,7,...,21 => sum = 120
        # plus 10 * (5 + 3) = 80 => 200
        self.assertEqual(cli("run", wasm, "run", "10"), "200")
        # For n=10, acc=2, step=4: 120 + 60 = 180
        self.assertEqual(cli("run", wasm, "run2", "10"), "180")

    def test_soundness_resizable_param_not_treated_as_fixed(self):
        # A resizable `#[U32]` parameter grown by a callee in a loop MUST NOT
        # have its entry_base/entry_length cached across the call.
        source = """
func push_two (own xs: #[U32]) -> (v: U32): #[U32] =>
  let a = xs.push v
  return a.push (v + 10)

func grow_param (own xs: #[U32]) -> (n: U32): U32 =>
  let acc = 0u32
  for i in 0u32..n:
    let before = xs.length
    xs := push_two xs i
    let after = xs.length
    acc := self + (after - before) + xs.at (after - 1)
  return acc

io run (n: U32): U32 => return grow_param #[1u32] n
io run2 (n: U32): U32 => return grow_param #[2u32, 3u32] n
"""
        for extra in (("--heap-mb", "512"), ("--heap-mb", "512", "--trust-owners")):
            wasm, _ = self.build_wat("resizable_sound", source, *extra)
            # For n=64: sum_{i=0..63} (2 + i + 10) = 64*12 + 64*63/2 = 768 + 2016 = 2784
            self.assertEqual(cli("run", wasm, "run", "64"), "2784")
            self.assertEqual(cli("run", wasm, "run2", "64"), "2784")

    def test_trust_owners_eliminates_sure_generation_loads_and_compact_loop_global(self):
        # Functions whose array generation parameters are stripped by `sure`
        # should not reload `offset=20492` under `--trust-owners` when
        # `free_persistent` is absent. Also check compact_small_array has no
        # in-loop `global.get 0` (owner_top).
        source = """
func bounce (xs: #[U32]) -> (k: U32): #[U32] =>
  let out = #[xs.length + k]
  for i in 0u32..k:
    let tmp = @array.fill 2048 i
    out := self.push (tmp.at 0)
  return out

func pair_sum (xs: #[U32]) -> (ys: #[U32]) -> (k: U32): U32 =>
  let a = bounce xs k
  let b = bounce ys k
  return a.length + b.length + a.at 0 + b.at 0

io run (k: U32): U32 => return pair_sum #[1u32, 2u32] #[3u32, 4u32, 5u32] k
io run2 (k: U32): U32 => return pair_sum #[9u32] #[8u32, 7u32] k
"""
        wasm, wat = self.build_wat("trust_gen", source, "--trust-owners", "--heap-mb", "512")
        self.assertNotIn("offset=20492", wat)
        if "runtime.compact_small_array" in wat:
            comp = _extract_func(wat, r"runtime\.compact_small_array\b")
            # Inside the scan loop, owner_top (global 0) must be cached in a local.
            depth = 0
            stack = []
            for line in comp.splitlines():
                s = line.strip()
                if s.startswith("loop"):
                    stack.append(True)
                    depth += 1
                elif s.startswith("block") or s.startswith("if"):
                    stack.append(False)
                elif s.startswith("end"):
                    if stack and stack.pop():
                        depth -= 1
                if depth > 0:
                    self.assertNotEqual(s, "global.get 0", comp)
        # a: len=4, a[0]=5; b: len=4, b[0]=6 => 4+4+5+6 = 19
        self.assertEqual(cli("run", wasm, "run", "3"), "19")
        # a: len=4, a[0]=4; b: len=4, b[0]=5 => 4+4+4+5 = 17
        self.assertEqual(cli("run", wasm, "run2", "3"), "17")


if __name__ == "__main__":
    unittest.main()
