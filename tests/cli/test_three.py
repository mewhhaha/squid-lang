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

    def test_graph_simd_views_sinks_and_algebraic_powering(self):
        with tempfile.TemporaryDirectory() as work:
            src = Path(work) / "simd_alg.sq"
            src.write_text("""@[noinline]
func scan_view (text: &[U8]): #[U32] =>
  let out: #[U32] = #[0]
  for i in 0u32..text.length:
    let ch = text.at i
    let row = ch == 10 or (ch == 13 and (i + 1 == text.length or text.at (i + 1) != 10))
    let sep = (ch == 168 or ch == 169) and i >= 2 and text.at (i - 1) == 128 and text.at (i - 2) == 226
    if row or sep:
      out := self.push (i + 1)
  return out

@[noinline]
func filter_u8 (text: &[U8]): #[U8] =>
  let out: #[U8] = #[]
  for ch in text:
    if ch >= 65 and ch <= 90:
      out := self.push ch
  return out

@[noinline]
func zip_xor (a: &[U32]) -> (b: &[U32]): U32 =>
  let end = if a.length < b.length then a.length else b.length
  let sum = 0u32
  for i in 0u32..end:
    sum := self + (a.at i ^ b.at i)
  return sum

io run_view_starts (input: #[U8]): #[U32] => scan_view &input[..]
io run_filter_u8 (input: #[U8]): #[U8] => filter_u8 &input[..]
io run_zip (xs: #[U32]): U32 =>
  let ys: #[U32] = #[15, 17, 7, 42, 99, 13, 5, 1]
  return zip_xor &xs[..] &ys[..]

io fib (n: U32): U32 =>
  let a = 0u32
  let b = 1u32
  for i in 0u32..n:
    let next = a + b
    a := b
    b := next
  return a

io affine (n: U32): U32 =>
  let x = 33u32
  for i in 0u32..n:
    x := self * 1664525u32 + 1013904223u32
  return x

io countdown (n: U32): U32 =>
  let i = n
  let x = 33u32
  for ever:
    if i == 0: break
    i := self - 1
    x := self + 7
  return x

io bool_region (b: Bool): U32 =>
  let _ = #[1u32]
  return if b then 1u32 else 0u32
""")
            images = []
            for name, flags in (("normal", []), ("words", [MIXED]), ("bits", [BITS])):
                img = Path(work) / (name + ".wasm")
                rep = build(src, img, *flags).stderr
                if name == "words":
                    self.assertGreaterEqual(rep.count("simd=1"), 2, rep)
                    self.assertIn("collect=1", rep)
                images.append(str(img))
            subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const guests = process.argv.slice(2).map(p => loadGuest(p));
const text = Buffer.from("ABC\\r\\n0123456789abcdefXYZ\\n\\r\\u2028\\u2029tail\\r");
for (const g of guests) {
  assert.equal(g.invoke("bool_region", 0), 0);
  assert.equal(g.invoke("bool_region", 1), 1);
  assert.equal(g.invoke("bool_region", 2), 1);
  assert.deepEqual([...g.invoke("run_view_starts", text, Uint32Array)], [0, 5, 25, 26, 29, 32, 37]);
  assert.deepEqual([...g.invoke("run_filter_u8", text, Uint8Array)], [...Buffer.from("ABCXYZ")]);
  assert.deepEqual([...g.invoke("run_view_starts", Buffer.alloc(0), Uint32Array)], [0]);
  assert.deepEqual([...g.invoke("run_filter_u8", Buffer.alloc(0), Uint8Array)], []);
  for (let n = 0; n <= 16; ++n) {
    const xs = Uint32Array.from({length: n}, (_, k) => k * 31 + 29);
    const ys = [15, 17, 7, 42, 99, 13, 5, 1];
    let exp = 0;
    for (let i = 0; i < Math.min(n, ys.length); ++i) exp = (exp + ((xs[i] ^ ys[i]) >>> 0)) >>> 0;
    assert.equal(g.invoke("run_zip", xs) >>> 0, exp);
  }
  for (const n of [0, 1, 2, 3, 7, 8, 31, 32, 100, 1000]) {
    let a = 0, b = 1, x = 33;
    for (let i = 0; i < n; ++i) {
      [a, b] = [b, (a + b) >>> 0];
      x = (Math.imul(x, 1664525) + 1013904223) >>> 0;
    }
    assert.equal(g.invoke("fib", n) >>> 0, a);
    assert.equal(g.invoke("affine", n) >>> 0, x);
    assert.equal(g.invoke("countdown", n) >>> 0, (33 + Math.imul(n, 7)) >>> 0);
  }
}
""", RUN.with_name("instance.mjs").as_uri(), *images], check=True, timeout=60)

    def test_wave4_scanner_simd_and_latches(self):
        with tempfile.TemporaryDirectory() as work:
            src = Path(work) / "scanner_simd.sq"
            src.write_text("""func is_space (ch: U32): Bool => return
  case ch of
    ' ' | '\\t' | 0x0b | 0x0c | 0x85 | 0xa0 | 0x1680 | 0x2000..=0x200b | 0x202f | 0x205f | 0x3000 | 0xfeff => true
    _ => false

