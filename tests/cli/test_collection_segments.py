"""Collection syntax and direct writes agree on order, ownership and results."""

import json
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


FUSION = ROOT / "benchmarks/collection-fusion"


def build_collections(src, output, *options):
    return subprocess.run([COMPILER, "build-project", src, output, "--std-root", ROOT / "std",
                           "--prelude", ROOT / "std/prelude.sq", "--runtime-index-checks",
                           "--report-alloc", *options], check=True, text=True, timeout=60,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE).stderr


class CollectionSegments(unittest.TestCase):
    def test_scalar_consumers(self):
        for name in ("mapped_sum", "filtered_count"):
            with self.subTest(name=name), tempfile.TemporaryDirectory() as work:
                source = FUSION / (name + ".sq")
                output = Path(work) / "program.wasm"
                report = build_collections(source, output)
                destination = "sum" if name == "mapped_sum" else "count"
                self.assertIn(f"destination={destination} temporaries=0 checks=resource-limit", report)
                subprocess.run(["node", "-e", """
const assert = require("node:assert/strict");
const bytes = require("node:fs").readFileSync(process.argv[1]);
const guest = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
const name = process.argv[2];
for (const n of [0, 1, 17, 4096, 65536, 65537]) {
  let expected = 0;
  for (let i = 0; i < n; ++i) {
    expected = (expected + (name === "mapped_sum" ? 2 * (i * i + n)
      : +(((i * 1664525 + 1013904223) & 7) < 3))) >>> 0;
  }
  assert.equal(guest[name](n) >>> 0, expected);
  guest["squid:finish_invocation"]();
}
if (name === "mapped_sum") {
  assert.throws(() => guest[name](16777217), WebAssembly.RuntimeError);
}
""", output, name], check=True, timeout=30)
                wat = subprocess.check_output(["wasm2wat", output], text=True)
                body = emitted_body(wat, name)
                self.assertEqual(body.count("loop"), 1)
                self.assertNotRegex(body, r"\bcall\b|\bi32\.(load|store)|memory\.grow")

    def test_collection_small_heap(self):
        with tempfile.TemporaryDirectory() as work:
            output = Path(work) / "small.wasm"
            report = build_collections(FUSION / "mapped_sum.sq", output, "--heap-mb", "1")
            self.assertIn("destination=array temporaries=1 checks=stored reason=resource-budget", report)
            subprocess.run(["node", "-e", """
const assert = require("node:assert/strict");
const bytes = require("node:fs").readFileSync(process.argv[1]);
const guest = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
assert.throws(() => guest.mapped_sum(131073), WebAssembly.RuntimeError);
""", output], check=True, timeout=30)

    def test_collection_fallbacks(self):
        source = """
io discarded (n: U32): U32 =>
  return #[10u32 / (n - i) | i <- 0u32..4u32, i < 3u32].length

io competing (n: U32): U32 =>
  let xs = #[10u32 / (n - i) | i <- 0u32..4u32]
  let out = #[x % (x - 10u32) | x <- xs]
  let sum = 0u32
  for x in out:
    sum := self + x
  return sum

io reused (n: U32): U32 =>
  let xs = #[i + n | i <- 0u32..n]
  let sum = 0u32
  for x in xs:
    sum := self + x
  return sum + xs.length

io offset (n: U32): U32 =>
  let xs = #[i + n | i <- 0u32..n]
  let view = &xs[1..]
  let out = #[x * 2u32 | x <- view]
  let sum = 0u32
  for x in out:
    sum := self + x
  return sum

func pair (n: U32): (U32, #[U32]) =>
  let xs = #[i * i + n | i <- 0u32..n]
  let out = #[x * 2u32 | x <- xs]
  let sum = 0u32
  for x in out:
    sum := self + x
  return (sum, out)

io escaped (n: U32): #[U32] =>
  let (sum, out) = pair n
  return #[sum, ...out]
"""
        with tempfile.TemporaryDirectory() as work:
            src = Path(work) / "fallback.sq"
            output = src.with_suffix(".wasm")
            src.write_text(source)
            report = build_collections(src, output)
            self.assertIn("reason=non-total-element", report)
            self.assertIn("reason=reused-or-captured", report)
            wat = subprocess.check_output(["wasm2wat", output], text=True)
            for name in ("discarded", "competing", "reused", "offset"):
                self.assertIn("call $runtime.create_empty", emitted_body(wat, name))
            subprocess.run(["node", "-e", """
const assert = require("node:assert/strict");
const mod = new WebAssembly.Module(require("node:fs").readFileSync(process.argv[1]));
const fresh = () => new WebAssembly.Instance(mod).exports;
assert.throws(() => fresh().discarded(1), /divide by zero/);
assert.equal(fresh().discarded(3), 3);  // the rejected last element would trap
// The first consumer remainder traps at i=0, but the producer must finish first.
assert.throws(() => fresh().competing(1), /divide by zero/);
assert.throws(() => fresh().competing(4), /remainder by zero/);
assert.equal(fresh().reused(4), 26);
assert.equal(fresh().offset(4), 36);
const guest = fresh();
const address = guest.escaped(4);
assert.deepEqual([...new Uint32Array(guest["squid:memory"].buffer, address, 6)],
                 [5, 60, 8, 10, 16, 26]);
""", output], check=True, timeout=30)

    def test_squid_four_length(self):
        source = ROOT / "benchmarks/squid-four/clock.sq"
        self.assertEqual(cli("run", source, "exact", "37", "--squid-four"), "37")
        with tempfile.TemporaryDirectory() as work:
            sample = Path(work) / "length.sq"
            sample.write_text('test "length" => #[i + 1u32 | i <- 0u32..7u32].length == 7u32\n')
            self.assertEqual(json.loads(cli("test", sample, "--squid-four", "--json"))["testsPassed"], 1)
            output = Path(work) / "clock.wasm"
            results = {}
            for tag, flags in (("normal", []), ("four", ["--squid-four"])):
                report = build_collections(source, output, "--heap-mb", "32", *flags)
                wat = subprocess.check_output(["wasm2wat", output], text=True)
                for name in ("direct", "exact", "twice", "explicit"):
                    body = emitted_body(wat, name)
                    if flags:
                        self.assertNotRegex(body, r"\b(call|loop)\b|i32\.(load|store)")
                        self.assertIn("unreachable", body)
                    else:
                        self.assertIn("loop", body)
                self.assertIn("reason=non-total-element", report)
                self.assertIn("loop", emitted_body(wat, "selected"))
                self.assertIn("call $runtime.create_empty", emitted_body(wat, "filtered_map"))
                results[tag] = subprocess.check_output(["node", "-e", """
const assert = require("node:assert/strict");
const mod = new WebAssembly.Module(require("node:fs").readFileSync(process.argv[1]));
function invoke(name, n) {
  const guest = new WebAssembly.Instance(mod).exports;
  const result = guest[name](n);
  guest["squid:finish_invocation"]();
  return result;
}
for (const n of [0, 1, 3, 8, 63, 4096]) {
  assert.equal(invoke("selected", n), Math.ceil(n / 2));
  assert.equal(invoke("reused", n), 2 * n);
  assert.equal(invoke("filtered_map", n), Math.ceil(n / 3));
}
for (const name of ["discarded", "discarded_map"]) {
  assert.equal(invoke(name, 0), 0);
  assert.throws(() => invoke(name, 3), /divide by zero/);
}
for (const [name, limit] of [["direct", 8388608], ["exact", 8388608], ["twice", 4194304], ["explicit", 4194304]]) {
  for (const n of [0, 1, 3, 64, limit - 1, limit]) {
    const value = invoke(name, n);
    assert.equal(value, n);
    console.log(name, value);
  }
  assert.throws(() => invoke(name, limit + 1), WebAssembly.RuntimeError);
  assert.throws(() => invoke(name, 0xffffffff), WebAssembly.RuntimeError);
}
""", output], timeout=30)
            self.assertEqual(results["normal"], results["four"])
            report = build_collections(source, output, "--heap-mb", "1", "--squid-four")
            self.assertIn("reason=resource-budget", report)
            wat = subprocess.check_output(["wasm2wat", output], text=True)
            self.assertIn("loop", emitted_body(wat, "exact"))

    def test_collection_forms_and_edits(self):
        push = """
io push (n: U32): U32 =>
  let xs: #[U32] = #[]
  for i in 0u32..n:
    xs := self.push (i * i + n)
  let out: #[U32] = #[]
  for x in xs:
    out := self.push (x * 2u32)
  let sum = 0u32
  for x in out:
    sum := self + x
  return sum
"""
        helper = "func append_one (xs: own #[U32]) -> (x: U32): #[U32] => @storage.push xs x\n"
        helper += push.replace("io push", "io helper").replace("self.push", "append_one self")
        count = (FUSION / "filtered_count.sq").read_text()
        source = push + helper + count.replace("filtered_count", "none").replace("< 3", "< 0")
        source += count.replace("filtered_count", "all").replace("< 3", "< 8")
        unrelated = "\nfunc other (ys: #[U32]): U32 => ys[0]\n"
        with tempfile.TemporaryDirectory() as work:
            entry = Path(work) / "forms.sq"
            output = entry.with_suffix(".wasm")
            entry.write_text(source)
            report = build_collections(entry, output)
            sites = sorted(line for line in report.splitlines() if line.startswith("collection:"))
            self.assertEqual(len(set(sites)), 6, sites)
            self.assertTrue(all("temporaries=0" in site for site in sites), sites)
            entry.write_text(source + unrelated)
            changed = build_collections(entry, output, "--frontend-workers", "2")
            self.assertEqual(sites, sorted(line for line in changed.splitlines() if line.startswith("collection:")))
            subprocess.run(["node", "-e", """
const assert = require("node:assert/strict");
const bytes = require("node:fs").readFileSync(process.argv[1]);
const guest = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
for (const [name, result] of [["none", 0], ["all", 4], ["push", 60], ["helper", 60]]) {
  assert.equal(guest[name](4), result);
  guest["squid:finish_invocation"]();
}
assert.equal(guest.none(16777217), 0);
guest["squid:finish_invocation"]();
assert.equal(guest.all(16777216), 16777216);
guest["squid:finish_invocation"]();
assert.throws(() => guest.all(16777217), WebAssembly.RuntimeError);
""", output], check=True, timeout=30)
            entry.write_text(source)
            for workers in (1, 2):
                with ProjectClient(executable=COMPILER, entry=entry, std_root=ROOT / "std",
                                   prelude=ROOT / "std/prelude.sq", runtime_index_checks=True,
                                   frontend_workers=workers) as client:
                    original = client.build()
                    edit = client.build(sources={entry: source + unrelated})
                    undo = client.build()
                    self.assertEqual(original.wasm, undo.wasm)
                    for result in (original, edit, undo):
                        self.assertTrue(result.success, result.diagnostics)
                        output.write_bytes(result.wasm)
                        wat = subprocess.check_output(["wasm2wat", output], text=True)
                        for name in ("push", "helper", "none", "all"):
                            self.assertEqual(emitted_body(wat, name).count("loop"), 1, name)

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
