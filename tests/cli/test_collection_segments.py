"""Collection syntax and direct writes agree on order, ownership and results."""

from pathlib import Path
import subprocess
import tempfile
import unittest

from support import COMPILER, ROOT, ProjectClient, cli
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

    def test_host_view_packed_spreads(self):
        source = """@[noinline]
func spread_view (v: &[U32]): #[U32] =>
  let p: %[U32] = %[7u32, ...v, ...v]
  let out: #[U32] = #[]
  for x in p:
    out := self.push x
  return out

io direct_spread (xs: &[U32]): #[U32] =>
  let p: %[U32] = %[7u32, ...xs, ...xs]
  let out: #[U32] = #[]
  for x in p:
    out := self.push x
  return out

io subslice_spread (xs: &[U32]): #[U32] =>
  if xs.length < 3: return #[]
  let sub = &xs[1..3]
  let p: %[U32] = %[9u32, ...sub, ...&xs[2..], 99u32]
  let out: #[U32] = #[]
  for x in p:
    out := self.push x
  return out

io mixed_views (xs: &[U32]): #[U32] =>
  let guest = #[50u32, 60]
  let a = spread_view xs
  let b = spread_view &guest[..]
  return #[...a, ...b]
"""
        with tempfile.TemporaryDirectory() as work:
            src = Path(work) / "host_views.sq"
            wasm = Path(work) / "host_views.wasm"
            src.write_text(source)
            subprocess.run([COMPILER, "build-project", src, wasm,
                            "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq"],
                           check=True, stdout=subprocess.PIPE, timeout=60)
            self.assertEqual(cli("run", wasm, "direct_spread", "#[]"), "#[7]")
            self.assertEqual(cli("run", wasm, "direct_spread", "#[10, 20, 30]"), "#[7, 10, 20, 30, 10, 20, 30]")
            self.assertEqual(cli("run", wasm, "subslice_spread", "#[10, 20, 30, 40]"), "#[9, 20, 30, 30, 40, 99]")
            self.assertEqual(cli("run", wasm, "mixed_views", "#[]"), "#[7, 7, 50, 60, 50, 60]")
            self.assertEqual(cli("run", wasm, "mixed_views", "#[1, 2]"), "#[7, 1, 2, 1, 2, 7, 50, 60, 50, 60]")

    def test_fork_rollback_after_truncate_and_extend(self):
        source = """type Pair is data = $Pair { a: U32, b: U32 }

io const_extend (n: U32): #[U32] =>
  let xs: #[U32] = #[]
  xs := self.reserve 8
  xs := self.extend #[11u32, 22, 33]
  let spec = fork xs:
    xs := self.truncate 1
    xs := self.extend #[77u32, 88]
    let sum = 0u32
    for x in xs:
      sum := self + x
    return sum
  return #[spec, ...xs]

io dyn_extend (n: U32): #[U32] =>
  let xs: #[U32] = #[]
  xs := self.reserve 8
  xs := self.extend #[11u32, 22, 33]
  let more = #[n, n + 1]
  let spec = fork xs:
    xs := self.truncate 1
    xs := self.extend more
    let sum = 0u32
    for x in xs:
      sum := self + x
    return sum
  return #[spec, ...xs]

io grow_extend (n: U32): #[U32] =>
  let xs: #[U32] = #[]
  xs := self.reserve 2
  xs := self.extend #[11u32, 22]
  let spec = fork xs:
    xs := self.truncate 1
    xs := self.extend #[n, n + 1, n + 2, n + 3, n + 4]
    return xs.length
  return #[spec, ...xs]

io flat_packed_extend (n: U32): #[U32] =>
  let xs: %[U32] = %[]
  xs := self.reserve 8
  xs := self.extend %[11u32, 22, 33]
  let more: %[U32] = %[n, n + 1]
  let spec = fork xs:
    let (xs1, _) = xs.pop
    let (xs2, _) = xs1.pop
    xs := xs2.extend more
    let sum = 0u32
    for x in xs:
      sum := self + x
    return sum
  let out: #[U32] = #[spec]
  for x in xs:
    out := self.push x
  return out

io soa_packed_extend (n: U32): #[U32] =>
  let xs: %[Pair] = %[]
  xs := self.reserve 8
  xs := self.extend %[$Pair { a: 11u32, b: 1u32 }, $Pair { a: 22u32, b: 2u32 }, $Pair { a: 33u32, b: 3u32 }]
  let more: %[Pair] = %[$Pair { a: n, b: 9u32 }, $Pair { a: n + 1, b: 10u32 }]
  let spec = fork xs:
    let (xs1, _) = xs.pop
    let (xs2, _) = xs1.pop
    xs := xs2.extend more
    let sum = 0u32
    for p in xs:
      sum := self + p.a + p.b
    return sum
  let out: #[U32] = #[spec]
  for p in xs:
    out := self.push p.a
    out := self.push p.b
  return out
"""
        with tempfile.TemporaryDirectory() as work:
            src = Path(work) / "fork_extend.sq"
            wasm = Path(work) / "fork_extend.wasm"
            src.write_text(source)
            subprocess.run([COMPILER, "build-project", src, wasm,
                            "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq"],
                           check=True, stdout=subprocess.PIPE, timeout=60)
            self.assertEqual(cli("run", wasm, "const_extend", "77"), "#[176, 11, 22, 33]")
            self.assertEqual(cli("run", wasm, "dyn_extend", "77"), "#[166, 11, 22, 33]")
            self.assertEqual(cli("run", wasm, "grow_extend", "77"), "#[6, 11, 22]")
            self.assertEqual(cli("run", wasm, "flat_packed_extend", "77"), "#[166, 11, 22, 33]")
            self.assertEqual(cli("run", wasm, "soa_packed_extend", "77"), "#[186, 11, 1, 22, 2, 33, 3]")
