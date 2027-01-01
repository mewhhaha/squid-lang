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

    def test_squid_three_length(self):
        clock_source = """
io direct (n: U32): U32 => #[i + 1u32 | i <- 0u32..n].length

io exact (n: U32): U32 =>
  return #[i * i + n | i <- 0u32..n].length

io twice (n: U32): U32 =>
  let xs = #[i * i + n | i <- 0u32..n]
  let out = #[x * 2u32 | x <- xs]
  return out.length

io explicit (n: U32): U32 =>
  let xs: #[U32] = #[]
  for i in 0u32..n:
    xs := self.push (i + 1)
  let ys: #[U32] = #[]
  for x in xs:
    ys := self.push (x + n)
  return ys.length

io selected (n: U32): U32 =>
  return #[i + 1u32 | i <- 0u32..n, i & 1 == 0].length

io discarded (n: U32): U32 =>
  return #[17u32 / (n - i - 1) | i <- 0u32..n].length

io discarded_map (n: U32): U32 =>
  let xs = #[i + 2 | i <- 0u32..n]
  let ys = #[n / (x - 2) | x <- xs]
  return ys.length

io reused (n: U32): U32 =>
  let xs = #[i + n | i <- 0u32..n]
  return xs.length + (xs.get 0 |> Maybe.unwrap_or 0u32)

io filtered_map (n: U32): U32 =>
  let xs = #[i * 3u32 | i <- 0u32..n]
  let ys = #[x + 1u32 | x <- xs, x < n]
  return ys.length
"""
        with tempfile.TemporaryDirectory() as work:
            source = Path(work) / "clock.sq"
            source.write_text(clock_source)
            self.assertEqual(cli("run", source, "exact", "37", "--squid-three"), "37")
            sample = Path(work) / "length.sq"
            sample.write_text('test "length" => #[i + 1u32 | i <- 0u32..7u32].length == 7u32\n')
            self.assertEqual(json.loads(cli("test", sample, "--squid-three", "--json"))["testsPassed"], 1)
            output = Path(work) / "clock.wasm"
            results = {}
            for tag, flags in (("normal", []), ("three", ["--squid-three"])):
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
            self.assertEqual(results["normal"], results["three"])
            report = build_collections(source, output, "--heap-mb", "1", "--squid-three")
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

    def test_layout_aware_extend_matrix_and_rejections(self):
        positive = """@[noinline]
func add_arr (dst: own #[a]) -> src: #[a] => return dst.extend src
@[noinline]
func add_pak (dst: own %[a]) -> src: %[a] => return dst.extend src
@[noinline]
func add_seq (dst: own ~[a]) -> src: ~[a] => return dst.extend src

io all_twelve (n: U32): #[U32] =>
  let sa: #[U32] = #[n, n + 1]
  let sp: %[U32] = %[n + 2, n + 3]
  let ss: ~[U32] = ~[n + 4, n + 5]
  let sv: &[U32] = &sa[0..2]
  let da: #[U32] = #[1u32]
  da := add_arr self sa
  da := add_arr self sp
  da := add_arr self ss
  da := add_arr self sv
  let dp: %[U32] = %[1u32]
  dp := add_pak self sa
  dp := add_pak self sp
  dp := add_pak self ss
  dp := add_pak self sv
  let ds: ~[U32] = ~[1u32]
  ds := add_seq self sa
  ds := add_seq self sp
  ds := add_seq self ss
  ds := add_seq self sv
  let sum = func (xs: #[U32]): U32 =>
    let acc = 0u32
    for x in xs:
      acc := self + x
    return acc
  return #[da.length, dp.length, ds.length, sum da, sum dp.to_array, sum ds.to_array]

type Pt is data = $Pt { x: U32, y: U32 }
type Ev is data = $Zero | $Val U32

io host_view_extend (xs: &[U32]): #[U32] =>
  let p_soa: %[Pt] = %[$Pt { x: 1u32, y: 2u32 }]
  let pts: #[Pt] = #[$Pt { x: x, y: x + 1u32 } | x <- xs]
  p_soa := add_pak self (&pts[..])
  let p_sum: %[Ev] = %[$Zero]
  let evs: #[Ev] = #[if (x & 1u32) == 0u32 then $Zero else $Val x | x <- xs]
  p_sum := add_pak self (&evs[..])
  let sq: ~[U32] = ~[9u32]
  sq := add_seq self xs
  let pk: %[U32] = %[9u32]
  pk := add_pak self xs
  let a_sum = 0u32
  for p in p_soa:
    a_sum := self + p.x + p.y
  let e_sum = 0u32
  for e in p_sum:
    case e of
      $Zero => e_sum := self + 1u32
      $Val v => e_sum := self + v
  let s_sum = 0u32
  for v in sq:
    s_sum := self + v
  let k_sum = 0u32
  for v in pk:
    k_sum := self + v
  return #[a_sum, e_sum, s_sum, k_sum]
"""
        with tempfile.TemporaryDirectory() as work:
            src = Path(work) / "matrix.sq"
            wasm1 = Path(work) / "w1.wasm"
            wasm2 = Path(work) / "w2.wasm"
            src.write_text(positive)
            for out, workers in ((wasm1, "1"), (wasm2, "2")):
                subprocess.run([COMPILER, "build-project", src, out,
                                "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq",
                                "--frontend-workers", workers],
                               check=True, stdout=subprocess.PIPE, timeout=60)
            self.assertEqual(wasm1.read_bytes(), wasm2.read_bytes())
            # 1 + (10+11) + (12+13) + (14+15) + (10+11) = 97
            self.assertEqual(cli("run", wasm1, "all_twelve", "10"), "#[9, 9, 9, 97, 97, 97]")
            # host_view_extend #[3, 4, 5]:
            # p_soa: (1+2) + (3+4) + (4+5) + (5+6) = 30
            # p_sum: $Zero(1) + $Val 3(3) + $Zero(1) + $Val 5(5) = 10
            # sq/pk: 9 + 3 + 4 + 5 = 21
            self.assertEqual(cli("run", wasm1, "host_view_extend", "#[3, 4, 5]"), "#[30, 10, 21, 21]")

        rejections = [
            ("let_capture_raw_array", """io run (n: U32): U32 =>
  let xs: #[U32] = #[n]
  let _ = @storage.extend xs #[1u32]
  return xs.length
""", ("let_capture",)),
            ("let_capture_raw_packed", """io run (n: U32): U32 =>
  let xs: %[U32] = %[n]
  let _ = @storage.extend xs #[1u32]
  return xs.length
""", ("let_capture",)),
            ("let_capture_raw_seq", """io run (n: U32): U32 =>
  let xs: ~[U32] = ~[n]
  let _ = @storage.extend xs #[1u32]
  return xs.length
""", ("let_capture",)),
            ("let_capture_raw_min_array", """io run (n: U32): U32 =>
  let xs: #[1..; U32] = #[n]
  let _ = @storage.extend xs #[1u32]
  return xs.length
""", ("let_capture",)),
            ("let_capture_do_rebind", """io run (n: U32): U32 =>
  let xs: #[U32] = #[n]
  let d = do:
    xs := self.extend %[1u32]
    return xs.length
  return d
""", ("let_capture",)),
            ("nested_borrow_packed_mutate_backing", """io run (n: U32): U32 =>
  let backing: #[U32] = #[n, 2]
  let src: %[&[U32]] = %[&backing[0..2]]
  let dst: #[&[U32]] = #[]
  dst := self.extend src
  backing := self.push 9u32
  return dst.length
""", ("aliased_update", "borrow_conflict", "own_argument")),
            ("nested_borrow_seq_mutate_backing", """io run (n: U32): U32 =>
  let backing: #[U32] = #[n, 2]
  let src: ~[&[U32]] = ~[&backing[0..2]]
  let dst: #[&[U32]] = #[]
  dst := self.extend src
  backing := self.push 9u32
  return dst.length
""", ("aliased_update", "borrow_conflict", "own_argument")),
            ("nested_borrow_view_mutate_backing", """io run (n: U32): U32 =>
  let backing: #[U32] = #[n, 2]
  let rows: #[&[U32]] = #[&backing[0..2]]
  let src: &[&[U32]] = &rows[0..1]
  let dst: #[&[U32]] = #[]
  dst := self.extend src
  backing := self.push 9u32
  return dst.length
""", ("aliased_update", "borrow_conflict", "own_argument")),
            ("moved_by_extend_then_read", """io run (n: U32): U32 =>
  let xs: #[U32] = #[n]
  let ys = xs.extend %[1u32]
  return xs.length + ys.length
""", ("spent_value",)),
            ("borrowed_destination", """func bad (xs: #[U32]) -> (ys: &[U32]): #[U32] =>
  return xs.extend ys
io run (n: U32): U32 =>
  let xs = #[n]
  return (bad xs (&xs[..])).length
""", ("aliased_update", "own_argument")),
            ("frozen_destination", """io run (n: U32): U32 =>
  let xs: *#[U32] = @freeze #[n]
  let ys = xs.extend #[1u32]
  return ys.length
""", ("type_mismatch", "missing_member")),
            ("self_alias_extend", """io run (n: U32): U32 =>
  let xs: #[U32] = #[n]
  xs := self.extend xs
  return xs.length
""", ("own_argument",)),
            ("self_view_extend", """io run (n: U32): U32 =>
  let xs: #[U32] = #[n]
  xs := self.extend (&xs[..])
  return xs.length
""", ("own_argument",)),
            ("non_iterable_source", """io run (n: U32): U32 =>
  let xs: #[U32] = #[n]
  xs := self.extend 42u32
  return xs.length
""", ("type_mismatch",)),
            ("element_mismatch_packed_to_array", """io run (n: U32): U32 =>
  let xs: #[U32] = #[n]
  let ps: %[U8] = %[1u8, 2u8]
  xs := self.extend ps
  return xs.length
""", ("type_mismatch",)),
            ("element_mismatch_view_to_seq", """io run (n: U32): U32 =>
  let xs: ~[U32] = ~[n]
  let ys: #[F32] = #[1.0]
  xs := self.extend (&ys[..])
  return xs.length
""", ("type_mismatch",)),
        ]
        with tempfile.TemporaryDirectory() as work:
            for name, source, codes in rejections:
                with self.subTest(case=name):
                    src = Path(work) / f"{name}.sq"
                    src.write_text(source)
                    with ProjectClient(executable=COMPILER, entry=src, std_root=ROOT / "std",
                                       prelude=ROOT / "std/prelude.sq", frontend_workers=1) as client:
                        res = client.build()
                        self.assertFalse(res.success, f"{name} unexpectedly succeeded")
                        got = [d["code"] for d in res.diagnostics]
                        self.assertTrue(any(c in codes for c in got), (name, got, codes))
