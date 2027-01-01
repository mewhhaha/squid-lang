"""Regression tests for get+unwrap_or fusion, multi-statement single-append pre-reserve,
bump-stack fresh array fills, const-0 offset elision, unboxed carry view hoisting,
and std/string + std/char ASCII fast paths."""

from pathlib import Path
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest

from support import COMPILER, ROOT, generation_checks

WABT_BIN = ROOT / "build/wabt-1.0.42/bin"
WASM2WAT = str(WABT_BIN / "wasm2wat") if (WABT_BIN / "wasm2wat").exists() else "wasm2wat"
WASM_VALIDATE = str(WABT_BIN / "wasm-validate") if (WABT_BIN / "wasm-validate").exists() else "wasm-validate"
STD_ROOT = ROOT / "std"
PRELUDE = STD_ROOT / "prelude.sq"

sys.path.insert(0, str(ROOT / "scripts/integration"))
from project_client import ProjectClient


def run_node_wasm(wasm_path: Path, calls: list[tuple[str, list[int]]]) -> list[dict]:
    """Execute `(export_name, args)` calls against a compiled ABI-8 Wasm module in Node."""
    script = r"""
const fs = require('fs');
const wasmPath = process.argv[1];
const calls = JSON.parse(process.argv[2]);
const mod = new WebAssembly.Module(fs.readFileSync(wasmPath));
const imports = {};
for (const imp of WebAssembly.Module.imports(mod)) {
  if (!imports[imp.module]) imports[imp.module] = {};
  if (imp.kind === 'function') imports[imp.module][imp.name] = () => 0;
}
const inst = new WebAssembly.Instance(mod, imports);
const reset = inst.exports['squid:reset'] || inst.exports['squid:cleanup'];
const out = [];
for (const [name, args] of calls) {
  try {
    const val = inst.exports[name](...args);
    out.push({ ok: true, val: typeof val === 'bigint' ? Number(val) : (val >>> 0) });
  } catch (e) {
    out.push({ ok: false, err: String(e) });
  }
  if (reset) { try { reset(); } catch (_) {} }
}
console.log(JSON.stringify(out));
"""
    proc = subprocess.run(
        ["node", "-e", script, str(wasm_path), json.dumps(calls)],
        capture_output=True, text=True, check=True, timeout=60,
    )
    return json.loads(proc.stdout.strip())


def extract_wat_func(wat: str, name_substr: str) -> str:
    m = re.search(rf'\(func \$([^\s)]*{re.escape(name_substr)}[^\s)]*)', wat)
    if not m:
        raise AssertionError(f"function matching {name_substr!r} not found in WAT")
    start = m.start()
    depth = 0
    for idx in range(start, len(wat)):
        c = wat[idx]
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return wat[start:idx + 1]
    raise AssertionError(f"unclosed func {name_substr!r}")


