"""Wave 27-B storage witnesses. Keep the hot functions separate from test setup."""

from pathlib import Path
import re
import subprocess
import tempfile
import unittest

from support import cli
from test_codegen import named_body


def fields(count, value):
    return ", ".join(f"f{i}: {value(i)}" for i in range(count))


def prefix(name, guard, *, stop=False, index="parent"):
    extra = ""
    if stop:
        extra = "    if i == 2: break\n"
    return f"""
@[noinline]
func {name} (parents: #[U32]): #[Row] =>
  let out = Array.create parents.length initial
  for i in 0 .. parents.length:
    let basis = row (i + 1)
    if i < parents.length:
      let parent = parents[i]
      if {guard}:
        basis := row (out[{index}].f0 + 1)
{extra}    out[i] := basis
  return out

io run_{name} (parents: #[U32]): #[U32] =>
  let result = {name} parents
  return #[r.f0 | r <- result]
"""


def fixture():
    total = " + ".join(f"r.f{i}" for i in range(16))
    return f"""type Row is data = $Row {{ {fields(12, lambda i: "U32")} }}
func row (x: U32): Row => $Row {{ {fields(12, lambda i: f"x + {i}")} }}
const initial = $Row {{ {fields(12, lambda i: str(i + 70))} }}
{prefix("strict", "parent < i")}
{prefix("previous", "i > 0 and parent <= i - 1")}
{prefix("inclusive", "parent <= i")}
{prefix("stopped", "parent < i", stop=True)}
{prefix("wrong_index", "parent < i", index="i")}

io partial (n: U32): U32 =>
  let out = @array.fill n initial
  for i in 0 .. n:
    out[i].f0 := i
  return out[n - 1].f11

type OwnedRow is data = $OwnedRow {{ items: #[U32] }}
io nested_owner (n: U32): U32 =>
  let seed = $OwnedRow {{ items: #[99u32] }}
  let out = @array.fill n seed
  for i in 0 .. n:
    out[i] := $OwnedRow {{ items: #[i + 10] }}
  return out[n - 1].items[0]

io bad_seed (n: U32): U32 =>
  let out = @array.fill n (row (100 / n))
  for i in 0 .. n:
    out[i] := row i
  return out.length

type Floats = {{ {fields(16, lambda i: "F32")} }}
func floats (i: U32): Floats => {{ {fields(16, lambda i: f"i.to_f32 + {i}.0")} }}

@[noinline]
func projected (xs: #[Floats]) -> (i: U32): U32 =>
  let r = xs[i]
  return (r.f0 + r.f15).to_u32

@[noinline]
func destructured (xs: #[Floats]) -> (i: U32): U32 =>
  let {{ f15, f3: _, f6, f0 }} = xs[i]
  return (f0 + f15).to_u32

type Bundle is data = $Bundle {{ values: Floats, other: Floats, marker: U32 }}

@[noinline]
func from_box (b: Bundle): U32 =>
  let $Bundle {{ values }} = b
  return (values.f0 + values.f15).to_u32

io boxed_row (i: U32): U32 =>
  return from_box ($Bundle {{ values: floats i, other: floats 9, marker: i }})

@[noinline]
func discarded (xs: #[Floats]) -> (i: U32): U32 =>
  let r = xs[i]
  return 42

@[noinline]
func observe (r: Floats): U32 => ({total}).to_u32

@[noinline]
func escaped (xs: #[Floats]) -> (i: U32): U32 =>
  let r = xs[i]
  return observe r

io project_row (i: U32): U32 => projected (@array.generate 4 floats) i
io unpack_row (i: U32): U32 => destructured (@array.generate 4 floats) i
io ignore_row (i: U32): U32 => discarded (@array.generate 4 floats) i
io escape_row (i: U32): U32 => escaped (@array.generate 4 floats) i

type Draw is data = $Draw {{ {fields(25, lambda i: "U32")} }}
func draw (i: U32): Draw => $Draw {{ {fields(25, lambda i: f"i * 100 + {i}")} }}

@[noinline]
func append_rows (n: U32): #[Draw] =>
  let dst = #[draw 9]
  let tmp = @array.generate n draw
  for item in tmp:
    dst := self.push item
  return dst

io appended (n: U32): #[U32] =>
  let xs = append_rows n
  return #[x.f0 + x.f24 | x <- xs]

io reused (n: U32): #[U32] =>
  let dst: #[Draw] = #[]
  let tmp = @array.generate n draw
  for item in tmp:
    dst := @storage.push self item
  dst[0] := draw 99
  return #[tmp[0].f24, dst[0].f24, dst[n - 1].f24]

func checked_draw (i: U32): Draw => draw (12 / (i - 2))
io interrupted (n: U32): U32 =>
  let dst: #[Draw] = #[]
  for item in (@array.generate n checked_draw):
    dst := @storage.push self item
  return dst.length
"""