@[noinline]
func scan_plain_ws (text: &[U8]) -> (position: U32): (U32, Bool) =>
  let start = position
  let on_new_line = false
  while start < text.length:
    let b = text[start]
    if b == ' ' or b == '\\t':
      start := self + 1
    else if b == '\\n':
      on_new_line := true
      start := self + 1
    else:
      break
  return (start, on_new_line)

@[noinline]
func scan_string_norm (text: &[U8]) -> (start: U32) -> (quote: U32): U32 =>
  let at = start
  while at < text.length:
    let ch = text[at].to_u32
    if not (ch != quote and ch != '\\\\' and ch != '\\n' and ch != '\\r'): break
    at := self + 1
  return at

@[noinline]
func scan_jsdoc (text: &[U8]) -> (start: U32) -> (prev0: U32) -> (in_bt: Bool): (U32, U32) =>
  let at = start
  let previous = prev0
  while at < text.length:
    let b = text[at]
    if b >= 0x80 or b == '\\n' or b == '\\r' or b == '`': break
    if not in_bt:
      if b == '{': break
      if b == '@' and (previous == ' ' or previous == '\\t' or previous == 0x0b or previous == 0x0c or (previous >= 0x80 and is_space previous)): break
    previous := b.to_u32
    at := self + 1
  return (at, previous)

@[noinline]
func scan_and_latch (text: &[U8]) -> (start: U32): (U32, Bool) =>
  let at = start
  let all_lower = true
  while at < text.length:
    let b = text[at]
    if b == ';': break
    if b >= 'A' and b <= 'Z': all_lower := false
    at := self + 1
  return (at, all_lower)

@[noinline]
func scan_mut_on_break (text: &[U8]) -> (start: U32): U32 =>
  let at = start
  let hits = 0u32
  while at < text.length:
    let b = text[at]
    if b == '!':
      hits := self + 100
      break
    if b == 'a': hits := self + 1
    at := self + 1
  return at * 1000 + hits

@[noinline]
func scan_signed_quote (text: &[U8]) -> (start: U32) -> (q: I32): U32 =>
  let at = start
  while at < text.length:
    let ch = text[at].to_i32
    if ch == q or ch < 0i32 or ch >= 256i32 or ch == 10i32: break
    at := self + 1
  return at

@[noinline]
func scan_signed_hist (text: &[U8]) -> (start: U32) -> (prev0: I32): (U32, I32) =>
  let at = start
  let prev = prev0
  while at < text.length:
    let b = text[at]
    if b == '!' and (prev < 0i32 or prev >= 256i32 or prev == 32i32): break
    prev := b.to_i32
    at := self + 1
  return (at, prev)

@[noinline]
func scan_skip_and_latch (text: &[U8]) -> (start: U32): (U32, Bool) =>
  let at = start
  let ok = true
  while at < text.length:
    let b = text[at]
    if b == ';': break
    if b != '#':
      if b >= 'A' and b <= 'Z': ok := false
    at := self + 1
  return (at, ok)