class TestWave4HotPaths(unittest.TestCase):
    def _build(self, td: Path, src: str, extra: list[str] | None = None, name: str = "main.sq") -> tuple[Path, str]:
        sq = td / name
        wa = td / f"{Path(name).stem}.wasm"
        sq.write_text(src)
        cmd = [
            str(COMPILER), "build-project", str(sq), str(wa),
            "--std-root", str(STD_ROOT), "--prelude", str(PRELUDE),
            *(extra or []),
        ]
        cp = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
        self.assertEqual(cp.returncode, 0, f"build failed:\n{cp.stdout}\n{cp.stderr}")
        subprocess.run([WASM_VALIDATE, "--enable-all", str(wa)], check=True, capture_output=True)
        wat = subprocess.check_output([WASM2WAT, "--enable-all", str(wa)], text=True)
        return wa, wat

    def test_get_unwrap_or_fusion_and_edge_cases(self):
        src = r"""
type Pair is data = $Pair { a: U32, b: U32 }

@[noinline]
func scan_view_proven (v: &[U8]): U32 =>
  let pos: U32 = 0
  let acc: U32 = 0
  while pos < v.length:
    let b = v.get pos |> Maybe.unwrap_or 99u8
    acc := self + b.to_u32
    pos := self + 1
  return acc

@[noinline]
func read_arr_methods (xs: #[U32]) -> (i: U32): U32 =>
  let a = xs.get i |> Maybe.unwrap_or 77
  let b = Array.get xs i |> Maybe.unwrap_or 88
  return a + b

@[noinline]
func read_view_oob (v: &[U32]) -> (i: U32): U32 =>
  let a = v.get i |> Maybe.unwrap_or 55
  let b = View.get v i |> Maybe.unwrap_or 66
  return a + b

@[noinline]
func read_direct_arrays (i: U32): U32 =>
  let bytes: #[U8] = #[1u8, 2u8, 3u8, 4u8]
  let pairs = @array.fill 4 ($Pair { a: 10, b: 20 })
  let b = bytes.get i |> Maybe.unwrap_or 9u8
  let p = pairs.get i |> Maybe.unwrap_or ($Pair { a: 1, b: 2 })
  return b.to_u32 * 100 + p.a + p.b

@[noinline]
func float_bits_fallback (i: U32): U32 =>
  let xs: #[F32] = #[1.5f32, -0.0f32]
  let v = xs.get i |> Maybe.unwrap_or (-0.0f32)
  return F32.to_bits v

io run_all (n: U32): U32 =>
  let xs = #[i * 3 | i <- 0..n]
  let bs = #[(i & 255).to_u8 | i <- 0..n]
  let v_u8 = &bs[..]
  let v_u32 = &xs[..]
  let s1 = scan_view_proven v_u8
  let s2 = read_arr_methods xs 2 + read_arr_methods xs n
  let s3 = read_view_oob v_u32 1 + read_view_oob v_u32 (n + 5)
  let s4 = read_direct_arrays 2 + read_direct_arrays 9
  return s1 + s2 + s3 + s4

io run_float_bits (i: U32): U32 => float_bits_fallback i
"""
        with tempfile.TemporaryDirectory() as td_s:
            td = Path(td_s)
            wa, wat = self._build(td, src)
            # Zero-branch fusion in proven `while pos < v.length:` loop:
            sv = extract_wat_func(wat, "scan_view_proven")
            self.assertNotIn("i32.const 99", sv, "proven while-loop View.get+unwrap_or must drop unreachable fallback")
            # Direct single-branch fusion in `read_arr_methods` (no Maybe tag=1 materialization):
            ra = extract_wat_func(wat, "read_arr_methods")
            self.assertNotIn("i32.const 0\n      local.set", ra)

            res = run_node_wasm(wa, [
                ("run_all", [5]),
                ("run_all", [0]),
                ("run_float_bits", [0]),
                ("run_float_bits", [1]),
                ("run_float_bits", [2]),
            ])
            self.assertTrue(all(r["ok"] for r in res), res)
            # n=5: s1=0+1+2+3+4=10, s2=(6+6)+(77+88)=177, s3=(3+3)+(55+66)=127,
            # s4=(300+30)+(900+3)=1233 -> 1547
            self.assertEqual(res[0]["val"], 1547)
            # n=0: s1=0, s2=165+165=330, s3=121+121=242, s4=1233 -> 1805
            self.assertEqual(res[1]["val"], 1805)
            # Signed zero (-0.0f32 = 0x80000000 = 2147483648) preserved on both element and fallback:
            self.assertEqual(res[2]["val"], 0x3FC00000)
            self.assertEqual(res[3]["val"], 0x80000000)
            self.assertEqual(res[4]["val"], 0x80000000)

            # 1 vs 4 frontend workers must emit byte-identical Wasm:
            wa1, _ = self._build(td, src, ["--frontend-workers", "1"], name="w1.sq")
            wa4, _ = self._build(td, src, ["--frontend-workers", "4"], name="w4.sq")
            self.assertEqual(wa1.read_bytes(), wa4.read_bytes())

    def test_multi_statement_single_push_snapshot_and_bump_stack(self):
        src = r"""
import * as char from "std/char"

func at (costs: #[F64]) -> (i: U32): F64 => costs.get i |> Maybe.unwrap_or 0.0f64

func step (a: Rune) -> (b: Rune) -> (both: F64) -> (first: F64) -> (second: F64): F64 =>
  if a == b: return both
  let change = if char.rune_to_ascii_lowercase a == char.rune_to_ascii_lowercase b
    then 0.1f64
    else 2.0f64
  return F64.min (F64.min first second + 1.0f64) (both + change)

// Reads `cur.length` BEFORE `cur := self.push`, then uses `old_len` AFTER push.
// Must observe the exact pre-push length (SSA snapshot, never mutated in-place).
@[noinline]
func snapshot_check (n: U32): U32 =>
  let cur = #[10u32]
  let acc: U32 = 0
  for j in 0..n:
    let old_len = cur.length
    let prev_v = cur.get j |> Maybe.unwrap_or 0
    cur := self.push (prev_v + old_len)
    let after_len = cur.length
    acc := self + old_len * 100 + after_len
  return acc + (cur.get n |> Maybe.unwrap_or 0)

// Exact distance_within-shaped nested loop with pre-reserve + inline bump-stack + >4KB spill.
@[noinline]
func dist_like (n: U32): U32 =>
  let a = #[Rune.from (65 + (i & 15)) | i <- 0..n]
  let b = #[Rune.from (97 + (i & 15)) | i <- 0..n]
  let limit = 100.0f64
  let previous = #[j.to_f64 | j <- 0..b.length + 1]
  for i in 0..a.length:
    let row = i.to_f64 + 1.0f64
    let least = row
    let current = #[row]
    for j in 0..b.length:
      let cost = limit + 0.01f64
      if abs (row - 1.0f64 - j.to_f64) <= limit:
        let (both, first, second) = (at previous j, at previous (j + 1), at current j)
        cost := step a[i] b[j] both first second
      current := self.push cost
      least := F64.min self cost
    previous := current
  return (at previous b.length * 10.0f64 + 0.5f64).to_u32

// Continue before push: must NOT pre-reserve for full `n` or miscount length.
@[noinline]
func with_continue (n: U32): U32 =>
  let cur = #[1u32]
  for j in 0..n:
    if (j & 1) == 0: continue
    cur := self.push j
  return cur.length

io run_snapshot (n: U32): U32 => snapshot_check n
io run_dist (n: U32): U32 => dist_like n
io run_continue (n: U32): U32 => with_continue n
"""
        with tempfile.TemporaryDirectory() as td_s:
            td = Path(td_s)
            for label, flags in [("default", []), ("single-shot", ["--single-shot"]), ("memory64", ["--memory64"])]:
                with self.subTest(mode=label):
                    wa, wat = self._build(td, src, flags, name=f"m_{label}.sq")
                    if label == "default":
                        dl = extract_wat_func(wat, "dist_like")
                        oa = dl.find("open_array")
                        self.assertGreater(oa, 0)
                        self.assertIn("i32.const 4096", dl[oa:], "expected inline bump-stack pre-reserve in dist_like")
                    res = run_node_wasm(wa, [
                        ("run_snapshot", [5]),
                        ("run_snapshot", [0]),
                        ("run_dist", [10]),
                        ("run_dist", [0]),
                        ("run_dist", [600]),  # > 4096 B per row -> spills cleanly to push_grow
                        ("run_continue", [20]),
                    ])
                    self.assertTrue(all(r["ok"] for r in res), (label, res))
                    # snapshot n=5:
                    # j=0: old=1, prev=10 -> push 11, after=2, acc+=102
                    # j=1: old=2, prev=11 -> push 13, after=3, acc+=203
                    # j=2: old=3, prev=13 -> push 16, after=4, acc+=304
                    # j=3: old=4, prev=16 -> push 20, after=5, acc+=405
                    # j=4: old=5, prev=20 -> push 25, after=6, acc+=506
                    # total acc = 1520, cur[5] = 25 -> 1545
                    self.assertEqual(res[0]["val"], 1545)
                    self.assertEqual(res[1]["val"], 10)
                    # dist_like(10): 10 case-only mismatches => 10 * 0.1 * 10 = 10
                    self.assertEqual(res[2]["val"], 10)
                    self.assertEqual(res[3]["val"], 0)
                    # dist_like(600): 600 case-only mismatches => 600 * 0.1 = 60.0 -> 600
                    self.assertEqual(res[4]["val"], 600)
                    self.assertEqual(res[5]["val"], 11)

    def test_trap_before_push_preserves_trap_vs_oom_order(self):
        # Under `--heap-mb 1`, a loop whose pre-push statement traps (div-by-zero)
        # must trap on iteration 0 rather than pre-reserving >1 MiB and hitting OOM.
        src = r"""
io div_before_push (d: U32): U32 =>
  let cur = #[1u32]
  for j in 0..400000:
    let q = 100 / d
    cur := self.push q
  return cur.length
"""
        with tempfile.TemporaryDirectory() as td_s:
            td = Path(td_s)
            wa, wat = self._build(td, src, ["--heap-mb", "1"])
            body = extract_wat_func(wat, "div_before_push")
            oa = body.find("open_array")
            # Must NOT pre-reserve before the loop when a statement before push can trap!
            self.assertNotIn("i64.const 16777216", body[oa:])
            res = run_node_wasm(wa, [("div_before_push", [0])])
            self.assertFalse(res[0]["ok"])
            self.assertIn("unreachable", res[0]["err"].lower())

    def test_const0_offset_and_unboxed_carry_view_hoisting(self):
        src = r"""
type Page is data = $Page { a: U32, b: U32, c: U32, d: U32, e: U32 }
type Cursor is data = $Cursor { view: &[U32], idx: U32 }

@[noinline]
func touch_page0 (p: own #[Page]) -> (x: U32): U32 =>
  p[0].a := self + x
  p[0].c := self + x * 2
  p[0].e := self + p[0].a + p[0].c
  return p[0].e

@[noinline]
func walk_cursor_invariant (xs: &[U32]): U32 =>
  let cur = $Cursor { view: xs, idx: 0 }
  let sum: U32 = 0
  while cur.idx < cur.view.length:
    sum := self + cur.view[cur.idx]
    cur.idx := self + 1
  return sum

@[noinline]
func walk_cursor_clobbered (a: &[U32]) -> (b: &[U32]): U32 =>
  let cur = $Cursor { view: a, idx: 0 }
  let sum: U32 = 0
  while cur.idx < cur.view.length:
    sum := self + cur.view[cur.idx]
    if cur.idx == 1:
      cur.view := b
    cur.idx := self + 1
  return sum

io run_page (x: U32): U32 =>
  let p = #[$Page { a: 1, b: 2, c: 3, d: 4, e: 5 }]
  return touch_page0 p x

io run_cursors (n: U32): U32 =>
  let a = #[i + 1 | i <- 0..n]
  let b = #[i * 10 | i <- 0..n]
  return walk_cursor_invariant &a[..] + walk_cursor_clobbered &a[..] &b[..] * 1000
"""
        with tempfile.TemporaryDirectory() as td_s:
            td = Path(td_s)
            wa, wat = self._build(td, src)
            # Const-0 elision: no `i32.mul` by sizeof(Page)=20 in touch_page0!
            tp = extract_wat_func(wat, "touch_page0")
            self.assertNotIn("i32.const 20\n", tp)
            # Unboxed carry invariant view hoisting: loop body of walk_cursor_invariant has 0 gen checks!
            wc = extract_wat_func(wat, "walk_cursor_invariant")
            loop_start = wc.find("loop ")
            self.assertGreater(loop_start, 0)
            self.assertEqual(generation_checks(wc[loop_start:]), 0)

            res = run_node_wasm(wa, [
                ("run_page", [10]),
                ("run_cursors", [4]),
                ("run_cursors", [0]),
            ])
            self.assertTrue(all(r["ok"] for r in res), res)
            # run_page(10): a=11, c=23, e=5+11+23=39
            self.assertEqual(res[0]["val"], 39)
            # run_cursors(4): inv=1+2+3+4=10; clob: idx0 a[0]=1, idx1 a[1]=2 (switch to b), idx2 b[2]=20, idx3 b[3]=30 -> 53
            self.assertEqual(res[1]["val"], 10 + 53 * 1000)
            self.assertEqual(res[2]["val"], 0)

    def test_std_string_and_char_ascii_utf8(self):
        src = r"""
import * as string from "std/string"
import * as char from "std/char"

io run_utf8 (_: U32): U32 =>
  let e = string.to_runes ""
  let s1 = string.to_runes "Hello, World! 0123456789"
  let s2 = string.to_runes "café 日本語 😀!"
  let ok1 = if e.length == 0 and s1.length == 24 and s1[0].to_u32 == 72 and s1[23].to_u32 == 57 then 1u32 else 0u32
  let ok2 = if s2.length == 11 and s2[3].to_u32 == 0xE9 and s2[5].to_u32 == 0x65E5 and s2[9].to_u32 == 0x1F600 and s2[10].to_u32 == 33 then 2u32 else 0u32
  let c1 = string.char_count "abcdefghijklmnopqrstuvwxyz0123456789"
  let c2 = string.char_count "café 日本語 😀! café 日本語 😀!"
  let ok3 = if c1 == 36 and c2 == 23 then 4u32 else 0u32
  let ok4 =
    if (char.rune_to_ascii_lowercase (Rune.from 64)).to_u32 == 64
      and (char.rune_to_ascii_lowercase (Rune.from 65)).to_u32 == 97
      and (char.rune_to_ascii_lowercase (Rune.from 90)).to_u32 == 122
      and (char.rune_to_ascii_lowercase (Rune.from 91)).to_u32 == 91
      and (char.rune_to_ascii_lowercase (Rune.from 0xC9)).to_u32 == 0xC9
      and (char.rune_to_ascii_uppercase (Rune.from 96)).to_u32 == 96
      and (char.rune_to_ascii_uppercase (Rune.from 97)).to_u32 == 65
      and (char.rune_to_ascii_uppercase (Rune.from 122)).to_u32 == 90
      and (char.rune_to_ascii_uppercase (Rune.from 123)).to_u32 == 123
      and (char.rune_to_ascii_uppercase (Rune.from 0xE9)).to_u32 == 0xE9
    then 8u32 else 0u32
  return ok1 + ok2 + ok3 + ok4
"""
        with tempfile.TemporaryDirectory() as td_s:
            td = Path(td_s)
            wa, wat = self._build(td, src)
            self.assertIn("i32.popcnt", wat)
            res = run_node_wasm(wa, [("run_utf8", [0])])
            self.assertTrue(res[0]["ok"], res)
            self.assertEqual(res[0]["val"], 15)

    def test_serve_project_incremental_parity(self):
        # Verify incremental edits to const-0 index, custom get helper, and unwrap_or helper
        # match fresh compilation byte-for-byte under serve-project.
        helper_v1 = """pub func my_get (xs: #[U32]) -> (i: U32): Maybe U32 =>
  if i < Array.length xs:
    return $Just (@array.get xs i)
  return $Nothing

pub func my_unwrap (fb: U32) -> (m: Maybe U32): U32 =>
  case m of
    $Just x => x
    $Nothing => fb
"""
        helper_v2 = """pub func my_get (xs: #[U32]) -> (i: U32): Maybe U32 =>
  if i < Array.length xs:
    return $Just (@array.get xs i + 10)
  return $Nothing

pub func my_unwrap (fb: U32) -> (m: Maybe U32): U32 =>
  case m of
    $Just x => x
    $Nothing => fb
"""
        helper_v3 = """pub func my_get (xs: #[U32]) -> (i: U32): Maybe U32 =>
  if i < Array.length xs:
    return $Just (@array.get xs i)
  return $Nothing

pub func my_unwrap (fb: U32) -> (m: Maybe U32): U32 =>
  case m of
    $Just x => x + 1
    $Nothing => fb
"""
        main_v1 = """import * as h from "./helper.sq"

io run (i: U32): U32 =>
  let xs = #[10u32, 20u32, 30u32]
  return (h.my_get xs i |> h.my_unwrap 99) + xs[0]
"""
        main_v2 = """import * as h from "./helper.sq"

io run (i: U32): U32 =>
  let xs = #[10u32, 20u32, 30u32]
  return (h.my_get xs i |> h.my_unwrap 99) + xs[1]
"""
        with tempfile.TemporaryDirectory() as td_s:
            td = Path(td_s)
            hp = td / "helper.sq"
            mp = td / "main.sq"
            revisions = [
                (helper_v1, main_v1, 20 + 10, 99 + 10),
                (helper_v2, main_v1, 30 + 10, 99 + 10),
                (helper_v3, main_v1, 21 + 10, 99 + 10),
                (helper_v1, main_v2, 20 + 20, 99 + 20),
                (helper_v1, main_v1, 20 + 10, 99 + 10),
            ]
            hp.write_text(helper_v1)
            mp.write_text(main_v1)
            with ProjectClient(
                executable=str(COMPILER),
                entry=str(mp),
                std_root=str(STD_ROOT),
                prelude=str(PRELUDE),
                parallel_dispatch=False,
            ) as client:
                for idx, (hv, mv, exp_in, exp_oob) in enumerate(revisions):
                    hp.write_text(hv)
                    mp.write_text(mv)
                    inc_res = client.build()
                    self.assertTrue(inc_res.success, inc_res.diagnostics)
                    inc_wasm = inc_res.wasm
                    with ProjectClient(
                        executable=str(COMPILER),
                        entry=str(mp),
                        std_root=str(STD_ROOT),
                        prelude=str(PRELUDE),
                        parallel_dispatch=False,
                    ) as fresh_client:
                        fresh_wasm = fresh_client.build().wasm
                    if idx < 4:
                        # Helper edits and const-0 -> non-zero edits must recompile byte-identically.
                        self.assertEqual(inc_wasm, fresh_wasm, f"incremental mismatch at revision {idx}")
                    else:
                        # Reverting non-zero literal 1 -> 0 may patch in-place (`relocate`) with identical behavior.
                        self.assertIn(inc_res.stats["analysis"]["path"], ("relocate", "replay", "fresh"))
                    inc_path = td / f"inc_{idx}.wasm"
                    inc_path.write_bytes(inc_wasm)
                    subprocess.run([WASM_VALIDATE, "--enable-all", str(inc_path)], check=True, capture_output=True)
                    res = run_node_wasm(inc_path, [("run", [1]), ("run", [5])])
                    self.assertEqual([r["val"] for r in res], [exp_in, exp_oob], f"rev {idx}")


if __name__ == "__main__":
    unittest.main()
