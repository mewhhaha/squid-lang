"""Regression tests for loop escape_min_slot cleanup, noteStoreToSlot combining, and remembered loop table facts."""

import re
import subprocess
import tempfile
import unittest
from pathlib import Path

from support import COMPILER, ROOT, cli


def _find_escape_global(wat: str) -> str:
    """Return the global index/name of `rt.escape_min_slot` (first mutable i32 initialized to -1)."""
    for m in re.finditer(r"\(global\s+(\(;(\d+);\)[^\)]*|\S+)\s+\(mut i32\)\s+\(i32\.const -1\)\)", wat):
        return m.group(2) if m.group(2) is not None else m.group(1)
    raise AssertionError("could not find escape_min_slot global in WAT")


def _extract_func(wat: str, pattern: str) -> str:
    matches = re.findall(rf"^  \(func \${pattern}.*?(?=^  \()", wat, re.M | re.S)
    if not matches:
        raise AssertionError(f"function matching {pattern!r} not found in WAT")
    return matches[0]


class LoopEscapeCleanupTest(unittest.TestCase):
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

    def test_non_allocating_loop_with_continue_and_many_exits_drops_escape_merges(self):
        # Use a loop with >8 returns/breaks and multiple continues where cleanup
        # relies on `removeExitMerges`.
        cases = "\n".join(
            f"    if v == {k}: return total + {k * 10}"
            for k in range(1, 13)
        )
        source = f"""
type Box is data = $Box {{ arr: #[U32] }}

@[noinline]
func scan_many (b: Box) -> (limit: U32): U32 =>
  let total = 0u32
  let n = b.arr.length
  let end = if n < limit then n else limit
  for i in 0u32..end:
    let v = b.arr.at i
    if v == 0: continue
    if v == 99:
      total := self + 1
      continue
{cases}
    if v == 77: break
    total := self + v
  return total

io run (tag: U32): U32 =>
  let xs: #[U32] = #[0u32, 20u32, 99u32, tag, 50u32]
  return scan_many ($Box {{ arr: xs }}) 10
"""
        for extra in ((), ("--trust-owners",)):
            wasm, wat = self.build_wat("many_exits", source, *extra)
            esc = _find_escape_global(wat)
            body = _extract_func(wat, r"(?:named|worker)\.scan_many\b")
            self.assertNotIn(f"global.get {esc}", body)
            self.assertNotIn(f"global.set {esc}", body)
            self.assertEqual(cli("run", wasm, "run", "1"), "31")
            self.assertEqual(cli("run", wasm, "run", "12"), "141")
            self.assertEqual(cli("run", wasm, "run", "77"), "21")
            self.assertEqual(cli("run", wasm, "run", "50"), "121")

    def test_nested_non_allocating_loops_with_continue_drop_escape_merges(self):
        source = """
@[noinline]
func nested_scan (xs: #[U32]) -> (ys: #[U32]): U32 =>
  let acc = 0u32
  for i in 0u32..xs.length:
    let a = xs.at i
    if a == 0: continue
    for j in 0u32..ys.length:
      let b = ys.at j
      if b == 0: continue
      if a + b == 100: return acc + 1000
      if a + b == 50: break
      acc := self + a + b
  return acc

io run (x: U32): U32 =>
  return nested_scan #[0u32, 10u32, x] #[0u32, 5u32, 40u32]
"""
        wasm, wat = self.build_wat("nested_clean", source)
        esc = _find_escape_global(wat)
        body = _extract_func(wat, r"(?:named|worker)\.nested_scan\b")
        self.assertNotIn(f"global.get {esc}", body)
        self.assertNotIn(f"global.set {esc}", body)
        # i=1(a=10): j=1(b=5) -> acc=15; j=2(b=40) -> break.
        # i=2(a=60): j=1(b=5) -> acc=80; j=2(b=40) -> return 80+1000=1080.
        self.assertEqual(cli("run", wasm, "run", "60"), "1080")
        # i=1(a=10): acc=15; i=2(a=2): +7 +42 = 64.
        self.assertEqual(cli("run", wasm, "run", "2"), "64")

    def test_soundness_allocating_after_continue_and_in_nested_loop(self):
        # Soundness check:
        # 1. Loop allocates AFTER a `continue` and escapes a fresh array into an outer
        #    owner on some iterations while releasing scratch on others.
        # 2. Outer loop has `continue` before an inner allocating loop.
        source = """
type Holder is data = $Holder { saved: #[U32] }

@[noinline]
func alloc_after_continue (n: U32): U32 =>
  let holder: #[Holder] = #[$Holder { saved: #[1u32, 2u32] }]
  let sum = 0u32
  for i in 0u32..n:
    if i % 3 == 0:
      let cur = holder.at 0
      sum := self + cur.saved.at 0
      continue
    let fresh = #[i + 10, i + 20, i + 30]
    if i % 5 == 1 and 0u32 < holder.length:
      holder[0] := $Holder { saved: fresh }
    sum := self + fresh.at 1
  let final_arr = (holder.at 0).saved
  return sum + final_arr.at 0 + final_arr.at 2

@[noinline]
func nested_alloc_after_continue (n: U32): U32 =>
  let holder: #[Holder] = #[$Holder { saved: #[7u32, 8u32] }]
  let total = 0u32
  for i in 0u32..n:
    if i == 0: continue
    for j in 0u32..3u32:
      if j == 1: continue
      let tmp = #[i * 10 + j, i * 10 + j + 1]
      if i == n - 1 and j == 2 and 0u32 < holder.length:
        holder[0] := $Holder { saved: tmp }
      total := self + tmp.at 0
  return total + (holder.at 0).saved.at 1

io run1 (n: U32): U32 => return alloc_after_continue n
io run2 (n: U32): U32 => return nested_alloc_after_continue n
"""
        # Expected values computed independently in Python:
        saved0, saved2, exp1 = 1, 2, 0
        for i in range(30):
            if i % 3 == 0:
                exp1 += saved0
                continue
            if i % 5 == 1:
                saved0, saved2 = i + 10, i + 30
            exp1 += i + 20
        exp1 += saved0 + saved2

        exp2 = sum(i * 10 + j for i in range(1, 20) for j in (0, 2)) + (19 * 10 + 2 + 1)

        for extra in (("--stack-mb", "1", "--heap-mb", "1"), ("--trust-owners", "--stack-mb", "1", "--heap-mb", "1")):
            wasm, _ = self.build_wat("sound_alloc", source, *extra)
            self.assertEqual(cli("run", wasm, "run1", "30"), str(exp1))
            self.assertEqual(cli("run", wasm, "run2", "20"), str(exp2))

    def test_note_store_to_slot_combines_multi_handle_checks(self):
        # Storing a 4-array record into an owned outer container should emit at most
        # one escape_min_slot merge check instead of 4 separate `if`s, while still
        # preserving newly allocated handles that escape into the outer container.
        source = """
type Quad is data = $Quad { a: #[U32], b: #[U32], c: #[U32], d: #[U32] }

@[noinline]
func store_quad (box: own #[Quad]) -> (k: U32): #[Quad] =>
  let fresh = #[k + 1, k + 2]
  if 0u32 < box.length:
    box[0] := $Quad { a: self.a, b: self.b, c: self.c, d: fresh }
  return box

io run (n: U32): U32 =>
  let box: #[Quad] = #[$Quad { a: #[1u32], b: #[2u32], c: #[3u32], d: #[4u32] }]
  for i in 0u32..n:
    box := store_quad self i
  let q = box.at 0
  return q.a.at 0 + q.b.at 0 + q.c.at 0 + q.d.at 0 + q.d.at 1
"""
        wasm, wat = self.build_wat("quad_store", source, "--trust-owners")
        esc = _find_escape_global(wat)
        body = _extract_func(wat, r"(?:part\.)?(?:named|worker)\.store_quad\b")
        # Only one escape_min_slot merge inside noteStoreToSlot (plus at most function epilogue/prologue if releasing).
        self.assertLessEqual(body.count(f"global.set {esc}"), 3)
        # a=1, b=2, c=3, d=[15, 16] => 1+2+3+15+16 = 37
        self.assertEqual(cli("run", wasm, "run", "15"), "37")

    def test_dead_escape_save_stripped_when_no_owner_or_stack_writes(self):
        # A callee that only mutates an existing array element in place never writes
        # owner_top or stack_pointer; the caller's releaseFrame and escape_min_slot
        # save/reset/merge should both be eliminated.
        source = """
@[noinline]
func bump_first (xs: own #[U32]) -> (delta: U32): #[U32] =>
  if 0u32 < xs.length:
    xs[0] := xs[0] + delta
  return xs

@[noinline]
func caller (xs: own #[U32]) -> (d: U32): (#[U32], U32) =>
  if d == 0: return (xs, 0u32)
  let out = bump_first xs d
  if d == 1:
    let v1 = out.at 0
    return (out, v1 + 100)
  out := bump_first self (d + 2)
  if d == 2:
    let v2 = out.at 0
    return (out, v2 + 200)
  out := bump_first self (d + 3)
  let v = out.at 0
  return (out, v)

io run (d: U32): U32 =>
  let (xs, v1) = caller #[10u32, 20u32] d
  let (_, v2) = caller xs (d + 1)
  return v1 + v2
"""
        wasm, wat = self.build_wat("dead_esc", source, "--trust-owners")
        esc = _find_escape_global(wat)
        body = _extract_func(wat, r"[^\s]*caller\b")
        self.assertNotIn(f"global.get {esc}", body)
        self.assertNotIn(f"global.set {esc}", body)
        # d=0: v1=0 (xs=[10]), then caller [10] 1 -> xs=[11], v2=111 => 111
        self.assertEqual(cli("run", wasm, "run", "0"), "111")
        # d=7: xs[0] = 10 + 7 + 9 + 10 = 36 (v1=36); then d=8: 36 + 8 + 10 + 11 = 65 (v2=65) => 101
        self.assertEqual(cli("run", wasm, "run", "7"), "101")

    def test_remembered_preserves_table_facts_across_storage_only_loop(self):
        # Writing elements of `dst` in a loop must not invalidate owner-table facts
        # for `src` (and must still produce exact results when `dst` aliases or grows).
        source = """
@[noinline]
func fill_from (src: #[U32]) -> (dst: own #[U32]): #[U32] =>
  let n = if src.length < dst.length then src.length else dst.length
  let s0 = if src.length > 0 then src.at 0 else 0u32
  for i in 0u32..n:
    if i < dst.length:
      dst[i] := src.at i + s0
  return dst

io run (n: U32): U32 =>
  let src = #[3u32, 4u32, 5u32, 6u32]
  let dst = @array.fill n 0u32
  let out = fill_from src dst
  let sum = 0u32
  for x in out:
    sum := self + x
  return sum
"""
        wasm, _ = self.build_wat("loop_table", source, "--trust-owners")
        self.assertEqual(cli("run", wasm, "run", "4"), "30")


if __name__ == "__main__":
    unittest.main()