// Packet format: [mode, start_lo, arg_lo, arg_hi, ...text]
io dispatch (pkt: #[U8]): U32 =>
  if pkt.length < 4: return 0
  let mode = pkt[0].to_u32
  let start = pkt[1].to_u32
  let arg = pkt[2].to_u32 | (pkt[3].to_u32 << 8)
  let sarg = (arg.to_i32 << 16i32) >> 16i32
  let text = &pkt[4..pkt.length]
  if mode == 0:
    let (p, nl) = scan_plain_ws text start
    return (p << 1) | (if nl then 1 else 0)
  if mode == 1:
    return scan_string_norm text start arg
  if mode == 2:
    let (at, prev) = scan_jsdoc text start arg false
    return (at << 16) | (prev & 0xffff)
  if mode == 3:
    let (at, prev) = scan_jsdoc text start arg true
    return (at << 16) | (prev & 0xffff)
  if mode == 4:
    let (at, ok) = scan_and_latch text start
    return (at << 1) | (if ok then 1 else 0)
  if mode == 5:
    return scan_mut_on_break text start
  if mode == 6:
    return scan_signed_quote text start sarg
  if mode == 7:
    let (at, prev) = scan_signed_hist text start sarg
    return (at << 16) | (prev.to_u32 & 0xffff)
  let (at, ok) = scan_skip_and_latch text start
  return (at << 1) | (if ok then 1 else 0)
""")
            images = []
            for name, flags in (("normal", []), ("words", [MIXED]), ("bits", [BITS]), ("mem64", [MIXED, "--memory64"])):
                img = Path(work) / (name + ".wasm")
                rep = build(src, img, *flags).stderr
                if name == "words":
                    self.assertGreaterEqual(rep.count("simd=1"), 7, rep)
                elif name == "mem64":
                    self.assertEqual(rep.count("simd=1"), 0, rep)
                images.append(str(img))
            subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const [normal, words, bits, mem64] = process.argv.slice(2).map(p => loadGuest(p));
const pkt = (mode, start, arg, text) => Buffer.concat([
  Buffer.from([mode, start & 255, arg & 255, (arg >> 8) & 255]),
  Buffer.from(text),
]);
const cases = [];
for (const text of [
  "", "x", " x", "\\nx", "  x", " \\n x", "   \\t  \\n   foo",
  " ".repeat(17) + "x", " ".repeat(18) + "x", " ".repeat(19) + "x",
  " ".repeat(35) + "foo", " ".repeat(20) + "\\n" + " ".repeat(20) + "bar",
  "x" + " ".repeat(40) + "\\n" + " ".repeat(5) + "end",
  "  " + "\\n" + " ".repeat(15) + "x",
  "  " + " ".repeat(15) + "\\n" + "x",
]) {
  for (const st of [0, 1, 2, 15, 16, 17, text.length, text.length + 3]) {
    if (st <= 255) cases.push(pkt(0, st, 0, text));
  }
}
for (const text of [
  "", '"', "abc\\"def", "0123456789abcdefghij\\"tail",
  "0123456789abcdefghij\\\\tail", "0123456789abcdefghij\\ntail",
  "0123456789abcdefghij'tail", "a".repeat(50),
]) {
  for (const st of [0, 1, 2, 5, text.length]) {
    for (const q of [34, 39, 0x122, 0xffff]) {
      cases.push(pkt(1, st, q, text));
    }
  }
}
for (const text of [
  "@tag", "a@tag", " @tag", "x".repeat(25) + " @param foo",
  "x".repeat(25) + "a@not_tag " + "y".repeat(20) + " @real",
  "x".repeat(20) + "{type}", "x".repeat(20) + "`code`",
  "x".repeat(20) + "\\nnext", "plain ascii line with no markers at all",
]) {
  for (const st of [0, 1, 2, 5, text.length]) {
    for (const prev0 of [32, 97, 0x2000, 0x3000]) {
      cases.push(pkt(2, st, prev0, text));
      cases.push(pkt(3, st, prev0, text));
    }
  }
}
for (const text of [
  "", ";", "abc;", "abC;", "a".repeat(30) + ";", "a".repeat(20) + "Z" + "a".repeat(10) + ";",
  "a".repeat(25) + ";Z", "A" + "a".repeat(30) + ";",
  "a".repeat(17) + ";", "a".repeat(18) + ";", "a".repeat(19) + ";",
]) {
  for (const st of [0, 1, 2, 16, text.length]) {
    cases.push(pkt(4, st, 0, text));
    cases.push(pkt(8, st, 0, text));
  }
}
for (const text of ["!", "a!", "aaaa!", "a".repeat(25) + "!", "b".repeat(25) + "a!"]) {
  for (const st of [0, 1, 2, 10]) cases.push(pkt(5, st, 0, text));
}
for (const text of ["a".repeat(25) + '"z', "a".repeat(25) + "\\nz", "a".repeat(40)]) {
  for (const st of [0, 1, 2]) {
    for (const sq of [34, -1 & 0xffff, -254 & 0xffff, 256, -32768 & 0xffff]) {
      cases.push(pkt(6, st, sq, text));
    }
  }
}
for (const text of ["!rest", "x!rest", "x".repeat(25) + " !hit", "x".repeat(25) + "a!miss"]) {
  for (const st of [0, 1, 2]) {
    for (const sp of [-1 & 0xffff, 32, 97, 300]) {
      cases.push(pkt(7, st, sp, text));
    }
  }
}
for (const c of cases) {
  const exp = normal.invoke("dispatch", c) >>> 0;
  assert.equal(words.invoke("dispatch", c) >>> 0, exp);
  assert.equal(bits.invoke("dispatch", c) >>> 0, exp);
  assert.equal(mem64.invoke("dispatch", c) >>> 0, exp);
}
""", RUN.with_name("instance.mjs").as_uri(), *images], check=True, timeout=90)
