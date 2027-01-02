"""Regression tests for Area.table LICM, call-graph writes_table preservation, and --trust-owners runtime fast paths."""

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


def _count_in_loop_table_loads(body: str) -> int:
    depth = 0
    stack = []
    count = 0
    for line in body.splitlines():
        s = line.strip()
        if s.startswith("loop"):
            stack.append(True)
            depth += 1
        elif s.startswith("block") or s.startswith("if"):
            stack.append(False)
        elif s.startswith("end"):
            if stack and stack.pop():
                depth -= 1
        if depth > 0 and "i32.load" in s and ("offset=20480" in s or "offset=20484" in s):
            count += 1
    return count


class OwnerHoistAndTrustTest(unittest.TestCase):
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

    def test_hoists_invariant_table_loads_across_non_table_writing_calls(self):
        # `helper` allocates a temporary stack record and writes its fields,
        # without touching Area.table. `scan` calls `helper` inside a loop while
        # indexing `xs` and `ys`; Area.table loads for `xs`/`ys` should hoist
        # out of the loop under --trust-owners.
        source = """
type Pair is data = $Pair { a: U32, b: U32 }

@[noinline]
func make_pair (x: U32) -> (y: U32): Pair =>
  return $Pair { a: x + 1, b: y + 2 }

@[noinline]
func scan (xs: #[U32]) -> (ys: #[U32]) -> (n: U32): U32 =>
  let sum = 0u32
  for i in 0u32..n:
    let a = if i < xs.length then xs[i] else 0u32
    let b = if i < ys.length then ys[i] else 0u32
    let p = make_pair a b
    sum := self + p.a + p.b
  return sum

io run (n: U32): U32 =>
  let xs = #[10u32, 20u32, 30u32, 40u32]
  let ys = #[1u32, 2u32, 3u32, 4u32]
  return scan xs ys n
"""
        wasm, wat = self.build_wat("hoist_call", source, "--trust-owners", "--heap-mb", "512")
        body = _extract_func(wat, r"[^\s]*scan\b")
        self.assertEqual(_count_in_loop_table_loads(body), 0, body)
        # sum_{i=0..3} ((xs[i]+1) + (ys[i]+2)) = (10+20+30+40) + (1+2+3+4) + 4*3 = 122
        self.assertEqual(cli("run", wasm, "run", "4"), "122")
        self.assertEqual(cli("run", wasm, "run", "0"), "0")

    def test_soundness_pop_helper_invalidates_table_facts(self):
        # Helper calls runtime.check / writes entry_length without growing.
        # Caller must NOT keep stale xs.length across the helper call.
        source = """
func pop_one (own xs: #[U32]): #[U32] =>
  return xs.truncate (xs.length - 1)

func drain (n: U32): U32 =>
  let xs = @array.fill n 7u32
  let b1 = xs.length
  xs := pop_one xs
  let a1 = xs.length
  xs := pop_one xs
  let a2 = xs.length
  return (b1 - a1) * 10 + (a1 - a2)

func drain_loop (n: U32): U32 =>
  let acc = 0u32
  for i in 0u32..n:
    let xs = @array.fill (i + 2) 7u32
    let before = xs.length
    xs := pop_one xs
    let after = xs.length
    acc := self + before - after
  return acc

io run (n: U32): U32 => return drain n + drain_loop n
"""
        for extra in (("--heap-mb", "512"), ("--heap-mb", "512", "--trust-owners")):
            wasm, _ = self.build_wat("pop_sound", source, *extra)
            # drain(10) = 1*10 + 1 = 11, drain_loop(10) = 10 => 21
            self.assertEqual(cli("run", wasm, "run", "10"), "21")

    def test_soundness_growing_array_in_loop_is_not_hoisted(self):
        # Pushing in a loop reallocates storage and updates entry_base/entry_length.
        # Ensure Area.table facts are properly invalidated and reads reflect new storage.
        source = """
@[noinline]
func grow_and_read (n: U32): U32 =>
  let xs: #[U32] = #[1u32]
  let acc = 0u32
  for i in 0u32..n:
    xs := self.push (i + 2)
    let len = xs.length
    if len > 0:
      acc := self + xs.at (len - 1) + xs.at 0
  return acc + xs.length

io run (n: U32): U32 => return grow_and_read n
"""
        for extra in (("--heap-mb", "512"), ("--heap-mb", "512", "--trust-owners")):
            wasm, _ = self.build_wat("grow_loop", source, *extra)
            # acc = sum_{i=0..255} ((i+2) + 1) = 256*255/2 + 256*3 = 32640 + 768 = 33408; + len 257 = 33665
            self.assertEqual(cli("run", wasm, "run", "256"), "33665")

    def test_trust_owners_drops_generation_bump_in_release_and_view_hoist(self):
        source = """
@[noinline]
func sum_view (v: &[U32]) -> (n: U32): U32 =>
  let acc = 0u32
  for i in 0u32..n:
    if i < v.length:
      acc := self + v[i]
  return acc

@[noinline]
func churn (n: U32): U32 =>
  let acc = 0u32
  for i in 0u32..n:
    let tmp = #[i, i + 1, i + 2, i + 3]
    acc := self + sum_view tmp[..] 4
  return acc

io run (n: U32): U32 => return churn n
"""
        wasm, wat = self.build_wat("trust_rel", source, "--trust-owners", "--heap-mb", "512")
        rel = _extract_func(wat, r"runtime\.release\b")
        # Under --trust-owners, runtime.release should not load/store entry_generation (offset=12).
        self.assertNotIn("offset=12", rel)
        churn_fn = _extract_func(wat, r"[^\s]*churn\b")
        self.assertNotIn("offset=20492", churn_fn)
        # sum_{i=0..9} (4*i + 6) = 4*45 + 60 = 240
        self.assertEqual(cli("run", wasm, "run", "10"), "240")

    def test_trust_owners_boxed_carry_tracing_soundness(self):
        # Exercises function_trace.goose under --trust-owners with tight memory budget.
        source = """
type Node is data =
  | $Leaf { xs: #[U32] }
  | $Pair { left: Node, right: Node }

@[noinline]
func build_and_sum (n: U32): U32 =>
  let cur: Node = $Leaf { xs: #[1u32, 2u32] }
  for i in 0u32..n:
    let scratch = @array.fill 2048 i
    let a = scratch.at 0
    let keep = #[a, a + 1]
    if i % 4 == 0:
      cur := $Leaf { xs: keep }
  return case cur of
    $Leaf { xs } => xs.at 0 + xs.at 1
    $Pair _ => 0u32

io run (n: U32): U32 => return build_and_sum n
"""
        wasm, _ = self.build_wat("trust_trace", source, "--trust-owners", "--stack-mb", "1", "--heap-mb", "1")
        # Last i with i % 4 == 0 for i in 0..40 is i=36 => keep=[36, 37] => 73
        self.assertEqual(cli("run", wasm, "run", "40"), "73")


if __name__ == "__main__":
    unittest.main()
