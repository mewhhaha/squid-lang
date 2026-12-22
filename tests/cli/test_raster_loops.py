"""Code generation and runtime laws for the rasterizer reductions."""

from pathlib import Path
import subprocess
import tempfile
import unittest

from support import COMPILER, HERE, ROOT, cli

FIXTURES = ROOT / "compiler-goose/tests/fixtures"


def body(wat, name):
    return wat.split(f"(func $named.{name}#", 1)[1].split("\n  (", 1)[0]


class RasterLoops(unittest.TestCase):
    def setUp(self):
        self.work = Path(self.enterContext(tempfile.TemporaryDirectory()))

    def build(self, fixture, name=None, edit=None):
        source = FIXTURES / f"{fixture}.sq"
        if edit:
            text = edit(source.read_text())
            source = self.work / f"{name}.sq"
            source.write_text(text)
        module = self.work / f"{name or fixture}.wasm"
        cli("build", source, module, "--no-cache")
        wat = subprocess.check_output(["wasm2wat", "--enable-all", module], text=True)
        return module, wat

    def report(self, source):
        result = subprocess.run(
            [COMPILER, "build-project", source, self.work / "reported.wasm",
             "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq", "--report-alloc"],
            capture_output=True, text=True, check=True)
        return result.stderr

    def test_spark_carry(self):
        module, _ = self.build("spark_carry")
        subprocess.run(["node", HERE / "raster_loops.mjs", "spark", module], check=True)

    def test_packed(self):
        module, wat = self.build("packed_stream")
        self.assertEqual(cli("run", module, "main", "4"), "11")
        self.assertEqual(cli("run", module, "scalar_sum", "3"), "4")
        # Four field buffers, with no additional contiguous array for the call.
        self.assertEqual(body(wat, "scan").count("call $runtime.open_array"), 4)
        self.assertNotIn("call $runtime.open_array", body(wat, "scalar_sum"))
        for fn in ("sum", "scalar", "edges"):
            consumer = body(wat, fn)
            self.assertNotRegex(consumer, r"memory.copy|call \$runtime\.(create|push|copy|open_array)")
        report = self.report(FIXTURES / "packed_stream.sq")
        self.assertIn("pushes_per_iteration=1 fast_growth_bytes=0 fallback=checked", report)
        for n in (0, 1, 64, 256):
            self.assertEqual(float(cli("run", module, "scan", str(n))), -2 * n)
        small, _ = self.build("packed_stream", "grow", lambda s: s.replace("with_capacity n", "with_capacity 1"))
        self.assertEqual(cli("run", small, "scan", "64"), "-128.0")

    def test_coordinate_stream(self):
        module, wat = self.build("coordinate_stream")
        self.assertNotIn("call_indirect", wat)
        self.assertNotIn("squid:par", wat)
        self.assertEqual(cli("run", module, "main", "#[1, 2, 3]"), "12.0")
        self.assertEqual(cli("run", module, "mixed", "#[5, 3, 1, 2]"), "#[5.0, 2.0, 2.0, 260.0]")
        self.assertEqual(cli("run", module, "first", "#[5]"), "5.0")
        report = self.report(FIXTURES / "coordinate_stream.sq")
        self.assertRegex(report, r"opt: parallel-batch .*outcome=declined reason=may-allocate")
        control = HERE / "compiler/pure_lazy_use_dispatches_via_squid_par_and_runs_aot_multithreaded.sq"
        self.assertRegex(self.report(control), r"opt: parallel-batch .*outcome=known reason=worker")

    def test_nested_yield(self):
        module, wat = self.build("wide_producer")
        self.assertNotIn("memory.copy", body(wat, "main"))
        self.assertNotIn("call_indirect", wat)
        self.assertEqual(cli("run", module, "main", "4"), "#[0, 1, 17, 154, 986, 4999, 21335, 79612]")
        # The array handle takes two words and Step adds the stop flag.
        # Cover both the ordinary 16-word cutoff and the 32-word owner limit.
        for width in (12, 13, 14, 15, 16, 29, 30, 31):
            def stop(source):
                prefix = source.split("  let a0", 1)[0]
                locals_ = "".join(f"  let a{i} = 0\n" for i in range(width))
                updates = "    a0 := self + x\n"
                updates += "".join(f"    a{i} := self + a{i-1}\n" for i in range(1, width))
                return (prefix + locals_ + "  for x in points n:\n" + updates +
                        f"    out := self.push a{width - 1}\n    if x == 2: break\n  return out\n")
            stopped, code = self.build("wide_producer", f"stop{width}", stop)
            if width <= 29:
                self.assertNotIn("memory.copy", body(code, "main"))
            self.assertEqual(cli("run", stopped, "main", "0"), "#[]")
            self.assertEqual(cli("run", stopped, "main", "9"),
                             f"#[0, 1, {width + 1}, {(width + 1) * (width + 2) // 2 + 1}]")
        subprocess.run(["node", HERE / "raster_loops.mjs", "owners", module], check=True)

    def test_pixels(self):
        module, wat = self.build("ordered_pixels")
        self.assertEqual(body(wat, "main").count("f32.add"), 4)
        self.assertNotIn("f32.const nan", body(wat, "main"))
        loop = body(wat, "blocks_of_eight").split("loop ", 1)[1].split("v128.or", 1)[0]
        self.assertEqual(loop.count("v128.load"), 2)
        self.assertNotIn("unreachable", loop)
        escape, code = self.build("ordered_pixels", "escape",
            lambda s: s.replace("return r |", "return F32.to_bits y |"))
        self.assertIn("f32.const nan", body(code, "main"))
        ranged, code = self.build("ordered_pixels", "ranged", lambda s: s.replace(
            "  let x = 0\n  while x < blocks * 8:", "  for i in 0..blocks:\n    let x = i * 8"
        ).replace("    x := self + 8", ""))
        loop = body(code, "blocks_of_eight").split("loop ", 1)[1].split("v128.or", 1)[0]
        self.assertEqual(loop.count("v128.load"), 2)
        self.assertNotIn("unreachable", loop)
        misaligned, _ = self.build("ordered_pixels", "misaligned", lambda s: s.replace("let x = 0", "let x = 1"))
        partial, _ = self.build("ordered_pixels", "partial", lambda s: s.replace("blocks * 8", "a.length"))
        subprocess.run(["node", HERE / "raster_loops.mjs", "pixels", module, escape, partial,
                        ranged, misaligned], check=True)
