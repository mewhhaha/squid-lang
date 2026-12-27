"""Function indices in compact guests and in retained, patchable guests."""

from pathlib import Path
import re
import subprocess
import tempfile
import unittest

from support import COMPILER, HERE, ROOT, ProjectClient, cli
from benchmarks.tools.wasm_size import Reader


def functions(wat):
    return re.findall(r"^  \(func (\S+)", wat, re.M)


def cold_indices(module):
    reader = Reader(module.read_bytes(), 8)
    while reader.pos < reader.end:
        kind = reader.byte()
        size = reader.leb()
        section = Reader(reader.data, reader.pos, reader.pos + size)
        reader.skip(size)
        if kind == 0 and section.string() == "squid:cold":
            if section.byte() != 1:
                raise AssertionError("unexpected cold section version")
            indices = [section.leb() for _ in range(section.leb())]
            if section.pos != section.end:
                raise AssertionError("trailing cold indices")
            return indices
    return []


class Prune(unittest.TestCase):
    def setUp(self):
        self.work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.entry = self.work / "main.sq"

    def inspect(self, module):
        subprocess.run(["wasm-validate", "--enable-all", module], check=True, timeout=30)
        return subprocess.check_output(["wasm2wat", "--enable-all", module], text=True, timeout=30)

    def build(self, *flags):
        module = self.work / ("main" + "".join(flags) + ".wasm")
        cli("build", self.entry, module, "--no-cache", *flags)
        return module, self.inspect(module)

    def session(self):
        return ProjectClient(executable=COMPILER, entry=self.entry, std_root=ROOT / "std",
                             prelude=ROOT / "std/prelude.sq")

    def test_dead_helpers_shorten_calls_and_cold_indices(self):
        # The discarded calls put the last target beyond the one-byte ULEB
        # boundary. Memory64 skips both unused-result removal and compaction.
        helpers = [f"@[cold]\nfunc spare{i} (n: U32): U32 => return n + {i}" for i in range(130)]
        calls = [f"  let _ = spare{i} n" for i in range(130)]
        self.entry.write_text("\n".join([
            *helpers, "@[cold]", "func kept (n: U32): U32 => return n * 3 + 7",
            "io run (n: U32): U32 =>", *calls, "  return kept n + kept (n + 1)", "",
        ]))
        wide, original = self.build("--memory64")
        module, wat = self.build()
        self.assertGreaterEqual(len(functions(original)) - len(functions(wat)), len(helpers))
        self.assertNotIn("$named.spare", wat)
        for path, text in [(wide, original), (module, wat)]:
            imports = text.count("  (import ")
            index, = [i for i, name in enumerate(functions(text), imports) if name.startswith("$named.kept#")]
            if path == wide:
                self.assertGreaterEqual(index, 128)
                self.assertIn(index, cold_indices(path))
            else:
                self.assertLess(index, 128)
                self.assertEqual(cold_indices(path), [index])
            self.assertEqual(cli("run", path, "run", "5"), "47")

    def test_worker_wrapper_and_recorded_literal_edit(self):
        # The ABI wrapper is named after the binding. Its direct caller
        # already supplies checked arguments to the loop in $worker.
        source = """@[cold]
func total (xs: #[U32]): U32 =>
  let acc: U32 = 77
  for x in xs:
    if x > 100:
      acc := self * 3 + x * 2
    else:
      acc := self + x
  return acc

io run (xs: #[U32]): U32 => return total xs
"""
        self.entry.write_text(source)
        module, wat = self.build()
        self.assertNotIn("$named.total#", wat)
        self.assertIn("call $worker", wat)
        worker = functions(wat).index("$worker.total") + wat.count("  (import ")
        self.assertEqual(cold_indices(module), [worker])
        self.assertEqual(cli("run", module, "run", "#[4, 9]"), "90")

        recorded = self.work / "recorded.wasm"
        with self.session() as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            recorded.write_bytes(first.wasm)
            original = self.inspect(recorded)
            self.assertIn("$named.total#", original)
            self.assertGreater(len(functions(original)), len(functions(wat)))
            self.assertEqual(cli("run", recorded, "run", "#[4, 9]"), "90")

            edits = {self.entry: source.replace("77", "99")}
            edited = server.build(sources=edits)
            self.assertTrue(edited.success, edited.diagnostics)
            self.assertEqual(edited.stats["analysis"]["path"], "relocate")
            with self.session() as fresh:
                self.assertEqual(edited.wasm, fresh.build(sources=edits).wasm)
            recorded.write_bytes(edited.wasm)
            self.assertEqual(functions(self.inspect(recorded)), functions(original))
            self.assertEqual(cli("run", recorded, "run", "#[4, 9]"), "112")
            self.assertEqual(server.build().wasm, first.wasm)

    def test_inlined_worker_leaves_no_cold_entries(self):
        self.entry.write_text("""@[cold]
func size_plus (xs: #[U32]): U32 => return xs.length + 7
io run (xs: #[U32]): U32 => return size_plus xs
""")
        wide, original = self.build("--memory64")
        self.assertIn("$worker", original)
        self.assertIn("$named.size_plus#", original)
        self.assertTrue(cold_indices(wide))
        module, wat = self.build()
        self.assertNotIn("$worker", wat)
        self.assertNotIn("$named.size_plus#", wat)
        self.assertEqual(cold_indices(module), [])
        self.assertEqual(cli("run", module, "run", "#[1, 2, 3]"), "10")

    def test_table_only_closures_exports_and_start(self):
        callbacks = ", ".join(f"(func (x: U32) => x + {i})" for i in range(10))
        self.entry.write_text(f"""io const answer = 42
@[noinline]
func apply (f: U32 -> U32) -> (n: U32): U32 => return f n
io run (n: U32): U32 =>
  let callbacks = #[{callbacks}]
  return apply callbacks[n % 10] n
io other (n: U32): U32 => return n * 3
""")
        module, wat = self.build("--runtime-index-checks")
        self.assertIn("(start ", wat)
        self.assertIn("call_indirect", wat)
        elements = re.findall(r"^  \(elem .*", wat, re.M)
        targets = set(re.findall(r"\$lambda\.lambda#\d+", " ".join(elements)))
        self.assertEqual(len(targets), 10)
        self.assertTrue(targets.issubset(functions(wat)))
        self.assertNotRegex(wat, r"\b(?:call|return_call|ref\.func) \$lambda\.lambda#")
        self.assertEqual(cli("run", module, "answer"), "42")
        self.assertEqual(cli("run", module, "other", "11"), "33")
        for n in range(10, 20):
            self.assertEqual(cli("run", module, "run", str(n)), str(n + n % 10))

    def test_imports_and_a_call_that_can_trap(self):
        self.entry.write_text("""@[cold]
func spare (n: U32): U32 => return n + 4
@[cold]
func divide (n: U32): U32 => return 100 / n
io check (n: U32): U32 =>
  let _ = spare n
  let _ = divide n
  return n
io const direct = func (host: U32 -> U32 ! {Foreign}) => return use host 41
""")
        module, wat = self.build()
        self.assertIn('(import "squid:host/1"', wat)
        self.assertNotIn("$named.spare#", wat)
        index, = cold_indices(module)
        self.assertTrue(functions(wat)[index - 1].startswith("$named.divide#"))
        subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
import { loadGuest } from "./instance.mjs";
const { invoke } = loadGuest(process.argv[1]);
assert.equal(invoke("direct", x => x + 1), 42);
assert.equal(invoke("check", 5), 5);
assert.throws(() => invoke("check", 0), WebAssembly.RuntimeError);
""", module], cwd=HERE, check=True, timeout=30)

    def test_simd_and_tail_calls(self):
        fixture = HERE / "guest/relaxed_min_max_and_indirect_tail_calls.sq"
        # A decoder bailout would keep this otherwise dead function.
        self.entry.write_text(fixture.read_text() + """
@[noinline]
func spare (n: U32): U32 => return n + 4
io witness (n: U32): U32 =>
  let _ = spare n
  return n
""")
        strict, _ = self.build()
        module, wat = self.build("--wasm3")
        self.assertIn("return_call", wat)
        self.assertIn("f32x4.relaxed_min", wat)
        self.assertNotIn("$named.spare#", wat)
        self.assertEqual(cli("run", module, "test_indirect_tco", "5000"), "777")
        self.assertEqual(cli("run", module, "test_relaxed_ops", "19"),
                         cli("run", strict, "test_relaxed_ops", "19"))
