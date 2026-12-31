"""The graph and its word abbreviations compile unchanged Squid through ABI 8."""

import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from support import COMPILER, ROOT, cli
from test_codegen import named_body


FIXTURE = ROOT / "benchmarks/squid-four/primitives.sq"
RUN = Path(__file__).with_name("three.mjs")
STRICT = "--squid-three-only"
BITS = "--squid-three-bits"
MIXED = "--squid-three"


def build(src, out, *flags, check=True):
    return subprocess.run([COMPILER, "build-project", src, out, "--std-root", ROOT / "std",
                           "--prelude", ROOT / "std/prelude.sq", "--report-alloc", *flags],
                          capture_output=True, check=check, text=True, timeout=90)


class PrimitiveBackend(unittest.TestCase):
    def test_graph_is_the_only_body_emitter(self):
        with tempfile.TemporaryDirectory() as work:
            images = []
            for name, options in (("normal", []), ("words", [STRICT]), ("bits", [STRICT, BITS])):
                out = Path(work) / (name + ".wasm")
                images.append(out)
                result = build(FIXTURE, out, *options)
                reports = [line for line in result.stderr.splitlines() if line.startswith("three: ")]
                if not options:
                    self.assertFalse(reports)
                    continue
                self.assertEqual(len(reports), 36)
                self.assertTrue(all(line.startswith("three: body ") for line in reports), reports)
                self.assertEqual(sum("loop=1" in line for line in reports), 11)
                self.assertEqual(sum("stream=1" in line for line in reports), 9)
                wat = subprocess.check_output(["wasm2wat", out], text=True)
                plus = named_body(wat, "plus")
                if BITS in options:
                    self.assertNotIn("i32.add", plus)
                    self.assertIn("select", plus)
                    self.assertNotIn("i32.div", named_body(wat, "quotient"))
                else:
                    self.assertIn("i32.add", plus)
                self.assertIn("loop", named_body(wat, "swap"))
                self.assertNotIn("load8", named_body(wat, "count_only"))
                self.assertNotIn("load8", named_body(wat, "discarded"))
                self.assertIn("unreachable", named_body(wat, "discarded"))
            checked = subprocess.check_output(["node", RUN, *images], text=True, timeout=90)
            self.assertEqual(json.loads(checked), {"guests": 3, "checked": 213661})

    def test_decline_before_emitting_effects_or_traps(self):
        with tempfile.TemporaryDirectory() as work:
            src = Path(work) / "guard.sq"
            src.write_text("""io quotient (n: U32): U32 => (n + 1) / (n - 7)
io guarded (n: U32): U32 => if n != 0 and 4u32 / n > 1 then 11 else 17
io owned (n: U32): #[U32] => #[i + 1u32 | i <- 0u32..n]
""")
            rejected = Path(work) / "strict.wasm"
            failure = build(src, rejected, STRICT, check=False)
            self.assertNotEqual(failure.returncode, 0)
            self.assertFalse(rejected.exists())
            diagnostic = json.loads(failure.stdout.splitlines()[0])
            self.assertIn("squid-three-only cannot lower", diagnostic["message"])
            self.assertLess(diagnostic["start"], diagnostic["end"])
            for index, flags in enumerate(([MIXED], [BITS])):
                output = Path(work) / f"mixed-{index}.wasm"
                report = build(src, output, *flags).stderr
                self.assertIn("three: residual", report)
                self.assertIn("three: region", report)
                subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const { invoke } = loadGuest(process.argv[2]);
assert.deepEqual([...invoke("owned", 3, Uint32Array)], [1, 2, 3]);
assert.equal(invoke("guarded", 0), 17);
assert.equal(invoke("guarded", 1), 11);
assert.throws(() => invoke("quotient", 7), WebAssembly.RuntimeError);
""", RUN.with_name("instance.mjs").as_uri(), output], check=True, timeout=30)

    def test_cli_passes_experiment_options(self):
        for flags in ([MIXED], [STRICT], [STRICT, BITS]):
            self.assertEqual(cli("run", FIXTURE, "swap", "8", *flags), "1973")

    def test_aligned_inputs_in_checked_worker(self):
        with tempfile.TemporaryDirectory() as work:
            src = Path(work) / "aligned.sq"
            src.write_text("""@[noinline]