class StorageFusion(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        work = Path(cls.enterClassContext(tempfile.TemporaryDirectory()))
        source = work / "storage.sq"
        source.write_text(fixture())
        cls.module = work / "serial.wasm"
        cls.parallel = work / "parallel.wasm"
        for workers, path in (("1", cls.module), ("2", cls.parallel)):
            cli("build", source, path, "--runtime-index-checks", "--no-cache",
                "--frontend-workers", workers)
        cls.wat = subprocess.check_output(
            ["wasm2wat", "--enable-all", cls.module], text=True, timeout=30
        )

    def loops(self, name):
        return len(re.findall(r"^\s*loop\b", named_body(self.wat, name), re.M))

    def test_serial_parallel_identity(self):
        self.assertEqual(self.module.read_bytes(), self.parallel.read_bytes())
        self.assertEqual(cli("run", self.parallel, "appended", "2"), "#[1824, 24, 224]")

    def test_initialized_prefix(self):
        for name in ("strict", "previous"):
            with self.subTest(name=name):
                self.assertEqual(self.loops(name), 1)
                self.assertEqual(cli("run", self.module, f"run_{name}", "#[]"), "#[]")
                self.assertEqual(cli("run", self.module, f"run_{name}", "#[0, 0, 1, 0, 9]"),
                                 "#[1, 2, 3, 2, 5]")

    def test_inclusive_guard_and_break_keep_fill(self):
        for name, result in (
            ("inclusive", "#[71, 72, 73, 72]"),
            ("stopped", "#[1, 2, 70, 70]"),
            ("wrong_index", "#[1, 71, 71, 71]"),
        ):
            with self.subTest(name=name):
                self.assertGreaterEqual(self.loops(name), 2)
                self.assertEqual(cli("run", self.module, f"run_{name}", "#[0, 0, 1, 0]"), result)

    def test_partial_write_nested_owner_and_seed_trap(self):
        for name, result in (("partial", "81"), ("nested_owner", "14"), ("bad_seed", "5")):
            with self.subTest(name=name):
                self.assertGreaterEqual(self.loops(name), 2)
                self.assertEqual(cli("run", self.module, name, "5"), result)
        cli("run", self.module, "bad_seed", "0", status=3)

    def test_projection_and_pattern_load_only_two_fields(self):
        for name, entry in (("projected", "project_row"), ("destructured", "unpack_row")):
            with self.subTest(name=name):
                self.assertEqual(named_body(self.wat, name).count("f32.load"), 2)
                self.assertEqual(cli("run", self.module, entry, "3"), "21")
                cli("run", self.module, entry, "4", status=3)

    def test_boxed_pattern_loads_only_selected_words(self):
        self.assertEqual(named_body(self.wat, "from_box").count("f32.load"), 2)
        self.assertEqual(cli("run", self.module, "boxed_row", "7"), "29")

    def test_unused_still_checks_bounds_and_escape_loads_all(self):
        # Wasm inlining folds discarded into its caller before pruning.
        body = named_body(self.wat, "ignore_row")
        self.assertNotIn("f32.load", body)
        self.assertRegex(body, r"i32\.ge_u\s+if\b[^\n]*\s+unreachable\b")
        self.assertEqual(cli("run", self.module, "ignore_row", "3"), "42")
        cli("run", self.module, "ignore_row", "4", status=3)
        body = named_body(self.wat, "escaped")
        self.assertEqual(body.count("f32.load") + 4 * body.count("v128.load"), 16)
        self.assertEqual(cli("run", self.module, "escape_row", "3"), "168")

    def test_bulk_append_100_byte_rows(self):
        body = named_body(self.wat, "append_rows")
        self.assertIn("memory.copy", body)
        self.assertNotIn("i32.load offset=96", body)
        for n in (0, 1, 9, 64):
            expected = [1824] + [200 * i + 24 for i in range(n)]
            self.assertEqual(cli("run", self.module, "appended", str(n)), f"#{expected}")

    def test_reuse_and_generation_trap(self):
        self.assertEqual(cli("run", self.module, "reused", "5"), "#[24, 9924, 424]")
        self.assertEqual(cli("run", self.module, "interrupted", "2"), "2")
        cli("run", self.module, "interrupted", "3", status=3)
