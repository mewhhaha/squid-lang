"""Constant arrays of fieldless enums, scalar newtypes, and flat scalar tuples
live in .rodata, and lean runtime.push/open_array/open_heap fast paths preserve
exact behavior across growth, stack-to-heap spills, and fork rollbacks."""

from pathlib import Path
import subprocess
import tempfile
import unittest

from support import COMPILER, ROOT, cli
from test_wave28_streams_guards import emitted_body


RODATA_PROGRAM = """
type Color is data = $Red | $Green | $Blue | $Gold
type Id is data = $Id U32
type TagByte is data = $TagByte U8
@[invariant(x > 0)]
type Checked is data = $Checked { x: U32 }

const colors: #[Color] = #[$Red, $Green, $Blue, $Gold, $Blue, $Red]
const ids: #[Id] = #[$Id 10, $Id 20, $Id 30, $Id 40, $Id 50]
const tags: #[TagByte] = #[$TagByte 3, $TagByte 7, $TagByte 11, $TagByte 19]
const ranges: #[(U32, U32)] = #[(10, 20), (30, 45), (100, 125)]
const pairs_u8: #[(U8, U8)] = #[(1u8, 2u8), (3u8, 4u8), (5u8, 6u8)]
const padded: #[(U8, U32)] = #[(2u8, 100u32), (9u8, 250u32)]
const valid_checked: #[Checked] = #[$Checked { x: 5 }, $Checked { x: 9 }]

@[noinline]
func color_code (i: U32): U32 =>
  case colors[i] of
    $Red => 1
    $Green => 2
    $Blue => 3
    $Gold => 4

@[noinline]
func id_at (i: U32): U32 =>
  let $Id n = ids[i]
  return n

@[noinline]
func tag_at (i: U32): U32 =>
  let $TagByte b = tags[i]
  return b.to_u32

@[noinline]
func range_sum (i: U32): U32 =>
  let (a, b) = ranges[i]
  return a + b

@[noinline]
func pair_u8_sum (i: U32): U32 =>
  let (a, b) = pairs_u8[i]
  return a.to_u32 * 10 + b.to_u32

@[noinline]
func padded_sum (i: U32): U32 =>
  let (a, b) = padded[i]
  return a.to_u32 + b

@[noinline]
func view_sum (): U32 =>
  let v = &ranges[..]
  let sum = 0u32
  for i in 0..v.length:
    let (a, b) = v[i]
    sum := self + a + b
  return sum

@[noinline]
func copy_enum (i: U32): U32 =>
  let cloned = colors.copy
  return case cloned[i] of
    $Red => 11
    $Green => 22
    $Blue => 33
    $Gold => 44

io check_all (i: U32): #[U32] =>
  return #[
    colors.length,
    color_code i,
    ids.length,
    id_at (i % ids.length),
    tag_at (i % tags.length),
    range_sum (i % ranges.length),
    pair_u8_sum (i % pairs_u8.length),
    padded_sum (i % padded.length),
    view_sum (),
    copy_enum i
  ]

io read_valid_checked (i: U32): U32 =>
  let $Checked { x } = valid_checked[i]
  return x
"""

INVALID_INVARIANT_PROGRAM = """
@[invariant(x > 0)]
type Checked is data = $Checked { x: U32 }

const invalid_checked: #[Checked] = #[$Checked { x: 0 }]

io read_invalid_checked (i: U32): U32 =>
  let $Checked { x } = invalid_checked[i]
  return x
"""

RUNTIME_FASTPATH_PROGRAM = """
@[noinline]
func make_escaped (n: U32) -> (v: U32): #[U32] => @array.fill n v

io push_and_grow (n: U32): #[U32] =>
  let xs: #[U32] = #[]
  for i in 0..n:
    xs := self.push (i * 3 + 1)
  let sum = 0u32
  for x in xs:
    sum := self + x
  return #[xs.length, sum, xs[0], xs[n - 1]]

io open_spill (n: U32): #[U32] =>
  let small = make_escaped 8 7u32
  let big = make_escaped n 5u32
  big[0] := 11
  big[n - 1] := 13
  return #[small.length, small[7], big.length, big[0], big[n - 1]]

io push_fork_rollback (n: U32): #[U32] =>
  let xs: #[U32] = #[10, 20]
  let inner = fork xs:
    for i in 0..n:
      xs := self.push (100 + i)
    return xs.length + xs[xs.length - 1]
  return #[inner, xs.length, xs[0], xs[1]]
"""


