"""Collection syntax and direct writes agree on order, ownership and results."""

from pathlib import Path
import subprocess
import tempfile
import unittest

from support import COMPILER, ROOT, ProjectClient
from test_wave28_streams_guards import emitted_body


RUN = """
const assert = require("node:assert/strict");
const bytes = require("node:fs").readFileSync(process.argv[1]);
const guest = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
function check(name, n, expected) {
  const result = guest[name](n);
  if (Array.isArray(expected)) {
    const words = new Uint32Array(guest["squid:memory"].buffer, result, expected.length + 1);
    assert.deepEqual([...words], [expected.length, ...expected], name);
  } else {
    assert.equal(result, expected, name);
  }
  guest["squid:finish_invocation"]();
}
for (const n of [0, 1, 23, 4096]) {
  const out = [];
  for (let i = 0; i < n; i++) out.push(i, n, i + 1, i * 2);
  for (const name of ["method", "named", "intrinsic"]) check(name, n, out);
  check("observe", n, [n, 2, 2, n, 2]);
  check("stop", n, n ? Math.floor(12 / n) : 7);
  check("custom", n, [n, n, 1, n, 7]);
  check("segments", n, [1, 2, 3, n, n + 1, n, n + 2, 99]);
}
"""


class CollectionSegments(unittest.TestCase):
    def test_literal_extend(self):
        source = ROOT / "compiler-goose/tests/fixtures/collection_segments.sq"
        with tempfile.TemporaryDirectory() as work:
            output = Path(work) / "program.wasm"
            subprocess.run([COMPILER, "build-project", source, output,
                            "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq"],
                           check=True, stdout=subprocess.PIPE, timeout=60)
            subprocess.run(["node", "-e", RUN, output], check=True, timeout=30)
            wat = subprocess.check_output(["wasm2wat", output], text=True, timeout=30)
            for name in ("method", "named", "intrinsic"):
                with self.subTest(name=name):
                    body = emitted_body(wat, name)
                    self.assertIn("loop", body)
                    self.assertNotIn("call $runtime.open_array", body.split("loop", 1)[1])

    def test_spread_limits(self):
        entry = ROOT / "compiler-goose/tests/fixtures/collection_segments.sq"
        with ProjectClient(executable=COMPILER, entry=entry, std_root=ROOT / "std",
                           prelude=ROOT / "std/prelude.sq") as client:
            bad = client.build(sources={entry: """
io run (n: U32): #[U32] => #[...#[n], ...#[3] | x <- 0..2]
"""})
            self.assertFalse(bad.success)
            self.assertEqual(bad.diagnostics[0]["code"], "GPU_FRONTEND_SYNTAX_ERROR")
            # A single span fits. Copying that span twice must use the stage budget.
            source = """
func calc () =>
  let xs = @array.fill 90000 1u32
  let out = #[...xs]
  return out.length

io run (n: U32): U32 => #run (calc ())
"""
            good = client.build(sources={entry: source})
            self.assertTrue(good.success, good.diagnostics)
            over = client.build(sources={entry: source.replace("...xs", "...xs, ...xs")})
            self.assertFalse(over.success)
            self.assertIn("evaluation budget", over.diagnostics[0]["message"])
