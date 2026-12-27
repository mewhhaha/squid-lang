"""Code generation and runtime laws for the rasterizer reductions."""

from pathlib import Path
import re
import subprocess
import tempfile
import unittest

from support import COMPILER, HERE, ROOT, cli, with_calls, without_generation_checks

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
        return module, with_calls(wat)

    def report(self, source):
        result = subprocess.run(
            [COMPILER, "build-project", source, self.work / "reported.wasm",
             "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq", "--report-alloc"],
            capture_output=True, text=True, check=True)
        return result.stderr

    def test_kernel_ranges(self):
        module, wat = self.build("kernel_ranges")
        self.assertEqual(body(wat, "curves").count("call $named.transform#"), 2)
        pre, loop = body(wat, "transform").split("loop ")
        self.assertEqual(pre.count("f32.sub"), 2)
        self.assertEqual(loop.count("f32.sub"), 2)
        self.assertIn("f32.div", loop)
        self.assertRegex(body(wat, "select_min"), r"f32.lt\s+select")
        self.assertEqual(cli("run", module, "curves", "0"), "0.0")
        self.assertEqual(cli("run", module, "curves", "2"), "26.9375")
        self.assertEqual(cli("run", module, "curves", "5"), "110.09601")

        self.assertIn("i64.lt_u", body(wat, "adjacent"))
        for fn in ("adjacent", "offset", "guarded", "scan"):
            self.assertNotIn("unreachable", without_generation_checks(body(wat, fn)))
        for fn, data, result in [
            ("adjacent", "#[1, 3, 5]", "8"),
            ("adjacent", "#[4294967295]", "0"),
            ("adjacent", "#[1, 5]", "0"),
            ("offset", "#[0, 3]", "0"),
            ("offset", "#[1, 2, 3, 4, 5]", "5"),
            ("guarded", "#[3, 4, 5]", "12"),
            ("scan", "#[1, 2, 3]", "3"),
            ("scan", "#[]", "0"),
            ("short", "0", "true"),
        ]:
            self.assertEqual(cli("run", module, fn, data), result)
        # `short` short-circuits the `or` directly via `br_if` before `i32.div_u`.
        self.assertRegex(body(wat, "short"), r"i32\.eq\s+br_if[\s\S]*i32\.div_u")
        self.assertIn("if (result i32)", body(wat, "scan"))

    def test_runtime_checked_offsets(self):
        # Exercise the backend independently of proofs required by [] syntax.
        def checked(source):
            return source.replace("return a[i] + a[i + 1]", "return (a.at i) + (a.at (i + 1))").replace(
                "return a[i + 3]", "return (a.at i) + (a.at (i + 3))")

        module, wat = self.build("kernel_ranges", "checked", checked)
        for fn in ("adjacent", "offset"):
            self.assertNotIn("unreachable", without_generation_checks(body(wat, fn)))
        self.assertEqual(cli("run", module, "adjacent", "#[1, 3, 5]"), "8")
        self.assertEqual(cli("run", module, "offset", "#[1, 2, 3, 4, 5]"), "7")

        # Subtraction alone can wrap, so neither the base nor the endpoint
        # is safe without the matching guard.
        short, short_wat = self.build("kernel_ranges", "underflow", lambda source: checked(source).replace(
            "a.length >= 3 and ", ""))
        self.assertIn("unreachable", without_generation_checks(body(short_wat, "offset")))
        cli("run", short, "offset", "#[1]", status=3)

        def remaining(source):
            return checked(source).replace(
                "a.length >= 3 and i < a.length - 3", "i <= a.length and a.length - i >= 4")

        rest, rest_wat = self.build("kernel_ranges", "remaining", remaining)
        self.assertNotIn("unreachable", without_generation_checks(body(rest_wat, "offset")))
        self.assertEqual(cli("run", rest, "offset", "#[1, 2, 3, 4, 5]"), "7")
        self.assertEqual(cli("run", rest, "offset", "#[4294967295]"), "0")

    def test_cursor_window_fallback(self):
        module, wat = self.build("kernel_ranges")
        code = body(wat, "blocks")
        self.assertEqual(code.count("i64.le_u"), 2)
        fast, checked = code.split("i64.le_u")[-1].split("loop ")[1:]
        self.assertEqual(fast.count("v128.load"), 2)
        self.assertIn("i64.store", fast)
        self.assertNotIn("unreachable", fast)
        self.assertIn("unreachable", checked)
        for n in (0, 1, 2):
            expected = ([3] + [0] * 7) * n + [0] * (16 - 8 * n)
            self.assertEqual(cli("run", module, "blocks", str(n)), "#" + str(expected))
        for n in ("3", "536870913"):
            cli("run", module, "blocks", n, status=3)

        # A failed precondition cannot force an early trap on a skipped store.
        skipped, _ = self.build("kernel_ranges", "skipped", lambda s: s.replace(
            "let dst = Array.create 16", "let dst = Array.create 1").replace(
            "if simd.any_true bits:", "if not (simd.any_true bits):"))
        self.assertEqual(cli("run", skipped, "blocks", "2"), "#[0]")
        _, continued = self.build("kernel_ranges", "continued", lambda s: s.replace(
            "    i := self + 8", "    if j == 0: continue\n    i := self + 8"))
        self.assertNotIn("i64.le_u", body(continued, "blocks"))

    def test_kernel_overflow_and_empty_loops(self):
        # A wrapping endpoint cannot prove that the *base* is in bounds.
        wrapping, wat = self.build("kernel_ranges", "wrap", lambda s: s.replace(
            "i < a.length and i + 1 < a.length", "i + 1 < a.length").replace("return a[i] + a[i + 1]", "return a.at i"))
        self.assertIn("unreachable", body(wat, "adjacent"))
        cli("run", wrapping, "adjacent", "#[4294967295]", status=3)

        def extra_checks(source):
            return source + """
io division (n: U32): U32 =>
  let x = 0
  for i in 0..n:
    x := self + 42 / n + i
  return x

io varying (n: U32): U32 =>
  let x = 1
  for i in 0..n:
    let y = x + 3
    x := y * 2 + i
  return x

io pair (n: U32): Bool =>
  if n == 0 or n + 4 < 8: return true
  return false

io min_bits (bits: U32): U32 =>
  let x = F32.from_bits bits
  let y = 0.0
  return F32.to_bits (if x < y then x else y)
"""

        module, wat = self.build("kernel_ranges", "extra", extra_checks)
        self.assertEqual(cli("run", module, "division", "0"), "0")
        self.assertEqual(cli("run", module, "division", "3"), "45")
        self.assertEqual(cli("run", module, "varying", "3"), "54")
        self.assertIn("if (result i32)", body(wat, "pair"))
        # Both -0 and NaN must select the second operand (+0).
        for bits in (0x80000000, 0x7FC00001, 0xBF800000):
            expected = 0
            if bits == 0xBF800000:
                expected = bits
            self.assertEqual(cli("run", module, "min_bits", str(bits)), str(expected))

        # A call-free multi-use loop helper with an else-less if must still
        # inline into a worker loop rather than introducing a per-row call.
        def leaf_loop_helper(source):
            return source + """
func step_fill (a: own #[U32]) -> (i: U32) -> (hi: U32) -> (v: U32): #[U32] =>
  if i < a.length:
    a[i] := self + v
  let k = i + 1
  while k < hi:
    if k < a.length:
      a[k] := self + v
    k := self + 1
  return a

func run_steps (a: own #[U32]) -> (n: U32): #[U32] =>
  for i in 0..n:
    if i % 2 == 0:
      a := step_fill self i (i + 2) 1
    else:
      a := step_fill self i (i + 2) 2
  return a

io leaf_loop (n: U32): #[U32] =>
  let a = Array.create 6 0
  return run_steps a n
"""

        leaf_mod, leaf_wat = self.build("kernel_ranges", "leaf_loop", leaf_loop_helper)
        self.assertNotIn("call $worker.1", leaf_wat)
        self.assertNotIn("call $named.step_fill#", leaf_wat)
        self.assertEqual(cli("run", leaf_mod, "leaf_loop", "4"), "#[1, 3, 3, 3, 2, 0]")

    def test_spark_carry(self):
        module, wat = self.build("spark_carry")
        for fn in ("main", "resize", "guarded"):
            code = body(wat, fn)
            self.assertNotIn("call $runtime.check", code)
            self.assertGreater(code.index("call $runtime.create"), code.index("loop "))
        skipped, _ = self.build("spark_carry", "skipped", lambda source: source.replace(
            "if i % 2 == 0:", "if i > n:"))
        self.assertEqual(cli("run", skipped, "guarded", "3"), "#[]")
        subprocess.run(["node", HERE / "raster_loops.mjs", "spark", module], check=True)

    def test_spark_carry_beside_a_fork(self):
        fork = """
io speculate (n: U32): U32 =>
  let xs = #[n]
  let score = fork xs:
    xs[0] := 3
    return xs[0]
  return score + xs[0]
"""
        module, _ = self.build("spark_carry", "spark_carry_fork", lambda text: text + fork)
        self.assertEqual(cli("run", module, "speculate", "5"), "8")
        subprocess.run(["node", HERE / "raster_loops.mjs", "spark", module], check=True)

    def test_vector_result(self):
        module, wat = self.build("vector_result")
        main = body(wat, "main")
        self.assertIn("v128.any_true", main)
        self.assertNotIn("f32.const nan", main)
        self.assertNotIn("i64x2.extract_lane", main)
        self.assertIn("i8x16.extract_lane_u 12", main)
        blit = body(wat, "blit").rsplit("loop ", 1)[1].split("i32.const 49152", 1)[0]
        self.assertEqual(blit.count("v128.load"), 2)
        self.assertEqual(blit.count("unreachable"), 2)
        self.assertNotIn("call $runtime.check", blit)
        self.assertEqual(cli("run", module, "main", "0"), "1")
        self.assertEqual(cli("run", module, "main", "7"), "15")
        self.assertEqual(cli("run", module, "blit", "0"), "#[]")
        self.assertEqual(cli("run", module, "blit", "1"), "#[3, 0, 0, 0, 0, 0, 0, 0]")

        def observe(source):
            return source.replace("let (y, bytes) = lanes x", "let (first, _, _, _) = bits").replace(
                "F32.to_u32 y + U8.to_u32 (simd.u8_extract 12 bytes)", "first")

        raw, code = self.build("vector_result", "observe", observe)
        self.assertIn("f32.const nan", body(code, "main"))
        self.assertEqual(cli("run", raw, "main", "0"), str(0x7FC00000))
        payload, _ = self.build("vector_result", "payload", lambda source: observe(source).replace(
            "simd.f32_splat (x / x)", "simd.f32_from_bits (simd.u32_splat n)"))
        self.assertEqual(cli("run", payload, "main", str(0x7FA12345)), str(0x7FA12345))

    def test_row_window(self):
        module, wat = self.build("row_window")
        main = body(wat, "main")
        self.assertIn("i64.gt_u", main.split("loop ", 1)[0])
        inner = main.rsplit("loop ", 1)[1].split("i32.store", 1)[0]
        self.assertEqual(inner.count("i32.load8_u"), 4)
        self.assertNotIn("unreachable", inner)
        conditional, _ = self.build("row_window", "conditional", lambda source: source.replace(
            "  let p =", "  if stride == 9: return 7\n  let p ="))
        subprocess.run(["node", HERE / "raster_loops.mjs", "window", module, conditional], check=True)

    def test_packed(self):
        module, wat = self.build("packed_stream")
        self.assertEqual(cli("run", module, "main", "4"), "11")
        self.assertEqual(cli("run", module, "scalar_sum", "3"), "4")
        # Four field buffers, with no additional contiguous array for the call.
        self.assertEqual(body(wat, "scan").count("call $runtime.open_array"), 4)
        self.assertNotIn("call $runtime.open_array", body(wat, "scalar_sum"))
        self.assertNotIn("call $runtime.check", body(wat, "scan").split("loop ", 1)[1])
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
        self.assertNotIn("call $named.byte#", wat)
        self.assertNotIn("call $named.signed#", wat)
        mixed = body(wat, "mixed")
        self.assertIn("f32.neg", mixed)
        self.assertNotIn("f32.sub", mixed)
        self.assertNotIn("global.set", mixed.split("loop ", 1)[1].split("call $runtime.push", 1)[0])
        self.assertEqual(cli("run", module, "main", "#[1, 2, 3]"), "12.0")
        self.assertEqual(cli("run", module, "mixed", "#[5, 3, 1, 2]"), "#[5.0, 2.0, 2.0, 260.0]")
        self.assertEqual(cli("run", module, "first", "#[5]"), "5.0")
        report = self.report(FIXTURES / "coordinate_stream.sq")
        self.assertRegex(report, r"opt: parallel-batch .*outcome=declined reason=may-allocate")
        control = HERE / "compiler/pure_lazy_use_dispatches_via_squid_par_and_runs_aot_multithreaded.sq"
        self.assertRegex(self.report(control), r"opt: parallel-batch .*outcome=known reason=worker")
        # A host finds the captured arrays by this tag (SQ2). SQ1, 0x5311, had other slots.
        cli("build", control, self.work / "parallel.wasm", "--no-cache")
        wat = subprocess.check_output(["wasm2wat", "--enable-all", self.work / "parallel.wasm"], text=True)
        constants = [int(value) for value in re.findall(r"i32\.const (\d+)", wat)]
        self.assertEqual({value >> 16 for value in constants if value >> 24 == 0x53}, {0x5312})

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