class RodataNominalsAndRuntime(unittest.TestCase):
    def build(self, source, extra=()):
        work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        entry = work / "entry.sq"
        entry.write_text(source)
        module = work / "out.wasm"
        outputs = []
        for workers in (1, 4):
            result = subprocess.run(
                [COMPILER, "build-project", entry, module, "--std-root", ROOT / "std",
                 "--prelude", ROOT / "std/prelude.sq", "--runtime-index-checks",
                 "--stack-mb", "1", "--heap-mb", "4",
                 "--semantic-workers", str(workers), *extra],
                capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            outputs.append(module.read_bytes())
        self.assertEqual(*outputs)
        wat = subprocess.check_output(["wasm2wat", "--enable-all", module],
                                      text=True, timeout=30)
        return module, wat

    def test_rodata_enums_newtypes_and_tuples(self):
        module, wat = self.build(RODATA_PROGRAM)
        for fn in ("color_code", "id_at", "tag_at", "range_sum", "pair_u8_sum", "padded_sum", "view_sum"):
            body = emitted_body(wat, fn)
            self.assertNotIn("call $runtime.open_array", body, fn)
            self.assertNotIn("call $runtime.open_heap", body, fn)
            self.assertNotIn("call $runtime.push", body, fn)
        self.assertEqual(
            cli("run", module, "check_all", "0"),
            "#[6, 1, 5, 10, 3, 30, 12, 102, 330, 11]",
        )
        self.assertEqual(
            cli("run", module, "check_all", "3"),
            "#[6, 4, 5, 40, 19, 30, 12, 259, 330, 44]",
        )
        self.assertEqual(
            cli("run", module, "check_all", "4"),
            "#[6, 3, 5, 50, 3, 75, 34, 102, 330, 33]",
        )
        # Invariant-bearing nominal newtypes must still execute their constructor invariant.
        self.assertEqual(cli("run", module, "read_valid_checked", "1"), "9")
        for fn in ("color_code", "id_at", "tag_at", "range_sum", "pair_u8_sum", "padded_sum"):
            self.assertNotIn("call $part.pool.", emitted_body(wat, fn), fn)
        self.assertNotIn("$part.pool.ids#", wat)
        self.assertNotIn("$part.pool.tags#", wat)
        self.assertNotIn("$part.pool.pairs_u8#", wat)
        self.assertNotIn("$part.pool.padded#", wat)
        self.assertIn("$part.pool.valid_checked#", wat)
        bad_mod, _ = self.build(INVALID_INVARIANT_PROGRAM)
        cli("run", bad_mod, "read_invalid_checked", "0", status=2)

    def test_lean_runtime_push_open_array_and_fork(self):
        module, wat = self.build(RUNTIME_FASTPATH_PROGRAM)
        self.assertEqual(cli("run", module, "push_and_grow", "1"), "#[1, 1, 1, 1]")
        self.assertEqual(cli("run", module, "push_and_grow", "50"), "#[50, 3725, 1, 148]")
        # Triggers stack-to-heap spill in open_array (> 1 MiB stack budget).
        self.assertEqual(cli("run", module, "open_spill", "300000"), "#[8, 7, 300000, 11, 13]")
        # Triggers push fast-path and grow under fork rollback.
        self.assertEqual(cli("run", module, "push_fork_rollback", "40"), "#[181, 2, 10, 20]")
        # Fast paths in runtime.open_array and runtime.push return directly.
        for fn in ("$runtime.open_array", "$runtime.push"):
            start = wat.index(f"(func {fn} ")
            end = wat.find("\n    (func ", start + 1)
            body = wat[start:] if end == -1 else wat[start:end]
            self.assertIn("\n      return\n", body, fn)


if __name__ == "__main__":
    unittest.main()