func zip (left: #[U32]) -> (right: #[U32]): U32 =>
  let end = if left.length < right.length then left.length else right.length
  let sum = 0u32
  for i in 0u32..end:
    sum := self + (left.at i ^ right.at i)
  return sum

io align (xs: #[U32]): U32 =>
  let ys: #[U32] = #[15, 17, 7, 42]
  return zip xs ys
""")
            for name, flag in (("words", MIXED), ("bits", BITS)):
                image = Path(work) / (name + ".wasm")
                report = build(src, image, flag).stderr
                self.assertIn("three: residual", report)  # The wrapper owns an array.
                self.assertRegex(report, r"three: body .*loop=1 stream=2 collect=0 reads=2 ")
                subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const { invoke } = loadGuest(process.argv[2]);
for (let n = 0; n < 128; ++n) {
  const xs = Uint32Array.from({length: n}, (_, k) => k * 31 + 29);
  const expected = xs.subarray(0, 4).reduce((a, x, i) => a + (x ^ [15, 17, 7, 42][i]), 0);
  assert.equal(invoke("align", xs), expected);
}
""", RUN.with_name("instance.mjs").as_uri(), image], check=True, timeout=30)

    def test_collection_drivers(self):
        source = FIXTURE.with_name("collect.sq")
        with tempfile.TemporaryDirectory() as work:
            for name, flags in (("normal", []), ("words", [STRICT]), ("bits", [STRICT, BITS])):
                image = Path(work) / (name + ".wasm")
                report = build(source, image, "--heap-mb", "1", "--transport-mb", "16", *flags).stderr
                if flags:
                    self.assertEqual(report.count("three: body "), 5)
                    self.assertEqual(report.count("collect=1"), 4)
                subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const { invoke } = loadGuest(process.argv[2]);
const rows = Buffer.from("a\\r\\n\\nb\\r\\u2028\\u2029z\\r");
assert.deepEqual([...invoke("starts", rows, Uint32Array)], [0, 3, 4, 6, 9, 12, 14]);
assert.equal(invoke("count", rows), 7);
assert.deepEqual([...invoke("starts", Buffer.alloc(0), Uint32Array)], [0]);
assert.deepEqual([...invoke("select", Uint32Array.of(1, 42, 0, 2), Uint32Array)], [0, 1, 0, 8]);
for (const [fn, n] of [["even", 262144], ["all", 131071]]) {
  const result = invoke(fn, n, Uint32Array);
  assert.equal(result.length, 131072);
  assert.equal(result.at(-1), n - 1);
  assert.throws(() => invoke(fn, n + 1, Uint32Array), WebAssembly.RuntimeError);
  assert.equal(invoke(fn, n, Uint32Array).length, result.length);
}
""", RUN.with_name("instance.mjs").as_uri(), image], check=True, timeout=30)

    def test_collection_observations(self):
        examples = FIXTURE.parent.parent / "collection-fusion"
        with tempfile.TemporaryDirectory() as work:
            src = Path(work) / "observations.sq"
            cases = FIXTURE.with_name("clock.sq").read_text()
            src.write_text(cases.split("io discarded ")[0] + "\n".join(
                (examples / (name + ".sq")).read_text() for name in ("filtered_count", "mapped_sum")))
            for name, flags in (("words", [STRICT]), ("bits", [STRICT, BITS])):
                image = Path(work) / (name + ".wasm")
                report = build(src, image, "--heap-mb", "32", *flags).stderr
                self.assertEqual(report.count("budget=1 reason=ok"), 7)
                wat = subprocess.check_output(["wasm2wat", image], text=True)
                for entry in ("exact", "direct", "twice", "explicit"):
                    self.assertNotIn("loop", named_body(wat, entry))
                subprocess.run(["node", "-e", """
const assert = require("node:assert/strict");
const mod = new WebAssembly.Module(require("node:fs").readFileSync(process.argv[1]));
const invoke = (name, n) => new WebAssembly.Instance(mod).exports[name](n) >>> 0;
for (const name of ["direct", "exact", "twice", "explicit"]) {
  const limit = (name === "exact" || name === "direct") ? 1 << 23 : 1 << 22;
  assert.equal(invoke(name, limit), limit);
  assert.throws(() => invoke(name, limit + 1), WebAssembly.RuntimeError);
}
for (const n of [0, 1, 2, 31, 32, 63, 512]) {
  let count = 0, sum = 0;
  for (let i = 0; i < n; ++i) {
    count += ((Math.imul(i, 1664525) + 1013904223) & 7) < 3;
    sum = (sum + 2 * (Math.imul(i, i) + n)) >>> 0;
  }
  assert.equal(invoke("selected", n), Math.ceil(n / 2));
  assert.equal(invoke("filtered_count", n), count);
  assert.equal(invoke("mapped_sum", n), sum);
}
""", image], check=True, timeout=30)
            # The heap shape is part of the proof. A small heap must decline.
            skipped = build(src, Path(work) / "small.wasm", "--heap-mb", "1", MIXED).stderr
            self.assertIn("reason=resource-budget", skipped)
            self.assertNotIn("budget=1 reason=ok", skipped)
