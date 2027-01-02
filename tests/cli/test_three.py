"""The graph and its word abbreviations compile unchanged Squid through ABI 8."""

import json
import math
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile
import unittest

from support import COMPILER, ROOT, cli
from test_codegen import loop_body, named_body


FIXTURE = ROOT / "tests/cli/three_primitives.sq"
RUN = Path(__file__).with_name("three.mjs")
STRICT = "--squid-three-only"
BITS = "--squid-three-bits"


def build(src, out, *flags, check=True):
    return subprocess.run([COMPILER, "build-project", src, out, "--std-root", ROOT / "std",
                           "--prelude", ROOT / "std/prelude.sq", "--report-alloc", *flags],
                          capture_output=True, check=check, text=True, timeout=90)


class PrimitiveBackend(unittest.TestCase):
    def test_graph_is_the_only_body_emitter(self):
        with tempfile.TemporaryDirectory() as work:
            images = []
            for name, options in (("default", []), ("words", [STRICT]), ("bits", [STRICT, BITS])):
                out = Path(work) / (name + ".wasm")
                images.append(out)
                result = build(FIXTURE, out, *options)
                reports = [line for line in result.stderr.splitlines() if line.startswith("three: ")]
                if not options:
                    self.assertTrue(any("reason=ok" in line for line in reports), reports)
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
io partial_loop (n: U32): U32 =>
  let s: U32 = 0
  for i in 0u32..n:
    s := self + i * i
  return s + (10u32 / (n + 1))
""")
            rejected = Path(work) / "strict.wasm"
            failure = build(src, rejected, STRICT, check=False)
            self.assertNotEqual(failure.returncode, 0)
            self.assertFalse(rejected.exists())
            diagnostic = json.loads(failure.stdout.splitlines()[0])
            self.assertIn("squid-three-only cannot lower", diagnostic["message"])
            self.assertLess(diagnostic["start"], diagnostic["end"])
            for index, flags in enumerate(([], [BITS])):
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
assert.equal(invoke("partial_loop", 4), 16);
assert.throws(() => invoke("quotient", 7), WebAssembly.RuntimeError);
""", RUN.with_name("instance.mjs").as_uri(), output], check=True, timeout=30)

    def test_report_names_why_a_loop_was_declined(self):
        """A loop left to the direct passes says where it is and what stopped the graph."""
        source = """io squares (n: U32): #[U32] =>
  let out = @array.fill n 0
  for i in 0 .. out.length:
    out[i] := i * i
  return out
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "declined.sq"
            path.write_text(source)
            report = build(path, path.with_suffix(".wasm")).stderr
        declined = re.findall(r"three: declined unit=\d+ offset=(\d+) .* reason=(\S+)", report)
        self.assertIn((str(source.index("for i")), "loop-result"), declined, report)

    def test_counted_stores_match_the_scalar_loop(self):
        """Each lane width, from offset views, over tails and both overlap directions."""
        def module(ty, value, element):
            return f"""func lanes (own a: #[{ty}]) -> (b: &[{ty}]) -> (n: U32) -> (off: U32): #[{ty}] =>
  for i in 0 .. n:
    a[i + off] := {value}
  return a

func scalar (own a: #[{ty}]) -> (b: &[{ty}]) -> (n: U32) -> (off: U32): #[{ty}] =>
  let count = #[0u32]
  for ever:
    let i = count[0]
    if i >= n:
      break
    a[i + off] := {value}
    count[0] := i + 1
  return a

func shift (own a: #[{ty}]) -> (n: U32): #[{ty}] =>
  for i in 0 .. n:
    a[i + 1] := a[i]
  return a

func input (n: U32): #[{ty}] => #[{element} | i <- 0 .. n]

func equal (a: &[{ty}]) -> (b: &[{ty}]): Bool =>
  if a.length != b.length: return false
  for i in 0 .. a.length:
    if a[i] != b[i]: return false
  return true

io check (n: U32): U32 =>
  let wrong: U32 = 0
  for off in 0u32 .. 4:
    for start in 0u32 .. 4:
      let source = input (n + 4)
      let view = &source[start ..]
      let fast = lanes (input (n + 9)) view n off
      let slow = scalar (input (n + 9)) view n off
      if not (equal (&fast[..]) (&slow[..])):
        wrong := self + 1
  let moved = shift (input (n + 1)) n
  for x in moved:
    if x != moved[0]:
      wrong := self + 1
  return wrong

io outside (n: U32): U32 =>
  let source = input n
  return (lanes (input n) (&source[..]) n 1).length
"""
        cases = {
            "U8": ("(b[i] ^ 3u8) + (a[i + off] >> 1u8)", "U32.to_u8 (i * 37 & 255)"),
            "U32": ("b[i] * 3u32 + (a[i + off] % 7u32) + i", "i * 2654435769u32"),
            "I32": ("if b[i] < a[i + off] then b[i] else a[i + off]", "U32.to_i32 (i * 2654435769u32)"),
            "F32": ("b[i] * 0.5 + a[i + off]", "U32.to_f32 (i * 77 % 101)"),
            "U64": ("(b[i] << 3u64) | (a[i + off] + 5u64)", "i.to_u64 * 11400714819323198485u64"),
            "F64": ("b[i] / 3.0f64 - a[i + off]", "U32.to_f64 (i * 77 % 101)"),
        }
        with tempfile.TemporaryDirectory() as tmp:
            for ty, (value, element) in cases.items():
                with self.subTest(ty=ty):
                    source = Path(tmp) / f"{ty}.sq"
                    source.write_text(module(ty, value, element))
                    output = source.with_suffix(".wasm")
                    report = build(source, output, "--runtime-index-checks").stderr
                    self.assertRegex(report, r"three: lanes .* simd=1 .*reason=store")
                    for n in (0, 1, 3, 4, 15, 16, 17, 31, 64, 67, 130):
                        self.assertEqual(cli("run", output, "check", str(n)), "0", f"{ty} {n}")
                    for n in (1, 16, 40):
                        cli("run", output, "outside", str(n), status=3)

    def test_counted_appends_match_the_scalar_loop(self):
        """Each lane width, onto empty and filled arrays, from offset views and over tails."""
        def module(ty, value, element):
            return f"""func lanes (own a: #[{ty}]) -> (b: &[{ty}]) -> (lo: U32) -> (hi: U32): #[{ty}] =>
  let out = a
  for i in lo .. hi:
    let x = b[i]
    out := self.push ({value})
  return out

func scalar (own a: #[{ty}]) -> (b: &[{ty}]) -> (lo: U32) -> (hi: U32): #[{ty}] =>
  let out = a
  let count = #[lo]
  for ever:
    let i = count[0]
    if i >= hi:
      break
    let x = b[i]
    out := self.push ({value})
    count[0] := i + 1
  return out

// The array has another last element on each step.
func chain (n: U32) -> (first: {ty}): #[{ty}] =>
  let out = #[first]
  for i in 0 .. n:
    out := self.push out[i]
  return out

func input (n: U32): #[{ty}] => #[{element} | i <- 0 .. n]

func equal (a: &[{ty}]) -> (b: &[{ty}]): Bool =>
  if a.length != b.length: return false
  for i in 0 .. a.length:
    if a[i] != b[i]: return false
  return true

io check (n: U32): U32 =>
  let wrong: U32 = 0
  let source = input (n + 4)
  for start in 0u32 .. 4:
    let view = &source[start ..]
    for lo in 0u32 .. 3:
      let fast = lanes (input (start * 3)) view lo n
      let slow = scalar (input (start * 3)) view lo n
      if not (equal (&fast[..]) (&slow[..])):
        wrong := self + 1
  let copies = chain n source[1]
  if copies.length != n + 1:
    wrong := self + 1
  let counted: #[U32] = #[]
  for i in 0 .. n:
    counted := self.push (i * 3 + 1)
  if counted.length != n:
    wrong := self + 1
  for i in 0 .. counted.length:
    if counted[i] != i * 3 + 1:
      wrong := self + 1
  for x in copies:
    if x != source[1]:
      wrong := self + 1
  return wrong

io outside (n: U32): U32 =>
  let source = input n
  return (lanes #[] (&source[..]) 0 (n + 1)).length
"""
        cases = {
            "U8": ("(x ^ 3u8) + (x >> 1u8)", "U32.to_u8 (i * 37 & 255)"),
            "U32": ("x * 3u32 + (x % 7u32) + i", "i * 2654435769u32"),
            "I32": ("if x < x + x then x else x * x", "U32.to_i32 (i * 2654435769u32)"),
            "F32": ("x * 0.5 + 1.25", "U32.to_f32 (i * 77 % 101)"),
            "U64": ("(x << 3u64) | (x + 5u64)", "i.to_u64 * 11400714819323198485u64"),
            "F64": ("x / 3.0f64 - 1.5f64", "U32.to_f64 (i * 77 % 101)"),
        }
        with tempfile.TemporaryDirectory() as tmp:
            for ty, (value, element) in cases.items():
                with self.subTest(ty=ty):
                    source = Path(tmp) / f"{ty}.sq"
                    source.write_text(module(ty, value, element))
                    output = source.with_suffix(".wasm")
                    report = build(source, output, "--runtime-index-checks").stderr
                    self.assertRegex(report, r"three: lanes .* simd=1 .*reason=append")
                    for n in (0, 1, 3, 4, 15, 16, 17, 31, 64, 67, 130):
                        self.assertEqual(cli("run", output, "check", str(n)), "0", f"{ty} {n}")
                    for n in (1, 16, 40):
                        cli("run", output, "outside", str(n), status=3)

    def test_reductions_match_the_single_steps(self):
        """Carries in lanes: sums of every kind, prefix sums, counts and early exits."""
        bodies = {
            # The counter wraps at 256. The sum does not.
            "wrapping_step": ("U8", "  let j = 250u8\n  let s = 0u64", """
    s := self + j.to_u64
    j := self + 7""", "j.to_u32, s.to_u32"),
            "narrow_sum": ("U8", "  let s = 0u32\n  let m = 0u8", """
    s := self + x.to_u32
    if x > m: m := x""", "s, m.to_u32"),
            # Added in order. A negative zero stays one where nothing is added.
            "float_sum": ("U32", "  let s = -0.0f32\n  let t = 0.1f64", """
    if x > k: s := self + x.to_f32 * 0.37
    t := self - x.to_f64 / 3.0f64""", "s.to_bits, (t.to_bits >> 20u64).to_u32"),
            "prefix": ("U32", "  let s = 3u32\n  let h = 0u32\n  let u = 0u8", """
    s := self + x
    h := self ^ (s * 31)
    u := self | s.to_u8""", "s, h, u.to_u32"),
            "amounts": ("U8", "  let s = 0u32\n  let t = 9u64", """
    let kind = case x of
      13 => 2u32
      34 => 1u32
      47 => 1u32
      _ => 0u32
    if kind == 1 or (x | 32) == 97: s := self + k
    if kind == 2: s := self - 1
    if x < 40: t := self + 5""", "s, t.to_u32"),
            "stops": ("U32", "  let s = 0u32\n  let any = false\n  let all = true", """
    if x % 61 == 60: break
    s := self + 3
    if x == k: any := true
    all := self and x != 9""", "s, if any then 1 else 0, if all then 1 else 0"),
            # Named numbers, and one that takes a few steps to work out.
            "constants": ("U32", "  let s = 0u32\n  let t = SEED", """
    if x & MASK != LIMIT: s := self + (x ^ MASK) * k
    t := self + x.to_f64 * SCALE""", "s, (t.to_bits >> 20u64).to_u32"),
            # The test is the same on every step.
            "fixed_stop": ("U8", "  let s = 0u32", """
    if k > 2: break
    s := self + x.to_u32""", "s"),
        }
        elements = {"U8": "U32.to_u8 ((i * 37 + (i >> 3)) & 127)", "U32": "(i * 2654435769u32) >> 20"}
        parts = ["""import * as iter from "std/iter"

const MASK: U32 = 0xff
const LIMIT = (MASK >> 1u32) + 5
const SEED = 0.25f64
const SCALE: F64 = -1.5f64

func scans (xs: &[U32]): U32 =>
  return iter.from_view xs |> iter.enumerate |> iter.map (func (i, x) => i * x) |> iter.sum
"""]
        for name, (ty, state, body, result) in bodies.items():
            parts.append(f"""func {name}_lanes (xs: &[{ty}]) -> (k: U32): #[U32] =>
{state}
  for x in xs:{body}
  return #[{result}]

func {name}_steps (xs: &[{ty}]) -> (k: U32): #[U32] =>
{state}
  let count = #[0u32]
  for ever:
    let at = count[0]
    if at >= xs.length: break
    let x = xs[at]{body}
    count[0] := at + 1
  return #[{result}]

io {name} (n: U32): U32 =>
  let wrong: U32 = 0
  let source: #[{ty}] = #[{elements[ty]} | i <- 0 .. n + 3]
  for start in 0u32 .. 3:
    let fast = {name}_lanes (&source[start .. start + n]) start
    let slow = {name}_steps (&source[start .. start + n]) start
    for i in 0 .. fast.length:
      if fast[i] != slow[i]: wrong := self + 1
  return wrong
""")
        parts.append("""io pipeline (n: U32): U32 =>
  let source: #[U32] = #[i * 7 | i <- 0 .. n]
  let total = 0u32
  let count = #[0u32]
  for ever:
    let at = count[0]
    if at >= n: break
    total := self + at * at * 7
    count[0] := at + 1
  return if scans (&source[..]) == total then 0 else 1
""")
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "reductions.sq"
            source.write_text("\n".join(parts))
            output = source.with_suffix(".wasm")
            report = build(source, output, "--runtime-index-checks").stderr
            kinds = re.findall(r"three: lanes .* simd=1 .*reason=(reduce|search)", report)
            # Each check counts its differences in a loop of its own.
            self.assertEqual(len(kinds), 2 * len(bodies) + 1, report)
            for name in (*bodies, "pipeline"):
                for n in (0, 1, 3, 4, 15, 16, 17, 31, 64, 67, 130, 1000):
                    with self.subTest(name=name, n=n):
                        self.assertEqual(cli("run", output, name, str(n)), "0")

    def test_counted_loops_match_the_single_steps(self):
        """Loops that count by hand, with the test written in each way, in lanes."""
        guards = {
            "past": "if i >= n: break", "under": "if n <= i: break", "not_yet": "if not (i < n): break",
            "ends": "if i == n: break", "either": "if i >= n or xs[i] == 77: break", "other": "if i == 99 or i >= n: break",
        }
        bodies = {
            "sum": ("    s := self + xs[i] * 3\n", "s ^ i"),
            "first": ("    if xs[i] == 90: break\n", "i"),
            "skips": ("    if xs[i] & 3 == 1:\n      STEP\n      continue\n    s := self + i\n", "s * 31 + i"),
            "store": ("    out[i] := xs[i] + i\n", "i"),
            # The counter after its own step.
            "late": ("    s := self + (xs[i] ^ i)\n    STEP\n    s := self + i * 5\n", "s ^ i"),
        }
        parts = []
        names = []
        for guard, test in guards.items():
            for body, (text, result) in bodies.items():
                name = f"{body}_{guard}"
                names.append(name)
                loops = {
                    "lanes": ("  let i = lo\n", f"    {test}\n", "i := self + 1", ""),
                    "steps": ("  let count = #[lo]\n  let i = lo\n", f"    i := count[0]\n    {test}\n", "count[0] := i + 1", "    i := count[0]\n"),
                }
                for kind, (start, head, step, seen) in loops.items():
                    inner = text.replace("    STEP\n", f"    {step}\n{seen}") if body == "late" else text.replace("STEP", step) + f"    {step}\n"
                    parts.append(f"""func {name}_{kind} (xs: #[U32]) -> (lo: U32) -> (n: U32): U32 =>
  let out = #[7u32 | j <- 0 .. n + 2]
  let s = 5u32
{start}  for ever:
{head}{inner}  for x in out:
    s := self * 31 ^ x
  return s * 31 ^ ({result})
""")
                parts.append(f"""io {name} (n: U32): U32 =>
  let wrong = 0u32
  for lo in 0u32 .. 3:
    let end = max n lo
    for seed in 0u32 .. 2:
      let xs = #[if seed == 0 then j & 63 else j | j <- 0 .. end + 2]
      if {name}_lanes xs lo end != {name}_steps xs lo end:
        wrong := self + 1
  return wrong
""")
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "counted.sq"
            source.write_text("\n".join(parts))
            output = source.with_suffix(".wasm")
            report = build(source, output, "--runtime-index-checks").stderr
            self.assertEqual(len(re.findall(r"three: scalar .* reason=loop-guard", report)), len(names), report)
            self.assertEqual(len(re.findall(r"three: lanes .* simd=1 .*reason=(?:reduce|search|store)", report)), len(names), report)
            for name in names:
                for n in (0, 1, 3, 4, 16, 17, 66, 131):
                    with self.subTest(name=name, n=n):
                        self.assertEqual(cli("run", output, name, str(n)), "0")

    def test_remainders_until_zero_are_a_gcd(self):
        """Euclid's loop runs without divisions, in every way to write it."""
        loops = {
            "first": "for ever:\n    if b == 0: break\n    let r = a % b\n    a := b\n    b := r",
            "pair": "for ever:\n    if not (b != 0): break\n    (a, b) := (b, a % b)",
            "other": "for ever:\n    if 0 == b: break\n    let r = a % b\n    b := a\n    a := r",
        }
        source = ""
        for name, body in loops.items():
            # The wide numbers have a large factor in common.
            for ty, scale, tail in (("u32", "", ""), ("u64", " * 4294967291u64", "u64")):
                text = re.sub(r"\b0\b", "0" + tail, body)
                back = "a" if ty == "u32" else "(a / 4294967291u64).to_u32"
                source += f"""
io {name}_{ty} (both: U64): U32 =>
  let a = (both & 4294967295u64).to_{ty}{scale}
  let b = (both >> 32u64).to_{ty}{scale}
  {text}
  return {back} + (if b == 0{tail} then 0 else 7)
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "gcd.sq"
            path.write_text(source)
            output = path.with_suffix(".wasm")
            report = build(path, output, check=False)
            self.assertTrue(output.exists(), report.stdout[:2000])
            self.assertEqual(len(re.findall(r"three: lanes .*reason=euclid", report.stderr)), 4, report.stderr)
            values = [0, 1, 2, 3, 12, 18, 97, 1 << 31, (1 << 31) - 1, 3 << 30, 4294967295, 4294967294, 1836311903, 1134903170]
            result = subprocess.run(["node", "--input-type=module", "-e", """
import fs from "node:fs";
const e = new WebAssembly.Instance(new WebAssembly.Module(fs.readFileSync(process.argv[1]))).exports;
const values = process.argv.slice(3).map(Number);
console.log(JSON.stringify(process.argv[2].split(" ").map(name => values.map(x => values.map(y => e[name](BigInt(x) | BigInt(y) << 32n) >>> 0)))));
""", str(output), " ".join(f"{name}_{ty}" for name in ("first", "pair") for ty in ("u32", "u64")), *map(str, values)],
                                    capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stderr)
            for table in json.loads(result.stdout):
                self.assertEqual(table, [[math.gcd(x, y) for y in values] for x in values])

    def test_any_number_but_zero_is_true(self):
        """A host can pass any number for a Bool. Lanes combine bits, so a carry starts with 0 or 1."""
        bodies = {
            "kept": "if on: t := self + 1\n    on := i % 3 == 0",
            "flip": "if on: t := self + 1\n    if i % 3 != 2: on := not self",
            "off": "if i == 90: on := false\n    t := self + i",
            "fixed": "if seed: t := self + i",
        }
        source = "\n".join(f"""io {name} (seed: Bool): U32 =>
  let t = 0u32
  let on = seed
  for i in 0 .. 70:
    {body}
  return t * 2 + (if on then 1 else 0)
""" for name, body in bodies.items())
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "truth.sq"
            path.write_text(source)
            output = path.with_suffix(".wasm")
            report = build(path, output).stderr
            self.assertGreaterEqual(len(re.findall(r"three: lanes .* simd=1 ", report)), 2, report)
            result = subprocess.run(["node", "--input-type=module", "-e", """
import fs from "node:fs";
const e = new WebAssembly.Instance(new WebAssembly.Module(fs.readFileSync(process.argv[1]))).exports;
for (const name of process.argv.slice(2)) {
  const want = e[name](1);
  for (const seed of [2, 3, 256, -1]) if (e[name](seed) !== want) throw new Error(`${name} ${seed}: ${e[name](seed)}, not ${want}`);
  if (e[name](0) === want) throw new Error(`${name} 0`);
}
""", str(output), *bodies], capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_bytes_match_the_single_steps(self):
        """Loops over bytes: lookups, steps that go on early, remembered values, panics and inner loops."""
        helpers = """func rank (c: U8): U8 => case c of
  'r' => 0u8
  'o' => 1u8
  'y' => 2u8
  'g' => 3u8
  _ => 255u8

func bracket (c: U8): U32 => case c of
  '(' => 1
  ')' => 2
  '[' => 3
  ']' => 4
  '{' => 5
  '}' => 600
  _ => 0

func close (c: U8): U8 => case c of
  '(' => 1u8
  ')' => 2u8
  '[' => 3u8
  ']' => 4u8
  '{' => 5u8
  '}' => 6u8
  _ => 9u8

func known (c: U8): U32 => case c of
  '~' => @panic "no such byte"
  'o' => 12
  'r' => 300
  _ => 7

func word (c: U8): Bool => (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_'

func rounds (c: U8): U32 =>
  let x = c.to_u32
  for i in 1..6:
    if x == 111: break
    if x & 1 == 0: continue
    x := (self ^ (self >> 3)) * 77 + i
  return x

"""
        cases = {
            "blocks": "t := self + (rank c).to_u32",
            "keys": "t := self + (close c).to_u32",
            "wide": "t := self + bracket c",
            "classes": "if word c: t := self + 1",
            "inner": "t := self ^ rounds c",
            "lag": "let r = rank c\n    if r <= last: t := self + 1\n    last := r",
            "latest": "if c <= 40u8:\n      continue\n    let r = rank c\n    if r <= last: t := self + 1\n    last := r",
            "older": "if c == 111 and old == 114: t := self + 1\n    old := last\n    last := c",
            "toggle": "if c == 40: on := not self\n    else if c == 111 and not on: t := self + 1",
            "smallest": "low := min self (known c)",
            "panic": "t := self + known c",
            "leaves": "if c == 125 and last == 114: break\n    last := c\n    t := self + 1",
            "kept": "if c <= 44u8:\n      continue\n    out[i] := rank c",
            "bits": "if c == 111: w32 := self | (1u32 << i)",
            "flips": "w64 := self ^ (((rank c) & 1u8).to_u64 << (i + 3).to_u64)",
            "packs": "w64 := self | ((rank c).to_u64 << (i << 3).to_u64)",
        }
        parts = [helpers, """func text (n: U32) -> (pure: Bool): #[U8] =>
  let out: #[U8] = #[]
  let key = b"royg(){}[] ,x_9Q"
  for i in 0..n:
    let q = (i + n) * 2654435769u32
    out := self.push (if pure then key[(q >> 20) & 3] else key[(q >> 20) & 15])
  return out
"""]
        head = """  let s = text n (n & 1 == 1)
  let out = text n false
  let (t, low) = (0u32, 1000u32)
  let (last, old) = (7u8, 3u8)
  let on = false
  let (w32, w64) = (5u32, 9u64)
"""
        tail = """  let h = (t * 31 ^ low) * 31 ^ last.to_u32 * 257 ^ old.to_u32 ^ (if on then 65536 else 0)
  h := (self * 31 ^ w32) * 31 ^ (w64 ^ (w64 >> 29u64)).to_u32
  let at = 0u32
  for ever:
    if at >= n: break
    h := (self ^ out[at].to_u32) * 16777619
    at := self + 1
  return h
"""
        for name, body in cases.items():
            step = body.replace("continue", "count[0] := i + 1\n      continue")
            parts.append(f"func {name}_lanes (n: U32): U32 =>\n{head}  for i in 0u32 .. s.length:\n    let c = s[i]\n    {body}\n{tail}")
            parts.append(f"func {name}_steps (n: U32): U32 =>\n{head}  let count = #[0u32]\n  for ever:\n    let i = count[0]\n    if i >= s.length: break\n"
                         f"    let c = s[i]\n    {step}\n    count[0] := i + 1\n{tail}")
            parts.append(f"io {name} (n: U32): U32 => {name}_lanes n ^ {name}_steps n\n")
        # The one byte that panics is the last of a whole group.
        parts.append("""io trap (n: U32): U32 =>
  let s = text n true
  s[n - 1] := 126u8
  let low = 1000u32
  for c in s:
    low := min self (known c)
  return low
""")
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "bytes.sq"
            source.write_text("\n".join(parts))
            output = source.with_suffix(".wasm")
            report = build(source, output, "--runtime-index-checks").stderr
            lanes = re.findall(r"three: (?:lanes|region) .* simd=1 .*reason=(?:reduce|search|store|ok)", report)
            self.assertGreaterEqual(len(lanes), len(cases) + 1, report)
            for name in cases:
                for n in (0, 1, 15, 16, 17, 31, 48, 64, 65, 131, 300):
                    with self.subTest(name=name, n=n):
                        self.assertEqual(cli("run", output, name, str(n)), "0")
            for n in (1, 16, 64):
                cli("run", output, "trap", str(n), status=3)

    def test_records_match_the_single_steps(self):
        """Loops over arrays of records: whole records, single fields and chained carries."""
        shapes = {
            "pair": {"x": "U32", "y": "U32"}, "three": {"x": "F32", "y": "F32", "z": "F32"},
            "four": {"x": "F32", "y": "F32", "z": "F32", "w": "F32"}, "wide": {"x": "F64", "y": "F64"},
            "small": {"x": "U8", "y": "U8", "z": "U8", "w": "U8"},
            # Too wide for whole vectors, and of several widths.
            "mixed": {"x": "U32", "y": "U64", "z": "U8", "w": "U32", "v": "F32"},
        }
        bodies = {
            # Every field is the same function of its own field.
            "alike": ("three four wide", "a[i] := {all:a[i].@ + b[i].@ * a[i].@}"),
            "turned": ("three four", "a[i] := { ..a[i], x: a[i].y * 0.5, y: b[i].z - a[i].x }"),
            "fields": ("pair small mixed", """a[i].x := self + b[i].x
    a[i].w_ := a[i].x ^ b[i].w_
    a[i].x := a[i].x + 1"""),
            "shifted": ("pair four", "a[i].y := b[i + 1].y + a[i].x"),
            "chosen": ("pair small", "a[i] := if b[i].x > a[i].y then b[i] else a[i]"),
            "sums": ("pair mixed", """t := self + a[i].x.to_u32 * 3 + b[i].y.to_u32
    h := self ^ b[i].x.to_u32"""),
            # Two steps of a generator in each step of the loop.
            "chain": ("pair", """s := self * 1664525 + 1013904223
    a[i].x := s >> 3
    s := self * 1664525 + 1013904223
    a[i].y := s
    t := self + (s >> 16)"""),
        }
        value = {"U32": "(k * 2654435769u32) >> 7", "U64": "k.to_u64 * 81985529216486895u64", "U8": "U32.to_u8 (k * 37 & 255)",
                 "F32": "(if k % 11 == 5 then 1.0 / 0.0 else (U32.to_f32 (k * 77 % 1000)) * 0.37 - 100.0)",
                 "F64": "(U32.to_f64 (k * 77 % 1000)) * 0.37f64 - 100.0f64"}
        bits = {"U32": "@", "U64": "(@ >> 32u64).to_u32 ^ (@ & 4294967295u64).to_u32", "U8": "@.to_u32", "F32": "@.to_bits",
                "F64": "(@.to_bits >> 32u64).to_u32 ^ (@.to_bits & 4294967295u64).to_u32"}
        parts = []
        names = []
        for name, (wanted, body) in bodies.items():
            for shape in wanted.split():
                fields = shapes[shape]
                text = re.sub(r"\{all:(.*)\}", lambda m: "{ " + ", ".join(f"{f}: " + m[1].replace("@", f) for f in fields) + " }", body)
                text = text.replace("w_", "w" if "w" in fields else "y")
                if "{ ..a[i]" in text:
                    rest = ", ".join(f"{f}: a[i].{f}" for f in fields if f not in "xy")
                    text = text.replace(" ..a[i],", "").replace(" }", f", {rest} }}")
                if "chosen" == name:
                    text = "a[i] := { " + ", ".join(f"{f}: if b[i].x > a[i].y then b[i].{f} else a[i].{f}" for f in fields) + " }"
                record = "{ " + ", ".join(f"{f}: {t}" for f, t in fields.items()) + " }"
                item = lambda salt: "{ " + ", ".join(f"{f}: " + value[t].replace("k", f"(k * {n + 3} + {salt})") for n, (f, t) in enumerate(fields.items())) + " }"
                for columns in (False, True):
                    case = f"{name}_{shape}_{'columns' if columns else 'rows'}"
                    names.append(case)
                    fill = lambda v, salt: (f"  let {v} = @array.generate (n + 1) (func k => {item(salt)})\n" if columns else
                                            f"  let {v}: #[{record}] = #[]\n  for k in 0 .. n + 1:\n    {v} := self.push {item(salt)}\n")
                    for kind, loop in (("lanes", f"  for i in 0u32 .. n:\n    {text}\n"),
                                       ("steps", f"  let count = #[0u32]\n  for ever:\n    let i = count[0]\n    if i >= n: break\n    {text}\n    count[0] := i + 1\n")):
                        parts.append(f"func {case}_{kind} (n: U32): U32 =>\n" + fill("a", 1) + fill("b", 9) +
                                     "  let s = 77u32\n  let t = 0u32\n  let h = 0u32\n" + loop +
                                     "  let out = s ^ t * 31 ^ h * 131\n  let at = 0u32\n  for ever:\n    if at > n: break\n" +
                                     "".join(f"    out := (self ^ ({bits[t].replace('@', f'a[at].{f}')})) * 16777619\n" for f, t in fields.items()) +
                                     "    at := self + 1\n  return out\n")
                    parts.append(f"io {case} (n: U32): U32 => {case}_lanes n ^ {case}_steps n\n")
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "records.sq"
            source.write_text("\n".join(parts))
            output = source.with_suffix(".wasm")
            report = build(source, output, "--runtime-index-checks").stderr
            # Where one vector for each element is better, lanes leave the loop to that.
            kinds = re.findall(r"three: lanes .* simd=1 .*reason=(store|reduce)", report)
            whole = re.findall(r"three: scalar .*reason=(fields)", report)
            self.assertGreaterEqual(len(kinds) + len(whole), len(names), report)
            self.assertGreaterEqual(len(re.findall(r"three: record .*reason=ok", report)), len(whole), report)
            self.assertNotRegex(report, r"three: scalar .* reason=(?!nested-loop|gather|loop-guard|fields)")
            for name in names:
                for n in (0, 1, 3, 4, 7, 16, 17, 31, 66, 131):
                    with self.subTest(name=name, n=n):
                        self.assertEqual(cli("run", output, name, str(n)), "0")

    def test_element_updates_match_a_model(self):
        """Updates of whole elements, by any index: optional records, conditions and early steps."""
        def f32(x):
            return struct.unpack("<f", struct.pack("<f", x))[0]

        def bits(x):
            return 0x7FC00000 if x != x else struct.unpack("<I", struct.pack("<f", x))[0]

        def cell(k):
            return None if k % 7 == 3 else (f32(k * 0.5), -1.5 if k % 4 == 1 else 2.0, float(k % 5))

        def rate(k):
            return None if k % 5 == 4 else (0.5, f32(-0.25 * (k % 9)), math.inf if k == 11 else 0.125)

        def moved(a, b, y=lambda y, v: f32(y + v)):
            return f32(a[0] + b[0]), y(a[1], b[1]), f32(a[2] + b[2])

        scaled = lambda a, b: tuple(f32(x + f32(v * f32(0.016))) for x, v in zip(a, b))
        floor = lambda y, v: max(0.0, f32(f32(y + v) - 0.5))
        both = """if let $Just ($P { x, y, z }) = a[AT]:
      if let $Just ($P { x: vx, y: vy, z: vz }) = b[AT]:
        """
        put = "a[AT] := $Just ($P { x: x + vx, y: y + vy, z: z + vz })"
        bodies = {
            "sum": (both + put, lambda a, b, i: moved(a, b)),
            "scaled": (both + "a[AT] := $Just ($P { x: x + vx * 0.016, y: y + vy * 0.016, z: z + vz * 0.016 })",
                       lambda a, b, i: scaled(a, b)),
            "floor": (both + "a[AT] := $Just ($P { x: x + vx, y: max 0.0 (y + vy - 0.5), z: z + vz })",
                      lambda a, b, i: moved(a, b, floor)),
            "guard": ("if AT % 3 == 1: continue\n    " + both + f"if y > 0.0: {put}",
                      lambda a, b, i: moved(a, b) if i % 3 != 1 and a[1] > 0 else a),
            "gone": (both + f"if y < 0.0: a[AT] := $Nothing\n        else: {put}", lambda a, b, i: None if a[1] < 0 else moved(a, b)),
            "named": ("let old = a[AT]\n    let by = b[AT]\n    if let $Just ($P { x, y, z }) = old:\n      "
                      "if let $Just ($P { x: vx, y: vy, z: vz }) = by:\n        " + put, lambda a, b, i: moved(a, b)),
            "swapped": (both + "a[AT] := $Just ($P { x: y, y: x, z: z + vx })", lambda a, b, i: (a[1], a[0], f32(a[2] + b[0]))),
        }
        parts = ["type P is data = $P { x: F32, y: F32, z: F32 }\n"]
        for name, (body, _) in bodies.items():
            for where, head in (("row", ""), ("any", "let id = ids[i]\n    ")):
                text = head + body.replace("AT", "id" if head else "i")
                parts.append(f"""@[noinline]
func {name}_{where}_run (own a: #[Maybe P]) -> (b: #[Maybe P]) -> (ids: #[U32]): #[Maybe P] =>
  for i in 0 .. ids.length:
    {text}
  return a

io {name}_{where} (n: U32): U32 =>
  let a = {name}_{where}_run (cells n) (rates n) #[i * 7 % (if n == 0 then 1 else n) | i <- 0 .. n]
  let h = 0u32
  for item in a:
    if let $Just ($P {{ x, y, z }}) = item:
      h := ((self * 31 + x.to_bits) * 31 + y.to_bits) * 31 + z.to_bits
    else:
      h := self * 31 + 5
  return h
""")
        parts.append("""
func cells (n: U32): #[Maybe P] => #[
  if k % 7 == 3 then $Nothing else $Just ($P { x: k.to_f32 * 0.5, y: if k % 4 == 1 then 0.0 - 1.5 else 2.0, z: (k % 5).to_f32 }) | k <- 0 .. n]
func rates (n: U32): #[Maybe P] => #[
  if k % 5 == 4 then $Nothing else $Just ($P { x: 0.5, y: (k % 9).to_f32 * (0.0 - 0.25), z: if k == 11 then 1.0 / 0.0 else 0.125 }) | k <- 0 .. n]
""")
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "elements.sq"
            source.write_text("\n".join(parts))
            output = source.with_suffix(".wasm")
            report = build(source, output, "--runtime-index-checks").stderr
            self.assertGreaterEqual(len(re.findall(r"three: record .*reason=ok", report)), 10, report)
            for name, (_, step) in bodies.items():
                for where in ("row", "any"):
                    for n in (0, 1, 2, 5, 16, 30):
                        # Seven has no factor in common with these sizes, so each index comes once.
                        a, b = [cell(k) for k in range(n)], [rate(k) for k in range(n)]
                        h = 0
                        for i, (x, y) in enumerate(zip(a, b)):
                            new = step(x, y, i) if x and y else x
                            for part in map(bits, new) if new else (5,):
                                h = (h * 31 + part) & 0xFFFFFFFF
                        with self.subTest(name=name, where=where, n=n):
                            self.assertEqual(int(cli("run", output, f"{name}_{where}", str(n))) & 0xFFFFFFFF, h)

    def test_conditional_stores_and_sums_match_a_model(self):
        """Lanes write back what an element had on a step that does not store it."""
        source_text = """
type P is data = $P { x: U32, y: U32 }

func fill (n: U32) -> (by: U32): #[U32] => #[(k * by) % 101 | k <- 0 .. n]

io nested (n: U32): U32 =>
  let a = fill n 37
  let b = fill n 53
  let c = fill n 71
  for i in 0 .. n:
    if a[i] % 5 == 2: continue
    if a[i] > b[i]:
      a[i] := b[i] + 1
      if c[i] > 50: c[i] := a[i] * 2
    else:
      b[i] := self + a[i]
  let h = 0u32
  for i in 0 .. n:
    h := ((self * 31 + a[i]) * 31 + b[i]) * 31 + c[i]
  return h

io options (n: U32): U32 =>
  let a = fill n 37
  let out: #[Maybe U32] = #[if a[i] % 3 == 0 then $Nothing else $Just (a[i] * 2) | i <- 0 .. n]
  for i in 0 .. n:
    if let $Just v = out[i]:
      if v > 60: out[i] := $Nothing
      else: out[i] := $Just (v + i)
  let h = 0u32
  for item in out:
    if let $Just v = item: h := self * 31 + v + 1
    else: h := self * 31
  return h
"""
        def fill(n, by):
            return [k * by % 101 for k in range(n)]

        def nested(n):
            a, b, c, h = fill(n, 37), fill(n, 53), fill(n, 71), 0
            for i in range(n):
                if a[i] % 5 == 2:
                    continue
                if a[i] > b[i]:
                    a[i] = b[i] + 1
                    if c[i] > 50:
                        c[i] = a[i] * 2
                else:
                    b[i] += a[i]
            for row in zip(a, b, c):
                for part in row:
                    h = (h * 31 + part) & 0xFFFFFFFF
            return h

        def options(n):
            h = 0
            for i, v in enumerate(fill(n, 37)):
                v = None if v % 3 == 0 else v * 2
                v = None if v is None or v > 60 else v + i
                h = (h * 31 + (0 if v is None else v + 1)) & 0xFFFFFFFF
            return h

        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "stores.sq"
            source.write_text(source_text)
            output = source.with_suffix(".wasm")
            report = build(source, output, "--runtime-index-checks").stderr
            self.assertGreaterEqual(len(re.findall(r"three: lanes .* simd=1 .*reason=store", report)), 2, report)
            for name, model in (("nested", nested), ("options", options)):
                for n in (0, 1, 3, 4, 5, 16, 17, 100):
                    with self.subTest(name=name, n=n):
                        self.assertEqual(int(cli("run", output, name, str(n))) & 0xFFFFFFFF, model(n))

    def test_loops_inside_of_loops_match_a_model(self):
        """A group of steps runs the loop inside of them together, each step as long as it needs."""
        source_text = """
func fill (n: U32) -> (by: U32): #[U32] => #[(k * by) % 101 | k <- 0 .. n]

io collatz (n: U32): U32 =>
  let total = 0u32
  for i in 1 .. n + 1:
    let x = i
    let steps = 0u32
    for ever:
      if steps >= 70: break
      if x == 1: break
      x := if x & 1 == 0 then x >> 1 else self * 3 + 1
      steps := self + 1
    total := self + steps
  return total

io last (n: U32): U32 =>
  let m = (n & 7) + 2
  let a = fill (n * m) 37
  let out = fill n 3
  for i in 0 .. n:
    let at = i
    let sum = 0u32
    if a[i] > 20:
      for k in 0 .. m:
        sum := self * 3 + a[k * n + i]
        if sum % 4 == 1:
          at := k + 100
          break
        at := self + 1
    out[i] := sum * 7 + at
  let h = 0u32
  for x in out:
    h := self * 31 + x
  return h

io product (n: U32): U32 =>
  let m = (n & 7) + 2
  let a = fill (n * m) 37
  let b = fill (n * m) 53
  let c = fill (n * n) 0
  for row in 0 .. n:
    for col in 0 .. n:
      let total = 0u32
      for k in 0 .. m:
        total := self + a[row * m + k] * b[k * n + col]
      c[row * n + col] := total
  let h = 0u32
  for x in c:
    h := self * 31 + x
  return h

io rows (n: U32): U32 =>
  let m = (n & 7) + 2
  let a = fill (n * m) 37
  let b: #[F32] = #[U32.to_f32 (k * 53 % 101) | k <- 0 .. n * m]
  let c: #[F32] = #[0.0 | _ <- 0 .. n * n]
  for row in 0 .. n:
    for k in 0 .. m:
      let by = U32.to_f32 a[row * m + k]
      for col in 0 .. n:
        c[row * n + col] := self + by * b[k * n + col]
  let h = 0u32
  for x in c:
    h := self * 31 + F32.to_u32 x
  return h

io short (n: U32): U32 =>
  let m = (n & 7) + 2
  let b = fill (n * m - 1) 53
  let c = fill n 0
  for k in 0 .. m:
    for col in 0 .. n:
      c[col] := self * 3 + b[k * n + col]
  return c[0]

io fixed_break (n: U32): U32 =>
  let total = 0u32
  for i in 0 .. n:
    let count = 0u32
    if i > 0:
      for _ in 0 .. (n + 1):
        if U32.to_f32 i > -2.25: break
        count := self + 1
    total := self + count
  return total

io zero_turns (n: U32): U32 =>
  let a = fill 2 37
  let b = fill 2 53
  let c = fill n 11
  for k in 5 .. 2:
    let aik = a[k + 100]
    for col in 0 .. n:
      c[col] := self + aik * b[k * n + col + 100]
  let h = 0u32
  for x in c:
    h := self * 31 + x
  return h
"""
        def fill(n, by):
            return [k * by % 101 for k in range(n)]

        def mixed(values):
            h = 0
            for x in values:
                h = (h * 31 + x) & 0xFFFFFFFF
            return h

        def collatz(n):
            total = 0
            for x in range(1, n + 1):
                steps = 0
                while steps < 70 and x != 1:
                    x = x >> 1 if x & 1 == 0 else x * 3 + 1
                    steps += 1
                total += steps
            return total

        def last(n):
            m = (n & 7) + 2
            a, out = fill(n * m, 37), []
            for i in range(n):
                at, total = i, 0
                for k in range(m if a[i] > 20 else 0):
                    total = (total * 3 + a[k * n + i]) & 0xFFFFFFFF
                    if total % 4 == 1:
                        at = k + 100
                        break
                    at += 1
                out.append(total * 7 + at)
            return mixed(out)

        def product(n):
            m = (n & 7) + 2
            a, b = fill(n * m, 37), fill(n * m, 53)
            return mixed(sum(a[row * m + k] * b[k * n + col] for k in range(m)) for row in range(n) for col in range(n))

        def zero_turns(n):
            return mixed([k * 11 % 101 for k in range(n)])

        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "loops.sq"
            source.write_text(source_text)
            output = source.with_suffix(".wasm")
            report = build(source, output, "--runtime-index-checks").stderr
            self.assertGreaterEqual(len(re.findall(r"three: lanes .* simd=1 .*reason=turns", report)), 3, report)
            self.assertGreaterEqual(len(re.findall(r"three: lanes .* simd=1 .*reason=across", report)), 2, report)
            for name, model in (("collatz", collatz), ("last", last), ("product", product), ("rows", product), ("fixed_break", lambda _n: 0), ("zero_turns", zero_turns)):
                for n in (0, 1, 3, 4, 5, 8, 9, 16, 19, 37):
                    with self.subTest(name=name, n=n):
                        self.assertEqual(int(cli("run", output, name, str(n))) & 0xFFFFFFFF, model(n))
            for n in (1, 4, 9, 33):
                with self.subTest(name="short", n=n):
                    self.assertRaisesRegex(AssertionError, "unreachable|trap|panic", cli, "run", output, "short", str(n))

    def test_cli_passes_experiment_options(self):
        for flags in ([], [STRICT], [STRICT, BITS]):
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
            for name, flags in (("words", []), ("bits", [BITS])):
                image = Path(work) / (name + ".wasm")
                report = build(src, image, *flags).stderr
                if BITS in flags:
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
        collect_source = """io count (text: #[U8]): U32 =>
  let prev = 0u8
  let older = 0u8
  let total = 1u32
  for ch in text:
    if ch == 10 or (prev == 13 and ch != 10) or (older == 226 and prev == 128 and (ch == 168 or ch == 169)):
      total := self + 1
    older := prev
    prev := ch
  return if prev == 13 then total + 1 else total

io starts (text: #[U8]): #[U32] =>
  let starts: #[U32] = #[0]
  for i in 0u32..text.length:
    let ch = text.at i
    let row = ch == 10 or (ch == 13 and (i + 1 == text.length or text.at (i + 1) != 10))
    let separator = (ch == 168 or ch == 169) and i >= 2 and text.at (i - 1) == 128 and text.at (i - 2) == 226
    if row or separator:
      starts := self.push (i + 1)
  return starts

io select (xs: #[U32]): #[U32] =>
  let out: #[U32] = #[0]
  let count = 0u32
  for x in xs:
    count := self + 1
    if x < 42:
      out := self.push (x * count)
  return out

io even (n: U32): #[U32] =>
  return #[i + 1 | i <- 0u32..n, i & 1 == 0]

io all (n: U32): #[U32] =>
  let out: #[U32] = #[0]
  for i in 0u32..n:
    if n > 0: out := self.push i
  return out
"""
        with tempfile.TemporaryDirectory() as work:
            source = Path(work) / "collect.sq"
            source.write_text(collect_source)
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
        examples = ROOT / "benchmarks/collection-fusion"
        clock_prefix = """io direct (n: U32): U32 => #[i + 1u32 | i <- 0u32..n].length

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

"""
        with tempfile.TemporaryDirectory() as work:
            src = Path(work) / "observations.sq"
            src.write_text(clock_prefix + "\n".join(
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
            skipped = build(src, Path(work) / "small.wasm", "--heap-mb", "1").stderr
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
            for name, flags in (("words", []), ("bits", [BITS]), ("mem64", ["--memory64"])):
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
            for name, flags in (("words", []), ("bits", [BITS]), ("mem64", ["--memory64"])):
                img = Path(work) / (name + ".wasm")
                rep = build(src, img, *flags).stderr
                if name == "words":
                    self.assertGreaterEqual(rep.count("simd=1") + rep.count("cursor-memories"), 7, rep)
                elif name == "mem64":
                    self.assertEqual(rep.count("simd=1"), 0, rep)
                images.append(str(img))
            subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const [words, bits, mem64] = process.argv.slice(2).map(p => loadGuest(p));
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
  const exp = mem64.invoke("dispatch", c) >>> 0;
  assert.equal(words.invoke("dispatch", c) >>> 0, exp);
  assert.equal(bits.invoke("dispatch", c) >>> 0, exp);
}
""", RUN.with_name("instance.mjs").as_uri(), *images], check=True, timeout=90)

    def test_wave5_nominal_sink_swizzle_and_fastforward(self) -> None:
        with tempfile.TemporaryDirectory() as work:
            src = Path(work) / "wave5.sq"
            src.write_text("""type Lines is data = $Lines { starts: #[U32] }

@[invariant(xs.length >= 2)]
type NonEmpty is data = $NonEmpty { xs: #[U32] }

const ident_class: #[U8] = make_ident_class ()

func classify_ident_byte (i: U32): U8 =>
  if i >= 0x80: return 2
  let b = i.to_u8
  let lb = b | 0x20u8
  if (lb >= 'a' and lb <= 'z') or (b >= '0' and b <= '9') or b == '_' or b == '$': return 1
  if b == 92u8: return 2
  return 0

func make_ident_class (): #[U8] => #[classify_ident_byte i | i <- 0..256u32]

const small_lut: #[U8] = #[
  1u8, 0u8, 1u8, 1u8, 0u8, 1u8, 0u8, 0u8,
  1u8, 1u8, 0u8, 1u8, 0u8, 0u8, 1u8, 1u8
]

@[noinline]
func collect_lines (text: &[U8]): Lines =>
  let starts: #[U32] = #[0]
  for i in 0u32..text.length:
    let ch = text.at i
    let row = ch == 10u8 or (ch == 13u8 and (i + 1 == text.length or text.at (i + 1) != 10u8))
    let sep = (ch == 168u8 or ch == 169u8) and i >= 2 and text.at (i - 1) == 128u8 and text.at (i - 2) == 226u8
    if row or sep:
      starts := self.push (i + 1)
  return $Lines { starts: starts }

@[noinline]
func collect_nonempty (text: &[U8]): NonEmpty =>
  let xs: #[U32] = #[0]
  for i in 0u32..text.length:
    if text.at i == 10u8:
      xs := self.push (i + 1)
  return $NonEmpty { xs: xs }

@[noinline]
func count_ident_ascii (text: &[U8]): U32 =>
  let total: U32 = 0
  for i in 0u32..text.length:
    let b = text.at i
    let lb = b | 0x20u8
    if (lb >= 'a' and lb <= 'z') or (b >= '0' and b <= '9') or b == '_' or b == '$':
      total := self + 1
  return total

@[noinline]
func count_mixed_256 (text: &[U8]): U32 =>
  let total: U32 = 0
  for i in 0u32..text.length:
    let b = text.at i
    let lo = b == 0x09u8 or b == 0x20u8 or b == 0x3au8 or b == 0x7eu8
    let hi = (b >= 0x80u8 and b <= 0x8fu8) or b == 0xa5u8 or b == 0xc3u8 or b == 0xfeu8
    if lo or hi:
      total := self + 1
  return total

@[noinline]
func count_hi_only (text: &[U8]): U32 =>
  let total: U32 = 0
  for i in 0u32..text.length:
    let b = text.at i
    if (b >= 0x80u8 and b <= 0x8bu8) or b == 0xa1u8 or b == 0xb7u8 or b == 0xd0u8 or b == 0xffu8:
      total := self + 1
  return total

@[noinline]
func skip_non_hi_only (text: &[U8]) -> (start: U32): U32 =>
  let i = start
  while i < text.length:
    let b = text.at i
    if (b >= 0x80u8 and b <= 0x8bu8) or b == 0xa1u8 or b == 0xb7u8 or b == 0xd0u8 or b == 0xffu8:
      break
    i := self + 1
  return i

@[noinline]
func count_signed_i8 (raw: &[U8]): U32 =>
  let total: U32 = 0
  for i in 0u32..raw.length:
    let s = raw.at i |> U8.to_i8
    if (s >= -12i8 and s <= -3i8) or s == -128i8 or s == 0i8 or s == 42i8 or s == 127i8:
      total := self + 1
  return total

@[noinline]
func scan_ident_lut (text: &[U8]) -> (start: U32): U32 =>
  let end = start
  let cls_tbl = ident_class[..]
  while end < text.length:
    let idx = text[end].to_u32
    let cls = if idx < cls_tbl.length then cls_tbl[idx] else 2u8
    if cls == 1u8:
      end := self + 1
    else:
      if cls == 2u8: return 0xffffffffu32
      break
  return end

@[noinline]
func scan_subslice_lut (text: &[U8]) -> (start: U32): U32 =>
  if ident_class.length < 50: return start
  let end = start
  let sub = ident_class[10..50]
  while end < text.length:
    let idx = text[end].to_u32
    let cls = if idx < sub.length then sub[idx] else 0u8
    if cls == 1u8:
      end := self + 1
    else:
      break
  return end

@[noinline]
func scan_small_lit_lut (text: &[U8]) -> (start: U32): U32 =>
  let end = start
  let tbl = small_lut[..]
  while end < text.length:
    let idx = text[end].to_u32
    let cls = if idx < tbl.length then tbl[idx] else 0u8
    if cls == 1u8:
      end := self + 1
    else:
      if idx == 1u32: return 0xeeeeeee0u32
      break
  return end

@[noinline]
func scan_with_cold_flag (text: &[U8]) -> (start: U32): U32 =>
  let i = start
  let bang = false
  for ever:
    if i >= text.length:
      break
    let b = text[i]
    if (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '_':
      i := self + 1
    else:
      if b == '!':
        bang := true
      break
  return (i << 1) | (if bang then 1 else 0)

@[noinline]
func check_utf8_view (text: &[U8]): U32 =>
  return case String.from_bytes_view text of
    $Just _ => 1u32
    $Nothing => 0u32

@[noinline]
func skip_ident_ascii (text: &[U8]) -> (start: U32): U32 =>
  let i = start
  while i < text.length:
    let b = text.at i
    let lb = b | 0x20u8
    if (lb >= 'a' and lb <= 'z') or (b >= '0' and b <= '9') or b == '_' or b == '$':
      i := self + 1
    else:
      break
  return i

@[noinline]
func opaque_helper (x: U32): U32 => x ^ 0x5a5au32

@[noinline]
func scan_limit_rollback (text: &[U8]) -> (limit_in: U32): U32 =>
  if limit_in > text.length: return 0
  let i: U32 = 0
  for ever:
    if i >= limit_in:
      break
    let b = text[i]
    if b == 'b':
      if i < text.length:
        let _ = opaque_helper i
      break
    else:
      if b == 'a':
        i := self + 1
      else:
        break
  return i

@[noinline]
func scan_signed_ff (raw: &[U8]) -> (start: U32): U32 =>
  let i = start
  for ever:
    if i >= raw.length:
      return i
    let s = raw[i] |> U8.to_i8
    if (s >= -10i8 and s <= -1i8) or (s >= 65i8 and s <= 90i8):
      i := self + 1
    else:
      if s == -128i8: return 0xdead0000u32 | i
      break
  return i

@[noinline]
func collect_lines_in_fork (text: &[U8]): Lines =>
  let starts: #[U32] = #[0u32]
  for i in 0u32..text.length:
    let b = text.at i
    if b == 10u8:
      starts := self.push (i + 1)
  return $Lines { starts }

@[noinline]
func collect_lines_fork (text: &[U8]) -> (do_bail: Bool): U32 =>
  let out: #[U32] = #[99u32]
  let res = fork out:
    let lines = collect_lines_in_fork text
    out := self.push lines.starts.length
    if do_bail:
      return lines.starts.length + out.length
    return lines.starts.length
  return res * 1000 + out.length * 10 + out[0]

io dispatch (pkt: #[U8]): U32 =>
  if pkt.length < 2: return 0
  let mode = pkt[0].to_u32
  let start = pkt[1].to_u32
  let text = pkt[2..pkt.length]
  if mode == 0:
    let lines = collect_lines text
    let h: U32 = lines.starts.length
    for j in 0u32..lines.starts.length:
      h := (self * 31) ^ lines.starts[j]
    return h
  if mode == 1: return count_ident_ascii text
  if mode == 2: return count_mixed_256 text
  if mode == 3: return count_hi_only text
  if mode == 4: return skip_non_hi_only text start
  if mode == 5: return count_signed_i8 text
  if mode == 6: return scan_ident_lut text start
  if mode == 7: return scan_subslice_lut text start
  if mode == 8: return scan_small_lit_lut text start
  if mode == 9: return scan_with_cold_flag text start
  if mode == 10: return check_utf8_view text
  if mode == 12: return skip_ident_ascii text start
  if mode == 13: return scan_limit_rollback text start
  if mode == 14: return scan_signed_ff text start
  if mode == 15: return collect_lines_fork text (start != 0)
  let ne = collect_nonempty text
  return ne.xs.length
""")
            images = []
            for name, flags in (("words", []), ("bits", [BITS]), ("mem64", ["--memory64"])):
                img = Path(work) / (name + ".wasm")
                rep = build(src, img, *flags).stderr
                if name == "words":
                    self.assertGreaterEqual(rep.count("collect=1"), 2, rep)
                    self.assertGreaterEqual(rep.count("three: fastforward") + rep.count("cursor-memories"), 6, rep)
                    self.assertGreaterEqual(rep.count("simd=1") + rep.count("cursor-memories"), 13, rep)
                    wat = subprocess.check_output(["wasm2wat", img], text=True)
                    self.assertIn("v128.load", loop_body(wat, "scan_small_lit_lut"))
                    self.assertNotIn("v128.load", loop_body(wat, "scan_subslice_lut"))
                    par = Path(work) / "words_par.wasm"
                    build(src, par, *flags, "--frontend-workers", "4", "--semantic-workers", "4")
                    self.assertEqual(img.read_bytes(), par.read_bytes(), "serial vs parallel Wasm mismatch")
                elif name == "mem64":
                    self.assertEqual(rep.count("simd=1"), 0, rep)
                    self.assertEqual(rep.count("three: fastforward"), 0, rep)
                images.append(str(img))
            subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const [words, bits, mem64] = process.argv.slice(2).map(p => loadGuest(p));
const pkt = (mode, start, bytes) => Buffer.concat([Buffer.from([mode, start & 255]), Buffer.from(bytes)]);

const all256 = Buffer.from(Array.from({ length: 256 }, (_, i) => i));
const shifted512 = Buffer.concat([Buffer.from([0x00, 0x7f, 0x80]), all256, all256]);
const cases = [];

// Mode 0: $Lines { starts } collector (LF, CR, CRLF, UTF-8 U+2028/U+2029, boundaries).
for (const bytes of [
  [], [10], [13], [13, 10], [226, 128, 168], [226, 128, 169], [226, 128, 170],
  Buffer.from("a".repeat(15) + "\\n" + "b".repeat(16) + "\\r\\n" + "c".repeat(17) + "\\r"),
  Buffer.concat([Buffer.alloc(14, 0x61), Buffer.from([0xe2, 0x80, 0xa8]), Buffer.alloc(17, 0x62), Buffer.from([0x0d, 0x0a, 0xe2, 0x80, 0xa9])]),
  all256,
]) {
  cases.push(pkt(0, 0, bytes));
}

// Modes 1-5: swizzle byte sets across all 256 byte values & alignments.
for (const buf of [Buffer.alloc(0), Buffer.from([0, 0x7f, 0x80, 0xff]), all256, shifted512]) {
  cases.push(pkt(1, 0, buf));
  cases.push(pkt(2, 0, buf));
  cases.push(pkt(3, 0, buf));
  cases.push(pkt(5, 0, buf));
}
for (const st of [0, 1, 2, 15, 16, 17, 120, 128, 140, 255]) {
  cases.push(pkt(4, st, all256));
}
cases.push(pkt(4, 0, Buffer.alloc(40, 0x41)));

// Mode 6: ident_class 256-byte comprehension LUT fast-forward (stops at 0, 1, 2, 15, 16, 17, 32, 33, backslash, non-ASCII, EOF).
for (const text of [
  "", " ", "\\\\", "\\u00e9", "a", "abc ", "a".repeat(15) + " ", "a".repeat(16) + " ",
  "a".repeat(17) + " ", "a".repeat(32) + ";", "a".repeat(33) + "\\\\rest",
  "a".repeat(20) + "0123456789_$Z" + String.fromCharCode(0x80) + "x",
  "HTMLCanvasElement_1234567890$extra",
  "__".repeat(25),
]) {
  for (const st of [0, 1, 2, 15, 16, text.length]) {
    if (st <= 255) cases.push(pkt(6, st, Buffer.from(text, "latin1")));
  }
}

// Mode 7: subslice ident_class[10..50] must NOT be folded as full 256-byte LUT!
for (const bytes of [
  [38, 39, 40, 41, 42, 0],
  Array.from({ length: 40 }, (_, i) => i < 20 ? 38 : 0),
  Array.from({ length: 40 }, (_, i) => i < 20 ? 26 : 0),
  all256,
]) {
  cases.push(pkt(7, 0, bytes));
  cases.push(pkt(7, 2, bytes));
}

// Mode 8: small 16-byte literal LUT fast-forward + out-of-range fallback.
for (const bytes of [
  [], [0, 2, 3, 5, 8, 9, 11, 14, 15, 4],
  [...Array(20).fill(2), 1, 0],
  [...Array(16).fill(15), 16, 0],
  [...Array(33).fill(8), 200, 1],
  [...Array(25).fill(3)],
]) {
  cases.push(pkt(8, 0, bytes));
  cases.push(pkt(8, 1, bytes));
}

// Mode 9: multi-carry fast-forward with cold-path flag mutation.
for (const text of [
  "", "!", ";", "abc!", "abc;", "a".repeat(16) + "!", "a".repeat(16) + ";",
  "a".repeat(33) + "!", "a".repeat(33) + " ", "a".repeat(40),
]) {
  for (const st of [0, 1, 2, 15, 16, text.length]) {
    cases.push(pkt(9, st, text));
  }
}

// Mode 10: utf8_view_valid ASCII fast-forward + valid/invalid multi-byte UTF-8 at every boundary.
for (const bytes of [
  Buffer.alloc(0),
  Buffer.from("hello"),
  Buffer.alloc(16, 0x61),
  Buffer.alloc(65, 0x7a),
  Buffer.from("a".repeat(15) + "é" + "b".repeat(20) + "😀" + "c".repeat(18) + "日本語"),
  Buffer.from("a".repeat(16) + "é"),
  Buffer.from("a".repeat(17) + "😀"),
  Buffer.concat([Buffer.alloc(15, 0x61), Buffer.from([0x80])]),
  Buffer.concat([Buffer.alloc(16, 0x61), Buffer.from([0xc0, 0xaf])]),
  Buffer.concat([Buffer.alloc(17, 0x61), Buffer.from([0xe0, 0x80, 0x80])]),
  Buffer.concat([Buffer.alloc(32, 0x61), Buffer.from([0xed, 0xa0, 0x80])]),
  Buffer.concat([Buffer.alloc(33, 0x61), Buffer.from([0xf4, 0x90, 0x80, 0x80])]),
  Buffer.concat([Buffer.alloc(40, 0x61), Buffer.from([0xf0, 0x90, 0x80])]),
]) {
  cases.push(pkt(10, 0, bytes));
}

// Mode 11: constructor invariant guard — valid (>= 1 newline -> xs.length >= 2).
cases.push(pkt(11, 0, "a".repeat(20) + "\\nb"));

// Mode 12: kind == 5 (complement of ASCII-only, hi == 0xff) across all 256 byte values.
for (const text of [
  "", " ", "abc ", "a".repeat(16) + " ", "a".repeat(20) + String.fromCharCode(0x80) + "z",
  "a".repeat(20) + String.fromCharCode(0xff) + "z", "HTML_09$x" + "a".repeat(25) + ";",
]) {
  for (const st of [0, 1, 2, 16, text.length]) cases.push(pkt(12, st, Buffer.from(text, "latin1")));
}
cases.push(pkt(12, 0, all256));

// Mode 13: Blocker #1 regression — limit <= text.length with rolled-back speculative arm.
for (const lim of [0, 1, 5, 10, 15, 16, 17, 32, 60, 100]) {
  cases.push(pkt(13, lim, Buffer.alloc(60, 0x61)));
}

// Mode 14: signed I8 through tryThreeLoopFastForward (negative range, positive range, -128 escaping return).
for (const bytes of [
  Buffer.alloc(0),
  Buffer.from([0x41, 0x5a, 0xf6, 0xff, 0x00]),
  Buffer.concat([Buffer.alloc(20, 0xf6), Buffer.from([0x80, 0x41])]),
  Buffer.concat([Buffer.alloc(17, 0x50), Buffer.alloc(17, 0xff), Buffer.from([0x7f])]),
  Buffer.concat([Buffer.alloc(33, 0x42), Buffer.from([0x80])]),
  all256,
]) {
  for (const st of [0, 1, 2, 15, 16]) {
    if (st <= bytes.length) cases.push(pkt(14, st, bytes));
  }
}

// Mode 15: $Lines collector called inside a fork/abort handler (mayFork == true).
for (const bail of [0, 1]) {
  cases.push(pkt(15, bail, "a".repeat(20) + "\\n" + "b".repeat(20) + "\\n"));
}

for (const c of cases) {
  const exp = mem64.invoke("dispatch", c) >>> 0;
  assert.equal(words.invoke("dispatch", c) >>> 0, exp, `words mismatch mode=${c[0]} start=${c[1]}`);
  assert.equal(bits.invoke("dispatch", c) >>> 0, exp, `bits mismatch mode=${c[0]} start=${c[1]}`);
}

// Mode 11 negative: invariant violation (no newline -> xs.length == 1 < 2) MUST trap in all modes!
const trapPkt = pkt(11, 0, "no_newline_at_all_1234567890");
for (const [label, mod] of [["words", words], ["bits", bits], ["mem64", mem64]]) {
  let trapped = false;
  try { mod.invoke("dispatch", trapPkt); } catch { trapped = true; }
  assert.equal(trapped, true, `${label} failed to trap on $NonEmpty constructor invariant!`);
}
""", RUN.with_name("instance.mjs").as_uri(), *images], check=True, timeout=90)

    def test_soundness_postloop_dag_and_incremental_edits(self) -> None:
        with tempfile.TemporaryDirectory() as work:
            w = Path(work)
            # 1. Blocker 1 (independent stream reductions), Blocker 2 (limit vs text.length),
            #    Blocker 3 (nonterminating helper in fast-forward), Major 4 (post-loop DAG sharing).
            src = w / "soundness.sq"
            src.write_text("""@[noinline]
func diff_streams (xs: #[U32]) -> (ys: #[U32]): U32 =>
  let end = if xs.length < ys.length then xs.length else ys.length
  let a = 0u32
  let b = 0u32
  for i in 0u32..end:
    a := self + xs[i]
    b := self + ys[i]
  return a - b

@[noinline]
func scan_len_vs_limit (text: &[U8]) -> (limit: U32): U32 =>
  if limit > text.length:
    return 0
  let i = 0u32
  for ever:
    if i >= limit:
      break
    let b = text[i]
    if text.length != limit:
      return 777u32 + i
    if b == 97u8:
      i := self + 1
    else:
      break
  return i

func check_nonterm (b: U8): Bool =>
  let x = 0u32
  while b == 97u8:
    x := self + 1
  return b != 0u8

@[noinline]
func scan_with_nonterm_helper (text: &[U8]): U32 =>
  let i = 0u32
  for ever:
    if i >= text.length:
      break
    let b = text[i]
    if check_nonterm b:
      i := self + 1
    else:
      break
  return i

@[noinline]
func postloop_doublings_affine (n: U32): U32 =>
  let x = 1u32
  for _ in 0u32..n:
    x := self + 3
  let a0 = x
  let a1 = a0 + a0
  let a2 = a1 + a1
  let a3 = a2 + a2
  let a4 = a3 + a3
  let a5 = a4 + a4
  let a6 = a5 + a5
  let a7 = a6 + a6
  let a8 = a7 + a7
  let a9 = a8 + a8
  let a10 = a9 + a9
  let a11 = a10 + a10
  let a12 = a11 + a11
  let a13 = a12 + a12
  let a14 = a13 + a13
  let a15 = a14 + a14
  return a15

@[noinline]
func postloop_doublings_stream (xs: &[U8]): U32 =>
  let x = 1u32
  for i in 0u32..xs.length:
    if xs.at i == 97u8:
      x := self + 1
  let a0 = x
  let a1 = a0 + a0
  let a2 = a1 + a1
  let a3 = a2 + a2
  let a4 = a3 + a3
  let a5 = a4 + a4
  let a6 = a5 + a5
  let a7 = a6 + a6
  let a8 = a7 + a7
  let a9 = a8 + a8
  let a10 = a9 + a9
  let a11 = a10 + a10
  let a12 = a11 + a11
  let a13 = a12 + a12
  let a14 = a13 + a13
  let a15 = a14 + a14
  return a15

io run_diff (xs: #[U32]): U32 =>
  let ys: #[U32] = #[15u32, 17, 7, 42, 3, 9, 11, 21, 5, 13, 19, 23, 29, 31, 37, 41, 43, 47, 53]
  return diff_streams xs ys

io run_limit (pkt: #[U8]): U32 =>
  if pkt.length < 1: return 0
  return scan_len_vs_limit pkt[1..pkt.length] pkt[0].to_u32

io run_nonterm_safe (buf: #[U8]): U32 => scan_with_nonterm_helper buf[..]
io run_dag_affine (n: U32): U32 => postloop_doublings_affine n
io run_dag_stream (buf: #[U8]): U32 => postloop_doublings_stream buf[..]
""")
            images = []
            for name, flags in (("words", []), ("bits", [BITS]), ("mem64", ["--memory64"])):
                img = w / f"{name}.wasm"
                rep = build(src, img, *flags).stderr
                if name == "words":
                    # scan_with_nonterm_helper must never fast-forward; scan_len_vs_limit may use Mode B
                    # preloop-guarded fast-forward as long as `text.length != limit` still returns 777.
                    wat = subprocess.check_output(["wasm2wat", img], text=True)
                    self.assertNotIn("v128.load", loop_body(wat, "scan_with_nonterm_helper"))
                    self.assertLess(named_body(wat, "postloop_doublings_affine").count("i32.add"), 32)
                    self.assertLess(loop_body(wat, "postloop_doublings_stream").count("i32.add"), 32)
                images.append(str(img))
            # Strict mode must also avoid exponential Wasm growth on post-loop doublings.
            dag_src = w / "dag_only.sq"
            dag_src.write_text("""io run (n: U32): U32 =>
  let x = 1u32
  for _ in 0u32..n:
    x := self + 3
  let a0 = x
  let a1 = a0 + a0
  let a2 = a1 + a1
  let a3 = a2 + a2
  let a4 = a3 + a3
  let a5 = a4 + a4
  let a6 = a5 + a5
  let a7 = a6 + a6
  let a8 = a7 + a7
  let a9 = a8 + a8
  let a10 = a9 + a9
  let a11 = a10 + a10
  let a12 = a11 + a11
  let a13 = a12 + a12
  let a14 = a13 + a13
  let a15 = a14 + a14
  return a15
""")
            dag_norm = w / "dag_norm.wasm"
            dag_strict = w / "dag_strict.wasm"
            build(dag_src, dag_norm)
            build(dag_src, dag_strict, STRICT)
            self.assertLess(dag_strict.stat().st_size, 4096)
            self.assertLess(subprocess.check_output(["wasm2wat", dag_strict], text=True).count("i32.add"), 32)

            subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const [words, bits, mem64] = process.argv.slice(2).map(p => loadGuest(p));

// Blocker 1: independent stream reductions (scalar tails + SIMD lengths).
for (const xs of [
  Uint32Array.of(),
  Uint32Array.of(1),
  Uint32Array.of(1, 1, 1, 1),
  Uint32Array.of(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19),
]) {
  const exp = mem64.invoke("run_diff", xs) >>> 0;
  if (xs.length === 4) assert.equal(exp | 0, -77);
  for (const [k, m] of [["words", words], ["bits", bits]]) {
    assert.equal(m.invoke("run_diff", xs) >>> 0, exp, `diff_streams ${k} len=${xs.length}`);
  }
}

// Blocker 2: scan_len_vs_limit must return 777 when limit < text.length (including 16, 17, 32).
for (const lim of [0, 1, 15, 16, 17, 32, 64, 65]) {
  const pkt = Buffer.concat([Buffer.from([lim]), Buffer.alloc(64, 97)]);
  const exp = mem64.invoke("run_limit", pkt) >>> 0;
  if (lim > 0 && lim < 64) assert.equal(exp, 777);
  for (const [k, m] of [["words", words], ["bits", bits]]) {
    assert.equal(m.invoke("run_limit", pkt) >>> 0, exp, `scan_len_vs_limit ${k} lim=${lim}`);
  }
}

// Blocker 3: safe non-'a' inputs still run cleanly through scan_with_nonterm_helper.
for (const buf of [Buffer.alloc(0), Buffer.from("bbbbbbbbbbbbbbbbbbbb\\0"), Buffer.alloc(32, 98)]) {
  const exp = mem64.invoke("run_nonterm_safe", buf) >>> 0;
  for (const [k, m] of [["words", words], ["bits", bits]]) {
    assert.equal(m.invoke("run_nonterm_safe", buf) >>> 0, exp, `nonterm ${k}`);
  }
}

// Major 4: post-loop 15x doublings exact parity.
for (const n of [0, 1, 7, 1000]) {
  const exp = mem64.invoke("run_dag_affine", n) >>> 0;
  for (const [k, m] of [["words", words], ["bits", bits]]) {
    assert.equal(m.invoke("run_dag_affine", n) >>> 0, exp, `dag_affine ${k} n=${n}`);
  }
}
for (const len of [0, 1, 16, 35]) {
  const buf = Buffer.alloc(len, 97);
  const exp = mem64.invoke("run_dag_stream", buf) >>> 0;
  for (const [k, m] of [["words", words], ["bits", bits]]) {
    assert.equal(m.invoke("run_dag_stream", buf) >>> 0, exp, `dag_stream ${k} len=${len}`);
  }
}
""", RUN.with_name("instance.mjs").as_uri(), *images], check=True, timeout=90)

            # 2. Minor 6 + Round 2 Blocker/Major: live serve-project isolated incremental edits & reversions
            #    under --squid-three (dual-LUT second-table edit, isolated imported helper, isolated literal LUT
            #    1->0->1 reversion, and isolated affine loop constant), each matched byte-for-byte vs fresh builds.
            import sys
            sys.path.insert(0, str(ROOT / "scripts/integration"))
            from project_client import ProjectClient

            helper_path = w / "lut_helper.sq"
            main_path = w / "inc_main.sq"
            helper_v1 = """pub func cls_byte (i: U32): U8 =>
  if i == 97u32: return 1u8
  return 0u8
"""
            helper_v2 = """pub func cls_byte (i: U32): U8 =>
  if i == 98u32: return 1u8
  return 0u8
"""
            main_v1 = """import * as h from "./lut_helper.sq"
const tbl: #[U8] = #[h.cls_byte i | i <- 0..256u32]
const lit: #[U8] = #[1u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8]
const dup_a: #[U8] = #[1u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8]
const dup_b: #[U8] = #[1u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8, 0u8]

@[noinline]
func scan_imp (text: &[U8]): U32 =>
  let i = 0u32
  let t = tbl[..]
  while i < text.length:
    let idx = text[i].to_u32
    let c = if idx < t.length then t[idx] else 0u8
    if c == 1u8: i := self + 1
    else: break
  return i

@[noinline]
func scan_lit (text: &[U8]): U32 =>
  let i = 0u32
  let t = lit[..]
  while i < text.length:
    let idx = text[i].to_u32
    let c = if idx < t.length then t[idx] else 0u8
    if c == 1u8: i := self + 1
    else: break
  return i

@[noinline]
func scan_dual (text: &[U8]): U32 =>
  let i = 0u32
  let t = dup_a[..]
  let r = dup_b[..]
  while i < text.length:
    let idx = text[i].to_u32
    let x = if idx < t.length then t[idx] else 0u8
    let y = if idx < 16u32 then r[idx] else 0u8
    if x == 1u8 and y == 1u8: i := self + 1
    else: break
  return i

@[noinline]
func aff (n: U32): U32 =>
  let x = 1u32
  for _ in 0u32..n:
    x := self * 3 + 5
  return x

io run_imp (buf: #[U8]): U32 => scan_imp buf[..]
io run_lit (buf: #[U8]): U32 => scan_lit buf[..]
io run_dual (buf: #[U8]): U32 => scan_dual buf[..]
io run_aff (n: U32): U32 => aff n
"""
            main_lit0 = main_v1.replace("const lit: #[U8] = #[1u8,", "const lit: #[U8] = #[0u8,")
            main_dupb0 = main_v1.replace("const dup_b: #[U8] = #[1u8,", "const dup_b: #[U8] = #[0u8,")
            main_aff7 = main_v1.replace("self * 3 + 5", "self * 3 + 7")
            helper_path.write_text(helper_v1)
            main_path.write_text(main_v1)
            wrap = COMPILER

            def fresh_serve(h_src, m_src):
                helper_path.write_text(h_src)
                main_path.write_text(m_src)
                with ProjectClient(executable=str(wrap), entry=str(main_path),
                                   prelude=str(ROOT / "std/prelude.sq"), std_root=str(ROOT / "std"),
                                   frontend_workers=1) as fc:
                    res = fc.build(timeout_ms=30_000)
                    self.assertTrue(res.success, res.diagnostics)
                    return res.wasm

            fresh_base = fresh_serve(helper_v1, main_v1)
            fresh_imp = fresh_serve(helper_v2, main_v1)
            fresh_lit0 = fresh_serve(helper_v1, main_lit0)
            fresh_dupb0 = fresh_serve(helper_v1, main_dupb0)
            fresh_aff7 = fresh_serve(helper_v1, main_aff7)
            helper_path.write_text(helper_v1)
            main_path.write_text(main_v1)

            for workers in (1, 4):
                with ProjectClient(executable=str(wrap), entry=str(main_path),
                                   prelude=str(ROOT / "std/prelude.sq"), std_root=str(ROOT / "std"),
                                   frontend_workers=workers) as client:
                    r0 = client.build(timeout_ms=30_000)
                    self.assertTrue(r0.success, r0.diagnostics)
                    self.assertEqual(r0.wasm, fresh_base, f"initial mismatch w={workers}")
                    # Isolated dual-LUT second-table edit & reversion (Round 2 Blocker).
                    rd0 = client.build(sources={str(main_path): main_dupb0}, timeout_ms=30_000)
                    self.assertTrue(rd0.success, rd0.diagnostics)
                    self.assertEqual(rd0.wasm, fresh_dupb0, f"dual_b edit mismatch w={workers}")
                    rd1 = client.build(sources={str(main_path): main_v1}, timeout_ms=30_000)
                    self.assertTrue(rd1.success, rd1.diagnostics)
                    self.assertEqual(rd1.wasm, fresh_base, f"dual_b revert mismatch w={workers}")
                    # Isolated literal LUT 1->0->1 edit & reversion (Round 2 Major).
                    rl0 = client.build(sources={str(main_path): main_lit0}, timeout_ms=30_000)
                    self.assertTrue(rl0.success, rl0.diagnostics)
                    self.assertEqual(rl0.wasm, fresh_lit0, f"lit0 edit mismatch w={workers}")
                    rl1 = client.build(sources={str(main_path): main_v1}, timeout_ms=30_000)
                    self.assertTrue(rl1.success, rl1.diagnostics)
                    self.assertEqual(rl1.wasm, fresh_base, f"lit0 revert mismatch w={workers}")
                    # Isolated imported LUT helper edit & reversion.
                    ri0 = client.build(sources={str(helper_path): helper_v2}, timeout_ms=30_000)
                    self.assertTrue(ri0.success, ri0.diagnostics)
                    self.assertEqual(ri0.wasm, fresh_imp, f"helper edit mismatch w={workers}")
                    ri1 = client.build(sources={str(helper_path): helper_v1}, timeout_ms=30_000)
                    self.assertTrue(ri1.success, ri1.diagnostics)
                    self.assertEqual(ri1.wasm, fresh_base, f"helper revert mismatch w={workers}")
                    # Isolated affine loop constant edit & reversion.
                    ra0 = client.build(sources={str(main_path): main_aff7}, timeout_ms=30_000)
                    self.assertTrue(ra0.success, ra0.diagnostics)
                    self.assertEqual(ra0.wasm, fresh_aff7, f"aff7 edit mismatch w={workers}")
                    ra1 = client.build(sources={str(main_path): main_v1}, timeout_ms=30_000)
                    self.assertTrue(ra1.success, ra1.diagnostics)
                    self.assertEqual(ra1.wasm, fresh_base, f"aff7 revert mismatch w={workers}")
                    if workers == 1:
                        (w / "s_base.wasm").write_bytes(r0.wasm)
                        (w / "s_dupb0.wasm").write_bytes(rd0.wasm)
                        (w / "s_lit0.wasm").write_bytes(rl0.wasm)
                        (w / "s_imp.wasm").write_bytes(ri0.wasm)
                        (w / "s_aff7.wasm").write_bytes(ra0.wasm)

            subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const [base, dupb0, lit0, imp, aff7] = process.argv.slice(2).map(p => loadGuest(p));
const as = Buffer.alloc(48, 97);
const bs = Buffer.alloc(48, 98);
for (const n of [15, 16, 17, 32, 48, 49]) {
  const zs = Buffer.alloc(n, 0);
  assert.equal(base.invoke("run_dual", zs), n);
  assert.equal(dupb0.invoke("run_dual", zs), 0);
  assert.equal(base.invoke("run_lit", zs), n);
  assert.equal(lit0.invoke("run_lit", zs), 0);
}
assert.equal(base.invoke("run_imp", as), 48);
assert.equal(base.invoke("run_imp", bs), 0);
assert.equal(imp.invoke("run_imp", as), 0);
assert.equal(imp.invoke("run_imp", bs), 48);
assert.notEqual(base.invoke("run_aff", 10), aff7.invoke("run_aff", 10));
""", RUN.with_name("instance.mjs").as_uri(),
                str(w / "s_base.wasm"), str(w / "s_dupb0.wasm"), str(w / "s_lit0.wasm"),
                str(w / "s_imp.wasm"), str(w / "s_aff7.wasm")], check=True, timeout=60)

            # 3. Round 3 incremental LUT length and view-start transitions (both directions, w=1 and w=4):
            #    - dual LUT comprehension length 16 -> 17 -> 16 and 17 -> 16 -> 17
            #    - single LUT comprehension endpoint 256 -> 257 -> 256 and 257 -> 256 -> 257
            #    - LUT view start offset 0 -> 1 -> 0 and 1 -> 0 -> 1
            len_path = w / "inc_len.sq"
            def len_src(n_single: int, n_dual_b: int, view_start: int = 0) -> str:
                return f"""const big: #[U8] = #[if i == 97u32 then 1u8 else 0u8 | i <- 0..{n_single}u32]
const da: #[U8] = #[if i == 0u32 then 1u8 else 0u8 | i <- 0..16u32]
const db: #[U8] = #[if i == 0u32 then 1u8 else 0u8 | i <- 0..{n_dual_b}u32]

@[noinline]
func scan_big (text: &[U8]): U32 =>
  let i = 0u32
  let t = big[{view_start}u32..]
  while i < text.length:
    let idx = text[i].to_u32
    let c = if idx < t.length then t[idx] else 0u8
    if c == 1u8: i := self + 1
    else: break
  return i

@[noinline]
func scan_dl (text: &[U8]): U32 =>
  let i = 0u32
  let t = da[..]
  let r = db[..]
  while i < text.length:
    let idx = text[i].to_u32
    let x = if idx < t.length then t[idx] else 0u8
    let y = if idx < r.length then r[idx] else 0u8
    if x == 1u8 and y == 1u8: i := self + 1
    else: break
  return i

io run_big (buf: #[U8]): U32 => scan_big buf[..]
io run_dl (buf: #[U8]): U32 => scan_dl buf[..]
"""
            src_256_16 = len_src(256, 16, 0)
            src_257_16 = len_src(257, 16, 0)
            src_256_17 = len_src(256, 17, 0)
            src_view1 = len_src(256, 16, 1)
            def fresh_len(s_text: str) -> bytes:
                len_path.write_text(s_text)
                with ProjectClient(executable=str(wrap), entry=str(len_path),
                                   prelude=str(ROOT / "std/prelude.sq"), std_root=str(ROOT / "std"),
                                   frontend_workers=1) as fc:
                    res = fc.build(timeout_ms=30_000)
                    self.assertTrue(res.success, res.diagnostics)
                    return res.wasm

            fl_256_16 = fresh_len(src_256_16)
            fl_257_16 = fresh_len(src_257_16)
            fl_256_17 = fresh_len(src_256_17)
            fl_view1 = fresh_len(src_view1)
            if shutil.which("wasm2wat"):
                for fn_name, wasm_bytes, expect_simd in (
                    ("scan_big", fl_256_16, True),
                    ("scan_dl", fl_256_16, True),
                    ("scan_big", fl_257_16, False),
                    ("scan_dl", fl_256_17, False),
                    ("scan_big", fl_view1, False),
                ):
                    p_tmp = w / f"chk_{fn_name}_{int(expect_simd)}.wasm"
                    p_tmp.write_bytes(wasm_bytes)
                    wat_chk = subprocess.run(["wasm2wat", str(p_tmp)], capture_output=True, text=True, check=True).stdout
                    body_chk = loop_body(wat_chk, fn_name)
                    if expect_simd:
                        self.assertIn("v128.load", body_chk)
                        self.assertIn("i8x16.bitmask", body_chk)
                    else:
                        self.assertNotIn("v128.load", body_chk)
            for label, seq in (
                ("256->257->256", [(src_256_16, fl_256_16), (src_257_16, fl_257_16), (src_256_16, fl_256_16)]),
                ("257->256->257", [(src_257_16, fl_257_16), (src_256_16, fl_256_16), (src_257_16, fl_257_16)]),
                ("16->17->16", [(src_256_16, fl_256_16), (src_256_17, fl_256_17), (src_256_16, fl_256_16)]),
                ("17->16->17", [(src_256_17, fl_256_17), (src_256_16, fl_256_16), (src_256_17, fl_256_17)]),
                ("view0->1->0", [(src_256_16, fl_256_16), (src_view1, fl_view1), (src_256_16, fl_256_16)]),
                ("view1->0->1", [(src_view1, fl_view1), (src_256_16, fl_256_16), (src_view1, fl_view1)]),
            ):
                for workers in (1, 4):
                    len_path.write_text(seq[0][0])
                    with ProjectClient(executable=str(wrap), entry=str(len_path),
                                       prelude=str(ROOT / "std/prelude.sq"), std_root=str(ROOT / "std"),
                                       frontend_workers=workers) as lc:
                        r0 = lc.build(timeout_ms=30_000)
                        self.assertTrue(r0.success, r0.diagnostics)
                        self.assertEqual(r0.wasm, seq[0][1], f"{label} step0 w={workers}")
                        r1 = lc.build(sources={str(len_path): seq[1][0]}, timeout_ms=30_000)
                        self.assertTrue(r1.success, r1.diagnostics)
                        self.assertEqual(r1.wasm, seq[1][1], f"{label} step1 w={workers}")
                        r2 = lc.build(sources={str(len_path): seq[2][0]}, timeout_ms=30_000)
                        self.assertTrue(r2.success, r2.diagnostics)
                        self.assertEqual(r2.wasm, seq[2][1], f"{label} step2 w={workers}")

    def test_wave7_fastforward2_and_byte_sinks(self):
        with tempfile.TemporaryDirectory() as work:
            w = Path(work)
            src = w / "wave7.sq"
            src.write_text("""@[noinline]
func count_lines_ff (text: &[U8]): (U32, U32) =>
  let count: U32 = 0
  let start: U32 = 0
  let position: U32 = 0
  while position < text.length:
    let byte = text.get position |> Maybe.unwrap_or 0u8
    if byte < 0x80u8 and byte != 10u8 and byte != 13u8:
      position := self + 1
      continue
    if byte == 10u8:
      count := self + 1
      position := self + 1
      start := position
    else:
      position := self + 1
  return (count, text.length - start)

@[noinline]
func scan_string_ff (text: &[U8]) -> (start: U32) -> (quote: U8): U32 =>
  let p = start
  while p < text.length:
    let b = text[p]
    if b == quote: return p + 1
    if b == 92u8 or b == 10u8 or b == 13u8: return 0xffffffffu32
    p := self + 1
  return 0xffffffffu32

@[noinline]
func scan_block_comment_ff (text: &[U8]) -> (start: U32): (U32, Bool) =>
  let p = start
  let on_nl = false
  while p < text.length and p + 1 < text.length:
    let c = text[p]
    if c == 42u8 and text[p + 1] == 47u8:
      return (p + 2, on_nl)
    if c == 10u8 or c == 13u8:
      on_nl := true
    else if c == 64u8 or c >= 0x80u8:
      return (0xffffffffu32, on_nl)
    p := self + 1
  return (0xffffffffu32, on_nl)

@[noinline]
func skip_ws_nl_ff (text: &[U8]) -> (pos: U32): (U32, Bool) =>
  let start = pos
  let on_nl = false
  while start < text.length:
    let b = text[start]
    if b == 32u8: start := self + 1
    else if b == 10u8 or b == 13u8:
      on_nl := true
      start := self + 1
    else if b == 9u8: start := self + 1
    else: break
  return (start, on_nl)

@[noinline]
func last_line_bwd_ff (text: &[U8]) -> (start: U32) -> (end: U32): U32 =>
  let at = end
  while at > start:
    let prev = at - 1
    if prev < text.length:
      let b = text[prev]
      if b < 0x80u8:
        if b == 10u8 or b == 13u8: return at
        at := prev
        continue
    return at
  return start

@[noinline]
func scan_count_nl_ff (text: &[U8]): (U32, U32) =>
  let i = 0u32
  let nl = 0u32
  while i < text.length:
    let b = text[i]
    if b == 0u8: return (i, nl)
    if b == 10u8: nl := self + 1
    i := self + 1
  return (i, nl)

@[noinline]
func ascii_upper_map (text: &[U8]): #[U8] =>
  let out: #[U8] = #[]
  for i in 0u32..text.length:
    let b = text[i]
    let u = if b >= 97u8 and b <= 122u8 then b - 32u8 else b
    out := self.push u
  return out

@[noinline]
func strip_spaces_filter (text: &[U8]): #[U8] =>
  let out: #[U8] = #[]
  for i in 0u32..text.length:
    let b = text[i]
    if b != 32u8 and b != 9u8:
      out := self.push b
  return out

io run_cl (buf: #[U8]): U32 =>
  let (c, r) = count_lines_ff buf[..]
  return (c << 16) | r
io run_str (pkt: #[U8]): U32 =>
  if pkt.length < 1: return 0
  return scan_string_ff pkt[1..pkt.length] 0 pkt[0]
io run_blk (buf: #[U8]): U32 =>
  let (p, nl) = scan_block_comment_ff buf[..] 0
  return if nl then p ^ 0x80000000u32 else p
io run_ws (buf: #[U8]): U32 =>
  let (p, nl) = skip_ws_nl_ff buf[..] 0
  return if nl then p ^ 0x80000000u32 else p
io run_bwd (pkt: #[U8]): U32 =>
  if pkt.length < 2: return 0
  return last_line_bwd_ff pkt[2..pkt.length] pkt[0].to_u32 pkt[1].to_u32
io run_cnl (buf: #[U8]): U32 =>
  let (i, nl) = scan_count_nl_ff buf[..]
  return (i << 16) | nl
io run_map (buf: #[U8]): #[U8] => ascii_upper_map buf[..]
io run_flt (buf: #[U8]): #[U8] => strip_spaces_filter buf[..]
""")
            stock_wasm = w / "stock.wasm"
            three_wasm = w / "three.wasm"
            three_w4 = w / "three_w4.wasm"
            build(src, stock_wasm, "--memory64")
            build(src, three_wasm, "--frontend-workers", "1")
            build(src, three_w4, "--frontend-workers", "4")
            self.assertEqual(three_wasm.read_bytes(), three_w4.read_bytes(), "Wave 7 w1 != w4")
            if shutil.which("wasm2wat"):
                wat = subprocess.check_output(["wasm2wat", str(three_wasm)], text=True)
                self.assertIn("v128.load", loop_body(wat, "count_lines_ff"))
                self.assertIn("v128.load", loop_body(wat, "scan_string_ff"))
                self.assertGreaterEqual(loop_body(wat, "scan_block_comment_ff").count("v128.load"), 2)
                self.assertIn("v128.load", loop_body(wat, "skip_ws_nl_ff"))
                self.assertIn("i32.clz", loop_body(wat, "last_line_bwd_ff"))
                self.assertIn("v128.load", loop_body(wat, "last_line_bwd_ff"))
                self.assertIn("v128.load", loop_body(wat, "scan_count_nl_ff"))
                self.assertIn("v128.store", loop_body(wat, "ascii_upper_map"))
                self.assertIn("i8x16.swizzle", loop_body(wat, "strip_spaces_filter"))
            subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const st = loadGuest(process.argv[2]);
const th = loadGuest(process.argv[3]);
for (const n of [0, 1, 7, 15, 16, 17, 31, 32, 33, 48, 63, 64, 65, 97]) {
  const b1 = Buffer.alloc(n, 97);
  if (n > 20) b1[20] = 10;
  assert.equal(th.invoke("run_cl", b1), st.invoke("run_cl", b1), `cl ${n}`);
  const b2 = Buffer.alloc(n + 1, 97); b2[0] = 34;
  if (n > 25) b2[26] = 34;
  assert.equal(th.invoke("run_str", b2), st.invoke("run_str", b2), `str ${n}`);
  b2[0] = 39;
  assert.equal(th.invoke("run_str", b2), st.invoke("run_str", b2), `str2 ${n}`);
  const b3 = Buffer.alloc(n, 97);
  if (n > 18) b3[18] = 10;
  if (n > 35) { b3[34] = 42; b3[35] = 47; }
  assert.equal(th.invoke("run_blk", b3), st.invoke("run_blk", b3), `blk ${n}`);
  const b4 = Buffer.alloc(n, 32);
  if (n > 19) b4[19] = 10;
  if (n > 37) b4[37] = 65;
  assert.equal(th.invoke("run_ws", b4), st.invoke("run_ws", b4), `ws ${n}`);
  const b5 = Buffer.alloc(n + 2, 97); b5[0] = 0; b5[1] = n;
  if (n > 12) b5[14] = 10;
  assert.equal(th.invoke("run_bwd", b5), st.invoke("run_bwd", b5), `bwd ${n}`);
  if (n >= 5) { b5[0] = 3; assert.equal(th.invoke("run_bwd", b5), st.invoke("run_bwd", b5), `bwd2 ${n}`); }
  const b6 = Buffer.alloc(n, 97);
  for (let k = 3; k < n; k += 7) b6[k] = 10;
  if (n > 40) b6[40] = 0;
  assert.equal(th.invoke("run_cnl", b6), st.invoke("run_cnl", b6), `cnl ${n}`);
  const b7 = Buffer.from(Array.from({length: n}, (_, i) => (i % 2 === 0 ? 97 + (i % 26) : 32 + (i % 60))));
  assert.deepEqual([...th.invoke("run_map", b7, Uint8Array)], [...st.invoke("run_map", b7, Uint8Array)], `map ${n}`);
  assert.deepEqual([...th.invoke("run_flt", b7, Uint8Array)], [...st.invoke("run_flt", b7, Uint8Array)], `flt mixed ${n}`);
  assert.deepEqual([...th.invoke("run_flt", Buffer.alloc(n, 32), Uint8Array)], [...st.invoke("run_flt", Buffer.alloc(n, 32), Uint8Array)], `flt empty ${n}`);
  assert.deepEqual([...th.invoke("run_flt", Buffer.alloc(n, 65), Uint8Array)], [...st.invoke("run_flt", Buffer.alloc(n, 65), Uint8Array)], `flt all ${n}`);
}
for (let mask = 0; mask < 256; mask++) {
  const buf = Buffer.alloc(32, 65);
  for (let i = 0; i < 8; i++) {
    buf[i] = (mask & (1 << i)) ? (65 + i) : 32;
    buf[8 + i] = ((mask ^ 0x5a) & (1 << i)) ? (75 + i) : 9;
    buf[16 + i] = ((mask >> 1) & (1 << i)) ? (85 + i) : 32;
    buf[24 + i] = ((~mask) & (1 << i)) ? (97 + i) : 9;
  }
  assert.deepEqual([...th.invoke("run_flt", buf, Uint8Array)], [...st.invoke("run_flt", buf, Uint8Array)], `mask ${mask}`);
}
""", RUN.with_name("instance.mjs").as_uri(), str(stock_wasm), str(three_wasm)], check=True, timeout=60)

    def test_wave8_floats_and_flat_records(self):
        with tempfile.TemporaryDirectory() as work:
            w = Path(work)
            src = w / "wave8.sq"
            src.write_text("""data Vec2 = $Vec2 { x: F32, y: F32 }
data Vec4P = $Vec4P { x: F32, y: F32, z: F32, tag: U32 }
data Span = $Span { start: U32, len: U32 }

@[noinline]
func f32_scale_map (xs: &[F32]) -> (scale: F32) -> (bias: F32): #[F32] =>
  let out: #[F32] = #[]
  for i in 0u32..xs.length:
    out := self.push (xs[i] * scale + bias)
  return out

@[noinline]
func f32_filter_pos (xs: &[F32]) -> (hi: F32): #[F32] =>
  let out: #[F32] = #[]
  for x in xs:
    if x > 0.0f32:
      out := self.push (F32.min (F32.sqrt x) hi)
  return out

@[noinline]
func f32_latch_diff (a: &[F32]) -> (b: &[F32]): Bool =>
  let n = if a.length < b.length then a.length else b.length
  let changed = false
  for i in 0u32..n:
    if a[i] != b[i]:
      changed := true
  return changed

@[noinline]
func f32_all_finite (xs: &[F32]): Bool =>
  let ok = true
  for x in xs:
    ok := self and (x == x)
  return ok

@[noinline]
func vec2_dist_map (pts: &[Vec2]): #[F32] =>
  let out: #[F32] = #[]
  for p in pts:
    out := self.push (F32.sqrt (p.x * p.x + p.y * p.y))
  return out

@[noinline]
func vec4_demanded_count (pts: &[Vec4P]) -> (thresh: F32): U32 =>
  let count: U32 = 0
  for $Vec4P { x: _, y, z: _, tag } in pts:
    if y > thresh and (tag & 1u32) != 0u32:
      count := self + 1
  return count

@[noinline]
func span_filter_u32 (spans: &[Span]) -> (min_len: U32): #[U32] =>
  let out: #[U32] = #[]
  for s in spans:
    if s.len >= min_len:
      out := self.push s.start
  return out

@[noinline]
func f64_affine_map (xs: &[F64]) -> (s: F64) -> (b: F64): #[F64] =>
  let out: #[F64] = #[]
  for x in xs:
    out := self.push (x * s + b)
  return out

@[noinline]
func f64_count_gt (xs: &[F64]) -> (t: F64): U32 =>
  let c: U32 = 0
  for x in xs:
    if x > t:
      c := self + 1
  return c

@[noinline]
func f32_bits_out (xs: #[F32]): #[U32] =>
  let out: #[U32] = #[]
  for x in xs:
    out := self.push (F32.to_bits x)
  return out

@[noinline]
func f64_bits_out (xs: #[F64]): #[U64] =>
  let out: #[U64] = #[]
  for x in xs:
    out := self.push (F64.to_bits x)
  return out

io run_f32_map (pkt: #[U32]): #[U32] =>
  if pkt.length < 2: return #[]
  let xs: #[F32] = #[]
  for i in 2u32..pkt.length:
    xs := self.push (F32.from_bits pkt[i])
  return f32_bits_out (f32_scale_map xs[..] (F32.from_bits pkt[0]) (F32.from_bits pkt[1]))

io run_f32_flt (pkt: #[U32]): #[U32] =>
  if pkt.length < 1: return #[]
  let xs: #[F32] = #[]
  for i in 1u32..pkt.length:
    xs := self.push (F32.from_bits pkt[i])
  return f32_bits_out (f32_filter_pos xs[..] (F32.from_bits pkt[0]))

io run_f32_diff (pkt: #[U32]): U32 =>
  let half = pkt.length >> 1
  let a: #[F32] = #[]
  let b: #[F32] = #[]
  let i = 0u32
  while i < half and i < pkt.length:
    a := self.push (F32.from_bits pkt[i])
    if half + i < pkt.length:
      b := self.push (F32.from_bits pkt[half + i])
    i := self + 1
  return if f32_latch_diff a[..] b[..] then 1u32 else 0u32

io run_f32_fin (raw: #[U32]): U32 =>
  let xs: #[F32] = #[]
  for w in raw:
    xs := self.push (F32.from_bits w)
  return if f32_all_finite xs[..] then 1u32 else 0u32

io run_vec2 (raw: #[U32]): #[U32] =>
  let pts: #[Vec2] = #[]
  let i = 0u32
  while i < raw.length:
    if i + 1 < raw.length:
      pts := self.push ($Vec2 { x: F32.from_bits raw[i], y: F32.from_bits raw[i + 1] })
    i := self + 2
  return f32_bits_out (vec2_dist_map pts[..])

io run_vec4 (pkt: #[U32]): U32 =>
  if pkt.length < 1: return 0u32
  let pts: #[Vec4P] = #[]
  let k = 1u32
  while k < pkt.length:
    if k + 1 < pkt.length and k + 2 < pkt.length and k + 3 < pkt.length:
      pts := self.push ($Vec4P { x: F32.from_bits pkt[k], y: F32.from_bits pkt[k + 1], z: F32.from_bits pkt[k + 2], tag: pkt[k + 3] })
    k := self + 4
  return vec4_demanded_count pts[..] (F32.from_bits pkt[0])

io run_spans (pkt: #[U32]): #[U32] =>
  if pkt.length < 1: return #[]
  let spans: #[Span] = #[]
  let i = 1u32
  while i < pkt.length:
    if i + 1 < pkt.length:
      spans := self.push ($Span { start: pkt[i], len: pkt[i + 1] })
    i := self + 2
  return span_filter_u32 spans[..] pkt[0]

io run_f64_map (pkt: #[U64]): #[U64] =>
  if pkt.length < 2: return #[]
  let xs: #[F64] = #[]
  for i in 2u32..pkt.length:
    xs := self.push (F64.from_bits pkt[i])
  return f64_bits_out (f64_affine_map xs[..] (F64.from_bits pkt[0]) (F64.from_bits pkt[1]))

io run_f64_cnt (pkt: #[U64]): U32 =>
  if pkt.length < 1: return 0u32
  let xs: #[F64] = #[]
  for i in 1u32..pkt.length:
    xs := self.push (F64.from_bits pkt[i])
  return f64_count_gt xs[..] (F64.from_bits pkt[0])
""")
            stock_wasm = w / "stock.wasm"
            three_wasm = w / "three.wasm"
            three_w4 = w / "three_w4.wasm"
            build(src, stock_wasm, "--memory64")
            build(src, three_wasm, "--frontend-workers", "1")
            build(src, three_w4, "--frontend-workers", "4")
            self.assertEqual(three_wasm.read_bytes(), three_w4.read_bytes(), "Wave 8 w1 != w4")
            if shutil.which("wasm2wat"):
                wat = subprocess.check_output(["wasm2wat", str(three_wasm)], text=True)
                self.assertIn("f32x4.mul", loop_body(wat, "f32_scale_map"))
                self.assertIn("v128.store", loop_body(wat, "f32_scale_map"))
                self.assertIn("f32x4.sqrt", loop_body(wat, "f32_filter_pos"))
                self.assertIn("i32x4.bitmask", loop_body(wat, "f32_filter_pos"))
                self.assertIn("f32x4.ne", loop_body(wat, "f32_latch_diff"))
                self.assertIn("v128.any_true", loop_body(wat, "f32_latch_diff"))
                self.assertIn("i32x4.all_true", loop_body(wat, "f32_all_finite"))
                self.assertIn("i8x16.shuffle", loop_body(wat, "vec2_dist_map"))
                self.assertIn("v128.store", loop_body(wat, "vec2_dist_map"))
                v4 = loop_body(wat, "vec4_demanded_count")
                self.assertIn("f32x4.gt", v4)
                # Demanded-field elision: 4 f32.loads (for y) + 4 i32.loads (for tag), NOT 12 f32.loads!
                self.assertLessEqual(v4.count("f32.load"), 6)
                self.assertIn("i8x16.shuffle", loop_body(wat, "span_filter_u32"))
                self.assertIn("i32x4.bitmask", loop_body(wat, "span_filter_u32"))
                self.assertIn("f64x2.mul", loop_body(wat, "f64_affine_map"))
                self.assertIn("v128.store", loop_body(wat, "f64_affine_map"))
                self.assertIn("f64x2.gt", loop_body(wat, "f64_count_gt"))
                self.assertIn("i64x2.bitmask", loop_body(wat, "f64_count_gt"))
            subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const st = loadGuest(process.argv[2]);
const th = loadGuest(process.argv[3]);
const f32Bits = (v) => { const b = new ArrayBuffer(4); new DataView(b).setFloat32(0, v, true); return new DataView(b).getUint32(0, true); };
const f64Bits = (v) => { const b = new ArrayBuffer(8); new DataView(b).setFloat64(0, v, true); return new DataView(b).getBigUint64(0, true); };
const SPECIAL_F32 = [
  0x00000000, 0x80000000, 0x00000001, 0x80000001, 0x3f800000, 0xbf800000,
  0x40800000, 0x7f800000, 0xff800000, 0x7fc00000, 0x7fc12345, 0xffc0abcd,
  f32Bits(3.5), f32Bits(-0.25), f32Bits(1e20), f32Bits(0.0625),
];
const SPECIAL_F64 = [
  0x0000000000000000n, 0x8000000000000000n, 0x0000000000000001n,
  0x3ff0000000000000n, 0xbff0000000000000n, 0x4010000000000000n,
  0x7ff0000000000000n, 0xfff0000000000000n, 0x7ff8000000000000n, 0x7ff8123456789abcn,
  f64Bits(2.25), f64Bits(-0.5),
];
for (const n of [0, 1, 2, 3, 4, 5, 7, 8, 9, 15, 16, 17, 23]) {
  const xs = Array.from({length: n}, (_, i) => SPECIAL_F32[i % SPECIAL_F32.length]);
  for (const [s, b] of [[f32Bits(2.0), f32Bits(-0.0)], [f32Bits(0.0), f32Bits(-0.0)], [f32Bits(-1.0), f32Bits(0.0)]]) {
    const pkt = Uint32Array.from([s, b, ...xs]);
    const got = [...th.invoke("run_f32_map", pkt, Uint32Array)];
    const exp = [...st.invoke("run_f32_map", pkt, Uint32Array)];
    assert.deepEqual(got, exp, `f32_map n=${n}`);
    for (const w of got) {
      if ((w & 0x7f800000) === 0x7f800000 && (w & 0x007fffff) !== 0) {
        assert.equal(w, 0x7fc00000, `non-canonical f32 NaN 0x${w.toString(16)}`);
      }
    }
  }
  const fpkt = Uint32Array.from([f32Bits(10.0), ...xs]);
  assert.deepEqual([...th.invoke("run_f32_flt", fpkt, Uint32Array)], [...st.invoke("run_f32_flt", fpkt, Uint32Array)], `f32_flt ${n}`);
  const dpkt1 = Uint32Array.from([...xs, ...xs]);
  assert.equal(th.invoke("run_f32_diff", dpkt1), st.invoke("run_f32_diff", dpkt1), `f32_diff same ${n}`);
  const ys = xs.slice();
  if (n > 0) ys[n - 1] = f32Bits(42.0);
  const dpkt2 = Uint32Array.from([...xs, ...ys]);
  assert.equal(th.invoke("run_f32_diff", dpkt2), st.invoke("run_f32_diff", dpkt2), `f32_diff mut ${n}`);
  assert.equal(th.invoke("run_f32_fin", Uint32Array.from(xs)), st.invoke("run_f32_fin", Uint32Array.from(xs)), `f32_fin nan ${n}`);
  const fin = Uint32Array.from({length: n}, (_, i) => f32Bits(i * 0.5 - 3.0));
  assert.equal(th.invoke("run_f32_fin", fin), st.invoke("run_f32_fin", fin), `f32_fin ok ${n}`);
  const v2 = Uint32Array.from({length: n * 2}, (_, i) => SPECIAL_F32[(i * 3) % SPECIAL_F32.length]);
  assert.deepEqual([...th.invoke("run_vec2", v2, Uint32Array)], [...st.invoke("run_vec2", v2, Uint32Array)], `vec2 ${n}`);
  const v4 = Uint32Array.from([f32Bits(0.0), ...Array.from({length: n * 4}, (_, i) => (i % 4 === 3) ? (i & 3) : SPECIAL_F32[i % SPECIAL_F32.length])]);
  assert.equal(th.invoke("run_vec4", v4), st.invoke("run_vec4", v4), `vec4 ${n}`);
  const sp = Uint32Array.from([3, ...Array.from({length: n * 2}, (_, i) => (i % 2 === 0) ? (i * 10) : (i % 7))]);
  assert.deepEqual([...th.invoke("run_spans", sp, Uint32Array)], [...st.invoke("run_spans", sp, Uint32Array)], `spans ${n}`);
  const ds = Array.from({length: n}, (_, i) => SPECIAL_F64[i % SPECIAL_F64.length]);
  const dmpkt = BigUint64Array.from([f64Bits(0.5), f64Bits(-0.0), ...ds]);
  const dgot = [...th.invoke("run_f64_map", dmpkt, BigUint64Array)];
  const dexp = [...st.invoke("run_f64_map", dmpkt, BigUint64Array)];
  assert.deepEqual(dgot, dexp, `f64_map ${n}`);
  for (const w of dgot) {
    if ((w & 0x7ff0000000000000n) === 0x7ff0000000000000n && (w & 0x000fffffffffffffn) !== 0n) {
      assert.equal(w, 0x7ff8000000000000n, `non-canonical f64 NaN 0x${w.toString(16)}`);
    }
  }
  const dcpkt = BigUint64Array.from([f64Bits(0.0), ...ds]);
  assert.equal(th.invoke("run_f64_cnt", dcpkt), st.invoke("run_f64_cnt", dcpkt), `f64_cnt ${n}`);
}
// Verify -0.0 == +0.0 (not diff!)
assert.equal(th.invoke("run_f32_diff", Uint32Array.from([0x00000000, 0x80000000, 0x00000000, 0x80000000, 0x80000000, 0x00000000, 0x80000000, 0x00000000])), 0);
""", RUN.with_name("instance.mjs").as_uri(), str(stock_wasm), str(three_wasm)], check=True, timeout=60)

    def test_wave9_multistream_prefix_and_tags(self):
        with tempfile.TemporaryDirectory() as work:
            w = Path(work)
            src = w / "wave9.sq"
            src.write_text("""data Tok = $Eof | $Ident | $Num | $Plus | $Minus | $Star | $Slash | $Semi
data Stmt = $Empty | $Expr U32 | $Assign (U32, U32) | $Return U32

@[noinline]
func bytes_diff_idx (a: &[U8]) -> (b: &[U8]): U32 =>
  let i = 0u32
  while i < a.length and i < b.length:
    if a[i] != b[i]: break
    i := self + 1
  return i

@[noinline]
func bytes_xor_zip (a: &[U8]) -> (b: &[U8]): #[U8] =>
  let n = if a.length < b.length then a.length else b.length
  let out: #[U8] = #[]
  for i in 0u32..n:
    out := self.push (a[i] ^ b[i])
  return out

@[noinline]
func bytes_diff_latch (a: &[U8]) -> (b: &[U8]): Bool =>
  if a.length == 0: return false
  let n = if a.length < b.length then a.length else b.length
  let changed = false
  for i in 0u32..n:
    if a[i] != b[i]:
      changed := true
  return changed

@[noinline]
func unquoted_commas (text: &[U8]): (U32, Bool) =>
  let in_q = false
  let count = 0u32
  for b in text:
    if b == 34u8:
      in_q := not self
    else if not in_q and b == 44u8:
      count := self + 1
  return (count, in_q)

@[noinline]
func find_unquoted_semi (text: &[U8]): (U32, Bool) =>
  let in_q = false
  let i = 0u32
  while i < text.length:
    let b = text[i]
    if not in_q and b == 59u8: break
    if b == 34u8:
      in_q := not self
    i := self + 1
  return (i, in_q)

@[noinline]
func unquoted_comma_pos (text: &[U8]): #[U32] =>
  let in_q = false
  let out: #[U32] = #[]
  for i in 0u32..text.length:
    let b = text[i]
    if b == 34u8:
      in_q := not self
    if not in_q and b == 44u8:
      out := self.push i
  return out

@[noinline]
func count_token_ops (toks: &[Tok]): U32 =>
  let c = 0u32
  for t in toks:
    case t of
      $Plus => c := self + 1
      $Minus => c := self + 1
      $Star => c := self + 1
      $Slash => c := self + 1
      _ => ()
  return c

@[noinline]
func count_sum_tags (stmts: &[Stmt]): U32 =>
  let c = 0u32
  for s in stmts:
    case s of
      $Expr _ | $Return _ => c := self + 1
      _ => ()
  return c

io run_diff (pkt: #[U8]): U32 =>
  let half = pkt.length >> 1
  return bytes_diff_idx pkt[0..half] pkt[half..pkt.length]

io run_xor (pkt: #[U8]): #[U8] =>
  let half = pkt.length >> 1
  return bytes_xor_zip pkt[0..half] pkt[half..pkt.length]

io run_latch (pkt: #[U8]): U32 =>
  let half = pkt.length >> 1
  return if bytes_diff_latch pkt[0..half] pkt[half..pkt.length] then 1u32 else 0u32

io run_commas (buf: #[U8]): U32 =>
  let (c, q) = unquoted_commas buf[..]
  return (c << 1) | (if q then 1u32 else 0u32)

io run_semi (buf: #[U8]): U32 =>
  let (p, q) = find_unquoted_semi buf[..]
  return (p << 1) | (if q then 1u32 else 0u32)

io run_cpos (buf: #[U8]): #[U32] => unquoted_comma_pos buf[..]

io run_toks (raw: #[U8]): U32 =>
  let ts: #[Tok] = #[]
  for b in raw:
    let k = b & 7u8
    let tok = if k == 0u8 then $Eof
      else if k == 1u8 then $Ident
      else if k == 2u8 then $Num
      else if k == 3u8 then $Plus
      else if k == 4u8 then $Minus
      else if k == 5u8 then $Star
      else if k == 6u8 then $Slash
      else $Semi
    ts := self.push tok
  return count_token_ops ts[..]

io run_stmts (raw: #[U8]): U32 =>
  let ss: #[Stmt] = #[]
  for i in 0u32..raw.length:
    let k = raw[i] & 3u8
    let st = if k == 0u8 then $Empty
      else if k == 1u8 then $Expr i
      else if k == 2u8 then $Assign (i, i + 1)
      else $Return i
    ss := self.push st
  return count_sum_tags ss[..]
""")
            stock_wasm = w / "stock.wasm"
            three_wasm = w / "three.wasm"
            three_w4 = w / "three_w4.wasm"
            build(src, stock_wasm, "--memory64")
            build(src, three_wasm, "--frontend-workers", "1")
            build(src, three_w4, "--frontend-workers", "4")
            self.assertEqual(three_wasm.read_bytes(), three_w4.read_bytes(), "Wave 9 w1 != w4")
            if shutil.which("wasm2wat"):
                wat = subprocess.check_output(["wasm2wat", str(three_wasm)], text=True)
                self.assertGreaterEqual(loop_body(wat, "bytes_diff_idx").count("v128.load"), 2)
                self.assertIn("i8x16.ne", loop_body(wat, "bytes_diff_idx"))
                self.assertGreaterEqual(loop_body(wat, "bytes_xor_zip").count("v128.load"), 2)
                self.assertIn("v128.xor", loop_body(wat, "bytes_xor_zip"))
                self.assertIn("v128.store", loop_body(wat, "bytes_xor_zip"))
                self.assertGreaterEqual(loop_body(wat, "bytes_diff_latch").count("v128.load"), 2)
                self.assertIn("i8x16.shuffle", loop_body(wat, "unquoted_commas"))
                self.assertIn("v128.xor", loop_body(wat, "unquoted_commas"))
                self.assertIn("i8x16.shuffle", loop_body(wat, "find_unquoted_semi"))
                self.assertIn("i8x16.shuffle", loop_body(wat, "unquoted_comma_pos"))
                self.assertIn("v128.load", loop_body(wat, "count_token_ops"))
                self.assertIn("i32x4.eq", loop_body(wat, "count_sum_tags"))
                strict_ks = w / "strict_ks.sq"
                strict_ks.write_text("""
io unquoted_commas (s: #[U8]): U32 =>
  let in_q = false
  let count = 0u32
  for i in 0u32..s.length:
    let b = s[i]
    if b == 34u8: in_q := not self
    else if (not in_q) and b == 44u8: count := self + 1
  return count
""")
                strict_wasm = w / "strict_ks.wasm"
                build(strict_ks, strict_wasm, STRICT)
                strict_wat = subprocess.check_output(["wasm2wat", str(strict_wasm)], text=True)
                self.assertIn("i8x16.shuffle", loop_body(strict_wat, "unquoted_commas"))
                self.assertIn("v128.xor", loop_body(strict_wat, "unquoted_commas"))
            subprocess.run(["node", "--input-type=module", "-e", r"""
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const st = loadGuest(process.argv[2]);
const th = loadGuest(process.argv[3]);
for (const n of [0, 1, 2, 7, 15, 16, 17, 31, 32, 33, 47, 48, 49, 64, 73]) {
  const a = Buffer.from(Array.from({length: n}, (_, i) => (i * 17 + 3) & 255));
  const b = Buffer.from(a);
  const same = Buffer.concat([a, b]);
  assert.equal(th.invoke("run_diff", same), st.invoke("run_diff", same), `diff same ${n}`);
  assert.deepEqual([...th.invoke("run_xor", same, Uint8Array)], [...st.invoke("run_xor", same, Uint8Array)], `xor same ${n}`);
  assert.equal(th.invoke("run_latch", same), st.invoke("run_latch", same), `latch same ${n}`);
  for (const pos of [0, 1, 15, 16, n - 1]) {
    if (pos >= 0 && pos < n) {
      const b2 = Buffer.from(a); b2[pos] ^= 0x55;
      const pkt = Buffer.concat([a, b2]);
      assert.equal(th.invoke("run_diff", pkt), st.invoke("run_diff", pkt), `diff ${n}@${pos}`);
      assert.deepEqual([...th.invoke("run_xor", pkt, Uint8Array)], [...st.invoke("run_xor", pkt, Uint8Array)], `xor ${n}@${pos}`);
      assert.equal(th.invoke("run_latch", pkt), st.invoke("run_latch", pkt), `latch ${n}@${pos}`);
    }
  }
  const csv = Buffer.from(Array.from({length: n}, (_, i) => {
    if (i === 0 || i === 15 || i === 16 || i === 31 || i === 32) return 34;
    if (i % 5 === 2) return 44;
    if (i % 13 === 11) return 34;
    if (i === Math.floor(n * 0.7)) return 59;
    return 97 + (i % 26);
  }));
  assert.equal(th.invoke("run_commas", csv), st.invoke("run_commas", csv), `commas ${n}`);
  assert.equal(th.invoke("run_semi", csv), st.invoke("run_semi", csv), `semi ${n}`);
  assert.deepEqual([...th.invoke("run_cpos", csv, Uint32Array)], [...st.invoke("run_cpos", csv, Uint32Array)], `cpos ${n}`);
  assert.equal(th.invoke("run_toks", a), st.invoke("run_toks", a), `toks ${n}`);
  assert.equal(th.invoke("run_stmts", a), st.invoke("run_stmts", a), `stmts ${n}`);
}
// Stress tricky quote parity patterns: consecutive "", quote at lane 15 before semicolon at lane 16, etc.
for (const s of [
  "", ",", ";", "\"", "\",;\"", "\"\"a,b;c", "a".repeat(15) + "\";" + "b".repeat(20) + "\";x",
  "a".repeat(15) + "\",;" + "b".repeat(14) + "\",;z",
  "\"".repeat(33) + ",;" + "\"".repeat(17) + ",;",
]) {
  const buf = Buffer.from(s);
  assert.equal(th.invoke("run_commas", buf), st.invoke("run_commas", buf), `s commas ${s.length}`);
  assert.equal(th.invoke("run_semi", buf), st.invoke("run_semi", buf), `s semi ${s.length}`);
  assert.deepEqual([...th.invoke("run_cpos", buf, Uint32Array)], [...st.invoke("run_cpos", buf, Uint32Array)], `s cpos ${s.length}`);
}
""", RUN.with_name("instance.mjs").as_uri(), str(stock_wasm), str(three_wasm)], check=True, timeout=60)

    def test_wave10_stream_fusion(self):
        with tempfile.TemporaryDirectory() as work:
            w = Path(work)
            src = w / "wave10.sq"
            src.write_text("""data Vec2F = $Vec2F { x: F32, y: F32 }

@[noinline]
func fused_sum_u32 (xs: &[U32]): U32 =>
  let a = #[x * 3u32 + 1u32 | x <- xs, (x & 1u32) == 0u32]
  let s = 0u32
  for y in a:
    s := self + y
  return s

@[noinline]
func fused_f32_pipeline (xs: &[F32]): #[F32] =>
  let a = #[x * 2.0f32 + 1.0f32 | x <- xs]
  let b = #[y | y <- a, y > 0.0f32]
  let c = #[z * z | z <- b]
  return c

@[noinline]
func fused_u8_pipeline (xs: &[U8]): #[U8] =>
  let a = #[x ^ 32u8 | x <- xs]
  let b = #[y | y <- a, y >= 65u8 and y <= 90u8]
  let c = #[z + 32u8 | z <- b]
  return c

@[noinline]
func fused_explicit_xor (xs: &[U32]): U32 =>
  let a: #[U32] = #[]
  for x in xs:
    if x > 10u32:
      a := self.push (x + 5u32)
  let acc = 0u32
  for y in a:
    acc := self ^ y
  return acc

@[noinline]
func fused_len_uncond (xs: &[F32]): U32 =>
  return #[x * 2.0f32 + 1.0f32 | x <- xs].length

@[noinline]
func fused_len_filtered (xs: &[F32]): U32 =>
  return #[x * 2.0f32 | x <- xs, x > 0.0f32].length

@[noinline]
func fused_vec2_count (vs: &[Vec2F]): U32 =>
  let ds = #[v.x * v.x + v.y * v.y | v <- vs]
  let hits = #[d | d <- ds, d > 1.0f32]
  return hits.length

@[noinline]
func trap_div_len (xs: &[U32]): U32 =>
  return #[100u32 / x | x <- xs].length

io run_sum (xs: #[U32]): U32 => fused_sum_u32 &xs[..]
io run_f32 (bits: #[U32]): #[U32] =>
  let fs = #[F32.from_bits b | b <- bits]
  let out = fused_f32_pipeline &fs[..]
  return #[F32.to_bits v | v <- out]
io run_u8 (xs: #[U8]): #[U8] => fused_u8_pipeline &xs[..]
io run_xor (xs: #[U32]): U32 => fused_explicit_xor &xs[..]
io run_len_u (bits: #[U32]): U32 =>
  let fs = #[F32.from_bits b | b <- bits]
  return fused_len_uncond &fs[..]
io run_len_f (bits: #[U32]): U32 =>
  let fs = #[F32.from_bits b | b <- bits]
  return fused_len_filtered &fs[..]
io run_vec2 (bits: #[U32]): U32 =>
  let n = bits.length >> 1u32
  let vs: #[Vec2F] = #[]
  for i in 0u32..n:
    let k = i * 2u32
    if k + 1u32 < bits.length:
      vs := self.push ($Vec2F { x: F32.from_bits bits[k], y: F32.from_bits bits[k + 1u32] })
  return fused_vec2_count &vs[..]
io run_trap (xs: #[U32]): U32 => trap_div_len &xs[..]
io oom_fused (xs: #[U32]): U32 =>
  let a = #[x * 3u32 + 1u32 | x <- xs]
  let s = 0u32
  for y in a:
    s := self + y
  return s
io oom_filtered (xs: #[U32]): U32 =>
  let a = #[x * 3u32 + 1u32 | x <- xs, x > 0u32]
  let s = 0u32
  for y in a:
    s := self + y
  return s
""")
            stock_wasm = w / "stock.wasm"
            three_wasm = w / "three.wasm"
            three_w4 = w / "three_w4.wasm"
            oom_three = w / "oom_three.wasm"
            build(src, stock_wasm, "--memory64", "--frontend-workers", "1")
            rep = build(src, three_wasm, "--frontend-workers", "1").stderr
            build(src, three_w4, "--frontend-workers", "4")
            self.assertEqual(three_wasm.read_bytes(), three_w4.read_bytes())
            build(src, oom_three, "--heap-mb", "1", "--transport-mb", "16", "--frontend-workers", "1")
            self.assertGreaterEqual(rep.count("fused="), 9, rep)
            if shutil.which("wasm2wat"):
                wat = subprocess.check_output(["wasm2wat", str(three_wasm)], text=True)
                self.assertIn("i32x4.mul", named_body(wat, "fused_sum_u32"))
                self.assertIn("i32x4.add", named_body(wat, "fused_sum_u32"))
                self.assertIn("f32x4.mul", named_body(wat, "fused_f32_pipeline"))
                self.assertIn("f32x4.gt", named_body(wat, "fused_f32_pipeline"))
                self.assertIn("v128.store", named_body(wat, "fused_f32_pipeline"))
                self.assertIn("i8x16.swizzle", named_body(wat, "fused_u8_pipeline"))
                self.assertIn("v128.xor", named_body(wat, "fused_u8_pipeline"))
                self.assertIn("v128.xor", named_body(wat, "fused_explicit_xor"))
                self.assertIn("f32x4.gt", named_body(wat, "fused_len_filtered"))
                self.assertIn("i8x16.shuffle", named_body(wat, "fused_vec2_count"))
                # Div-by-zero producer must NOT fuse.
                self.assertNotIn("i32x4", named_body(wat, "trap_div_len"))
            subprocess.run(["node", "--input-type=module", "-e", r"""
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const st = loadGuest(process.argv[2]);
const th = loadGuest(process.argv[3]);
const f2b = (x) => { const f = new Float32Array([x]); return new Uint32Array(f.buffer)[0]; };
for (const n of [0, 1, 2, 3, 4, 5, 7, 8, 15, 16, 17, 31, 32, 33, 64, 73]) {
  const u32s = Uint32Array.from({length: n}, (_, i) => (i * 2654435761 + 7) >>> 0);
  assert.equal(th.invoke("run_sum", u32s), st.invoke("run_sum", u32s), `sum ${n}`);
  assert.equal(th.invoke("run_xor", u32s), st.invoke("run_xor", u32s), `xor ${n}`);
  const bytes = Buffer.from(Array.from({length: n}, (_, i) => (i * 19 + 41) & 255));
  assert.deepEqual([...th.invoke("run_u8", bytes, Uint8Array)], [...st.invoke("run_u8", bytes, Uint8Array)], `u8 ${n}`);
  const fbits = Uint32Array.from({length: n}, (_, i) => {
    if (i === 2) return 0x7fc00000;
    if (i === 5) return 0x7fc12345;
    if (i === 7) return 0x80000000;
    if (i === 9) return 0x00000001;
    return f2b((i - 6) * 0.25);
  });
  assert.deepEqual([...th.invoke("run_f32", fbits, Uint32Array)], [...st.invoke("run_f32", fbits, Uint32Array)], `f32 ${n}`);
  assert.equal(th.invoke("run_len_u", fbits), st.invoke("run_len_u", fbits), `len_u ${n}`);
  assert.equal(th.invoke("run_len_f", fbits), st.invoke("run_len_f", fbits), `len_f ${n}`);
  const vbits = Uint32Array.from({length: n * 2}, (_, i) => f2b(((i % 9) - 4) * 0.3));
  assert.equal(th.invoke("run_vec2", vbits), st.invoke("run_vec2", vbits), `vec2 ${n}`);
}
// Div-by-zero trap must be preserved identically.
assert.equal(th.invoke("run_trap", Uint32Array.of(1, 2, 4)), 3);
assert.throws(() => th.invoke("run_trap", Uint32Array.of(1, 0, 4)), WebAssembly.RuntimeError);
// OOM-faithfulness under --heap-mb 1 on fresh instances:
// 1. Small input fits inside the fast fused path.
const small = Uint32Array.from({length: 8192}, (_, i) => i + 1);
assert.equal(loadGuest(process.argv[4]).invoke("oom_fused", small), st.invoke("oom_fused", small), "oom small");
assert.equal(loadGuest(process.argv[4]).invoke("oom_filtered", small), st.invoke("oom_filtered", small), "oom_flt small");
// 2. Exact 1 MiB unconditional boundary (262144 fits via fallback; 262145 traps!).
const exact_u = Uint32Array.from({length: 262144}, (_, i) => i + 1);
assert.equal(loadGuest(process.argv[4]).invoke("oom_fused", exact_u), st.invoke("oom_fused", exact_u), "oom exact_u");
const over_u = Uint32Array.from({length: 262145}, (_, i) => i + 1);
assert.throws(() => loadGuest(process.argv[4]).invoke("oom_fused", over_u), WebAssembly.RuntimeError, "three over_u");
// 3. Exact 512 KiB filtered doubling boundary (131072 fits via fallback; 131073 traps!).
const exact_f = Uint32Array.from({length: 131072}, (_, i) => i + 1);
assert.equal(loadGuest(process.argv[4]).invoke("oom_filtered", exact_f), st.invoke("oom_filtered", exact_f), "oom exact_f");
const over_f = Uint32Array.from({length: 131073}, (_, i) => i + 1);
assert.throws(() => loadGuest(process.argv[4]).invoke("oom_filtered", over_f), WebAssembly.RuntimeError, "three over_f");
""", RUN.with_name("instance.mjs").as_uri(), str(stock_wasm), str(three_wasm), str(oom_three)], check=True, timeout=60)

    def test_waves7_10_audit_regressions(self):
        with tempfile.TemporaryDirectory() as work:
            w = Path(work)
            src = w / "audit_reg.sq"
            src.write_text("""data Tok = $Eof | $Ident | $Num | $Plus | $Minus | $Star | $Slash | $Semi
data WrapI8 = $WrapI8 I8

@[noinline]
func flt_nonzero (text: &[U8]): #[U8] =>
  let out: #[U8] = #[]
  for b in text:
    if b != 32u8:
      out := self.push b
  return out

@[noinline]
func bwd_stop_at_len (text: &[U8]) -> (end: U32): U32 =>
  let at = end
  while at > 0u32:
    let prev = at - 1
    if prev < text.length:
      let b = text[prev]
      if at == text.length and b == 97u8: return at
      if b == 10u8: return at
      at := prev
      continue
    return at
  return 0u32

io ff_and_latch (init_ok: Bool): U32 =>
  let buf: #[U8] = #[97u8 | _ <- 0u32..32u32]
  let i = 0u32
  let ok = init_ok
  while i < buf.length:
    let b = buf[i]
    if b == 0u8: return (i << 1) | (if ok then 1u32 else 0u32)
    if b == 10u8: ok := false
    i := self + 1
  return (i << 1) | (if ok then 1u32 else 0u32)

@[noinline]
func map_lag1_from1 (text: &[U8]): #[U8] =>
  let out: #[U8] = #[]
  for i in 1u32..text.length:
    out := self.push (text[i] ^ text[i - 1])
  return out

@[noinline]
func map_u8_cond_const (text: &[U8]): #[U8] =>
  let out: #[U8] = #[]
  for i in 0u32..text.length:
    if i < text.length:
      out := self.push (text[i] ^ 1u8)
  return out

@[noinline]
func cond_u32_always (n: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0u32..n:
    if i < n:
      out := self.push (i + 1u32)
  return out

@[noinline]
func big_u32_cap (n: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0u32..n:
    out := self.push i
  return out

@[noinline]
func seeded_popcnt_f32 (n: U32): #[F32] =>
  let out: #[F32] = #[1.0f32]
  for i in 0u32..n:
    if (i & 0u32) == 0u32:
      out := self.push (U32.to_f32 i)
  return out

@[noinline]
func tok_prev_pair (toks: &[Tok]): U32 =>
  let prev = $Eof
  let c = 0u32
  for t in toks:
    let p_plus = case prev of
      $Plus => true
      _ => false
    let t_minus = case t of
      $Minus => true
      _ => false
    if p_plus and t_minus:
      c := self + 1
    prev := t
  return c

@[noinline]
func tok_prev_direct_exit (toks: &[Tok]): (U32, U32) =>
  let prev = $Eof
  let i = 0u32
  while i < toks.length:
    let t = toks[i]
    let is_semi = case t of
      $Semi => true
      _ => false
    if is_semi: break
    prev := t
    i := self + 1
  let pcode = case prev of
    $Eof => 10u32
    $Ident => 20u32
    $Num => 30u32
    $Plus => 40u32
    $Minus => 50u32
    $Star => 60u32
    $Slash => 70u32
    $Semi => 80u32
  return (i, pcode)

@[noinline]
func wrapi8_prev_pair (xs: &[WrapI8]): U32 =>
  let prev = $WrapI8 0i8
  let c = 0u32
  for x in xs:
    let $WrapI8 pv = prev
    let $WrapI8 xv = x
    if pv == -1i8 and xv == 2i8:
      c := self + 1
    prev := x
  return c

@[noinline]
func or_latch_chain (text: &[U8]): Bool =>
  let f = false
  for b in text:
    if b == 1u8: f := true
    else if b == 2u8: f := true
    else if b == 3u8: f := true
  return f

@[noinline]
func wrong_stream0_sum (tiny: &[U32]) -> (huge: &[U32]): U32 =>
  let n = tiny.length
  let a = #[x * 2u32 + 1u32 | x <- huge]
  let s = n
  for y in a:
    s := self + y
  return s

@[noinline]
func inline_after_tiny (tiny: &[U32]) -> (huge: &[U32]): U32 =>
  let n = tiny.length
  return n + #[x * 2u32 | x <- huge].length

func helper_loop (x: U32): U32 =>
  let t = 0u32
  for j in 0u32..x:
    t := self + j
  return t

@[noinline]
func nested_loop_len_x (xs: &[U32]): U32 =>
  let a: #[U32] = #[]
  for x in xs:
    let t = 0u32
    for j in 0u32..x:
      t := self + j
    a := self.push t
  return a.length

@[noinline]
func helper_comp_len (xs: &[U32]): U32 =>
  return #[helper_loop x | x <- xs].length

@[noinline]
func nested_loop_len_diverge (xs: &[U32]) -> (n: U32): U32 =>
  let a: #[U32] = #[]
  for x in xs:
    let t = 0u32
    let k = n
    while k > 0u32:
      t := self + x
      if k == 999u32: k := self else: k := self - 1u32
    a := self.push t
  return a.length

@[noinline]
func filtered_nested_loop_len (xs: &[U32]) -> (n: U32): U32 =>
  let a: #[U32] = #[]
  for x in xs:
    let t = 0u32
    for j in 0u32..n:
      t := self + x
    if t > 5u32:
      a := self.push t
  return a.length

io run_flt (buf: #[U8]): #[U8] => flt_nonzero buf[..]
io run_bwd_len (buf: #[U8]): U32 => bwd_stop_at_len buf[..] buf.length
io run_from1 (buf: #[U8]): U32 => (map_lag1_from1 buf[..]).length
io run_cond_u8 (buf: #[U8]): U32 => (map_u8_cond_const buf[..]).length
io run_cond_u32 (n: U32): U32 => (cond_u32_always n).length
io run_big_u32 (n: U32): U32 => (big_u32_cap n).length
io run_seeded_f32 (n: U32): U32 =>
  let pad: #[U32] = #[]
  for j in 0u32..5u32:
    if j < 5u32:
      pad := self.push j
  return pad.length + (seeded_popcnt_f32 n).length
io run_tok_pair (raw: #[U8]): U32 =>
  let ts: #[Tok] = #[]
  for b in raw:
    let k = b & 7u8
    ts := self.push (if k == 0 then $Eof else if k == 1 then $Ident else if k == 2 then $Num else if k == 3 then $Plus else if k == 4 then $Minus else if k == 5 then $Star else if k == 6 then $Slash else $Semi)
  return tok_prev_pair &ts[..]
io run_tok_exit (raw: #[U8]): U32 =>
  let ts: #[Tok] = #[]
  for b in raw:
    let k = b & 7u8
    ts := self.push (if k == 0 then $Eof else if k == 1 then $Ident else if k == 2 then $Num else if k == 3 then $Plus else if k == 4 then $Minus else if k == 5 then $Star else if k == 6 then $Slash else $Semi)
  let (i, p) = tok_prev_direct_exit &ts[..]
  return (i << 8) | p
io run_wrapi8 (raw: #[U8]): U32 =>
  let xs: #[WrapI8] = #[]
  for b in raw:
    xs := self.push ($WrapI8 (U8.to_i8 b))
  return wrapi8_prev_pair &xs[..]
io run_or_chain (buf: #[U8]): U32 => if or_latch_chain buf[..] then 1u32 else 0u32
io run_wrong_stream0 (xs: #[U32]): U32 =>
  let tiny: #[U32] = #[1u32]
  return wrong_stream0_sum &tiny[..] &xs[..]
io run_inline_tiny (xs: #[U32]): U32 =>
  let tiny: #[U32] = #[1u32]
  return inline_after_tiny &tiny[..] &xs[..]
io run_nested_x (xs: #[U32]): U32 => nested_loop_len_x &xs[..]
io run_helper_comp (xs: #[U32]): U32 => helper_comp_len &xs[..]
io run_diverge_empty (n: U32): U32 =>
  let empty: #[U32] = #[]
  return nested_loop_len_diverge &empty[..] n
io run_flt_nested (xs: #[U32]): U32 => filtered_nested_loop_len &xs[..] 3u32
""")
            st_w = w / "stock.wasm"
            th_w = w / "three.wasm"
            th_w4 = w / "three_w4.wasm"
            build(src, st_w, "--memory64", "--heap-mb", "4", "--transport-mb", "16", "--frontend-workers", "1")
            build(src, th_w, "--heap-mb", "1", "--transport-mb", "16", "--frontend-workers", "1")
            build(src, th_w4, "--heap-mb", "1", "--transport-mb", "16", "--frontend-workers", "4")
            self.assertEqual(th_w.read_bytes(), th_w4.read_bytes())
            if shutil.which("wasm2wat"):
                wat = subprocess.check_output(["wasm2wat", str(th_w)], text=True)
                # Wave 9 Blocker 1: history restore on 1-byte enum/newtype must emit load8_u/load8_s, never 4-byte i32.load.
                self.assertIn("i32.load8_u", named_body(wat, "tok_prev_pair"))
                self.assertNotIn("i32.load\n", named_body(wat, "tok_prev_pair"))
                self.assertIn("i32.load8_s", named_body(wat, "wrapi8_prev_pair"))
                # Wave 9 Minor 2: OR-latch chain vectorizes.
                self.assertIn("v128.load", named_body(wat, "or_latch_chain"))
                # Wave 8 Major 1: 4-lane pre-reserve uses capacity_mask >> 2 (268435455), not max_elements >> 2 (67108864).
                self.assertIn("268435455", named_body(wat, "big_u32_cap"))
                self.assertNotIn("67108864", named_body(wat, "big_u32_cap"))
            subprocess.run(["node", "--input-type=module", "-e", r"""
import assert from "node:assert/strict";
import fs from "node:fs";
const { loadGuest } = await import(process.argv[1]);
const st = loadGuest(process.argv[2]);
const th = loadGuest(process.argv[3]);
// W7 Blocker 1: nibble 0b1011 across all 4 nibble positions + exact "ab cdefghijklmno" repro.
assert.deepEqual([...th.invoke("run_flt", Buffer.from("ab cdefghijklmno"), Uint8Array)],
                 [...st.invoke("run_flt", Buffer.from("ab cdefghijklmno"), Uint8Array)], "ab c");
for (const mask of [0x000b, 0x00b0, 0x0b00, 0xb000, 0xbbbb, 0x000f, 0xffff, 0x0000, 0xa5b7, 0x1b3b]) {
  const buf = Buffer.alloc(16);
  for (let i = 0; i < 16; i++) buf[i] = (mask & (1 << i)) ? (65 + i) : 32;
  assert.deepEqual([...th.invoke("run_flt", buf, Uint8Array)], [...st.invoke("run_flt", buf, Uint8Array)], `m=${mask}`);
}
// W7 Blocker 2: backward scan with at == text.length.
for (const n of [16, 17, 31, 32, 33]) {
  const buf = Buffer.alloc(n, 97);
  assert.equal(th.invoke("run_bwd_len", buf), st.invoke("run_bwd_len", buf), `bwd_len ${n}`);
}
// W7 Blocker 3: unnormalized ABI 8 Bool(2) in FF2 AND-latch.
const stRaw = new WebAssembly.Instance(new WebAssembly.Module(fs.readFileSync(process.argv[2]))).exports;
const thRaw = new WebAssembly.Instance(new WebAssembly.Module(fs.readFileSync(process.argv[3]))).exports;
assert.equal(thRaw.ff_and_latch(2), stRaw.ff_and_latch(2), "abi8 bool=2");
// W7 Major 4: exact-push lag-1 from 1 pre-reserves before prologue; cond_const does not.
assert.equal(loadGuest(process.argv[3]).invoke("run_from1", Buffer.alloc(600000, 65)), 599999, "from1 600k");
assert.throws(() => loadGuest(process.argv[3]).invoke("run_cond_u8", Buffer.alloc(524289, 65)), WebAssembly.RuntimeError);
// W8 Major 2 & Minor 3: always-true if-sink traps at 131073; seeded popcnt matches 16B heap_top.
assert.throws(() => loadGuest(process.argv[3]).invoke("run_cond_u32", 131073), WebAssembly.RuntimeError);
assert.throws(() => loadGuest(process.argv[3]).invoke("run_seeded_f32", 131071), WebAssembly.RuntimeError);
// W9 Blocker 1: 1-byte enum & I8 newtype history restore (both epilogue and direct_exit).
const altTok = Buffer.from(Array.from({length: 18}, (_, i) => (i % 2 === 0 ? 3 : 4)));
assert.equal(th.invoke("run_tok_pair", altTok), st.invoke("run_tok_pair", altTok), "tok_pair");
const exTok = Buffer.alloc(18, 1); exTok[15] = 3; exTok[16] = 7;
assert.equal(th.invoke("run_tok_exit", exTok), st.invoke("run_tok_exit", exTok), "tok_exit");
const altI8 = Buffer.from(Array.from({length: 18}, (_, i) => (i % 2 === 0 ? 0xff : 2)));
assert.equal(th.invoke("run_wrapi8", altI8), st.invoke("run_wrapi8", altI8), "wrapi8");
assert.equal(th.invoke("run_or_chain", Buffer.alloc(32, 97)), 0);
const orHit = Buffer.alloc(32, 97); orHit[21] = 2;
assert.equal(th.invoke("run_or_chain", orHit), 1);
// W10 Blocker 1: tiny.length before huge must still enforce huge's OOM guard under --heap-mb 1.
const huge = Uint32Array.from({length: 300000}, (_, i) => i + 1);
assert.throws(() => loadGuest(process.argv[3]).invoke("run_wrong_stream0", huge), WebAssembly.RuntimeError);
assert.throws(() => loadGuest(process.argv[3]).invoke("run_inline_tiny", huge), WebAssembly.RuntimeError);
// W10 Blocker 2: nested loops inside virtual `.length` never ICE, diverge on empty, or miscompile.
const xs5 = Uint32Array.of(3, 1, 2, 3, 4);
assert.equal(th.invoke("run_nested_x", xs5), st.invoke("run_nested_x", xs5), "nested_x");
assert.equal(th.invoke("run_helper_comp", xs5), st.invoke("run_helper_comp", xs5), "helper_comp");
assert.equal(th.invoke("run_diverge_empty", 999), 0, "diverge_empty");
assert.equal(th.invoke("run_flt_nested", xs5), st.invoke("run_flt_nested", xs5), "flt_nested");
""", RUN.with_name("instance.mjs").as_uri(), str(st_w), str(th_w)], check=True, timeout=60)
            # W7 Major 5: out-of-line helper div-by-0 -> div-by-1 incremental serve-project parity (w=1 & w=4).
            from support import ProjectClient
            h_path = w / "h_ool.sq"
            m_path = w / "m_ool.sq"
            lets = "\n".join(f"  let x{i} = (x{i-1} + {i}u32) ^ {i*3}u32" for i in range(1, 75))
            h_v0 = f"pub func is_stop (b: U8): Bool =>\n  let x0 = b.to_u32\n{lets}\n  let d = (x74 / 0u32) & 0u32\n  return b == 10u8 or d != 0u32\n"
            h_v1 = h_v0.replace("/ 0u32", "/ 1u32")
            m_src = """import * as h from "./h_ool.sq"
@[noinline]
func scan (text: &[U8]): U32 =>
  let i = 0u32
  while i < text.length:
    if h.is_stop text[i]: break
    i := self + 1
  return i
io run (buf: #[U8]): U32 => scan buf[..]
"""
            wrap = COMPILER
            h_path.write_text(h_v1)
            m_path.write_text(m_src)
            with ProjectClient(executable=str(wrap), entry=str(m_path), std_root=str(ROOT / "std"),
                               prelude=str(ROOT / "std/prelude.sq"), frontend_workers=1) as fc:
                fr1 = fc.build(timeout_ms=30_000)
                self.assertTrue(fr1.success, fr1.diagnostics)
                fresh_v1 = fr1.wasm
            h_path.write_text(h_v0)
            with ProjectClient(executable=str(wrap), entry=str(m_path), std_root=str(ROOT / "std"),
                               prelude=str(ROOT / "std/prelude.sq"), frontend_workers=1) as fc:
                fr0 = fc.build(timeout_ms=30_000)
                self.assertTrue(fr0.success, fr0.diagnostics)
                fresh_v0 = fr0.wasm
            self.assertNotEqual(fresh_v0, fresh_v1)
            for workers in (1, 4):
                with ProjectClient(executable=str(wrap), entry=str(m_path), std_root=str(ROOT / "std"),
                                   prelude=str(ROOT / "std/prelude.sq"), frontend_workers=workers) as client:
                    r0 = client.build(timeout_ms=30_000)
                    self.assertTrue(r0.success, r0.diagnostics)
                    self.assertEqual(r0.wasm, fresh_v0, f"ool v0 w={workers}")
                    r1 = client.build(sources={str(h_path): h_v1}, timeout_ms=30_000)
                    self.assertTrue(r1.success, r1.diagnostics)
                    self.assertEqual(r1.wasm, fresh_v1, f"ool v1 w={workers}")
                    r2 = client.build(sources={str(h_path): h_v0}, timeout_ms=30_000)
                    self.assertTrue(r2.success, r2.diagnostics)
                    self.assertEqual(r2.wasm, fresh_v0, f"ool revert w={workers}")

    def test_waves7_10_round2_audit_regressions(self) -> None:
        """Regressions for Waves 7-10 Round 2 audit findings:
        - 1- and 2-element stack-seeded U8/I8/U32/F32/F64 sinks matching scalar push 16B->32B growth
        - Hoisted pre-reserve above has_simd for short lookahead byte sinks (len < min_len)
        - Stock-faithful 16 MiB pre-reserve cap on LoopKind.range vs unbounded LoopKind.array/fast-push/append-source
        """
        small_src = """
@[noinline]
func pad_u8 (n: U32): #[U8] =>
  let p: #[U8] = #[]
  for _ in 0u32..n:
    p := self.push 1u8
  return p

@[noinline]
func seed1_u8_flt (xs: &[U8]): #[U8] =>
  let out: #[U8] = #[42u8]
  for b in xs:
    if b != 0u8:
      out := self.push b
  return out

@[noinline]
func seed2_u8_flt (xs: &[U8]): #[U8] =>
  let out: #[U8] = #[42u8, 43u8]
  for b in xs:
    if b != 0u8:
      out := self.push b
  return out

@[noinline]
func seed1_u8_nonexact (xs: &[U8]): #[U8] =>
  let out: #[U8] = #[42u8]
  for i in 0u32..xs.length:
    let b = xs[i]
    out := self.push (b ^ 1u8)
  return out

@[noinline]
func seed2_u32_cond (n: U32): #[U32] =>
  let out: #[U32] = #[1u32, 2u32]
  for i in 0u32..n:
    if i < n:
      out := self.push (i + 1u32)
  return out

@[noinline]
func byte_la2_exact (xs: &[U8]): #[U8] =>
  let out: #[U8] = #[]
  for i in 0u32..xs.length:
    out := self.push (xs[i] ^ (if i + 2u32 < xs.length then xs[i + 2u32] else 0u8))
  return out

@[noinline]
func byte_la1_seeded_exact (xs: &[U8]): #[U8] =>
  let out: #[U8] = #[1u8]
  for i in 0u32..xs.length:
    out := self.push (xs[i] ^ (if i + 1u32 < xs.length then xs[i + 1u32] else 0u8))
  return out

io run_pad32_seed1_flt (xs: #[U8]): U32 =>
  let p1: #[U8] = #[1u8 | _ <- 0u32..16u32]
  let p2: #[U8] = #[2u8 | _ <- 0u32..16u32]
  let out = seed1_u8_flt xs[..]
  return p1.length + p2.length + out.length

io run_pad32_seed2_flt (xs: #[U8]): U32 =>
  let p1: #[U8] = #[1u8 | _ <- 0u32..16u32]
  let p2: #[U8] = #[2u8 | _ <- 0u32..16u32]
  let out = seed2_u8_flt xs[..]
  return p1.length + p2.length + out.length

io run_pad32_seed1_ne (xs: #[U8]): U32 =>
  let p1: #[U8] = #[1u8 | _ <- 0u32..16u32]
  let p2: #[U8] = #[2u8 | _ <- 0u32..16u32]
  let out = seed1_u8_nonexact xs[..]
  return p1.length + p2.length + out.length

io run_pad32_seed2_u32 (n: U32): U32 =>
  let p1: #[U8] = #[1u8 | _ <- 0u32..16u32]
  let p2: #[U8] = #[2u8 | _ <- 0u32..16u32]
  let out = seed2_u32_cond n
  return p1.length + p2.length + out.length

io run_tight32_la2 (xs: #[U8]): U32 =>
  let a = pad_u8 524288u32
  let b = pad_u8 262144u32
  let c = pad_u8 131072u32
  let d = pad_u8 65536u32
  let e = pad_u8 32768u32
  let f = pad_u8 16384u32
  let g = pad_u8 8192u32
  let h = pad_u8 4096u32
  let k = pad_u8 2048u32
  let l = pad_u8 1024u32
  let m = pad_u8 512u32
  let n = pad_u8 256u32
  let o = pad_u8 128u32
  let q = pad_u8 64u32
  let r = pad_u8 32u32
  let out = byte_la2_exact xs[..]
  return a.length + b.length + c.length + d.length + e.length + f.length + g.length + h.length +
         k.length + l.length + m.length + n.length + o.length + q.length + r.length + out.length

io run_tight32_la1_seed (xs: #[U8]): U32 =>
  let a = pad_u8 524288u32
  let b = pad_u8 262144u32
  let c = pad_u8 131072u32
  let d = pad_u8 65536u32
  let e = pad_u8 32768u32
  let f = pad_u8 16384u32
  let g = pad_u8 8192u32
  let h = pad_u8 4096u32
  let k = pad_u8 2048u32
  let l = pad_u8 1024u32
  let m = pad_u8 512u32
  let n = pad_u8 256u32
  let o = pad_u8 128u32
  let q = pad_u8 64u32
  let r = pad_u8 32u32
  let out = byte_la1_seeded_exact xs[..]
  return a.length + b.length + c.length + d.length + e.length + f.length + g.length + h.length +
         k.length + l.length + m.length + n.length + o.length + q.length + r.length + out.length
"""
        big_src = """
@[noinline]
func range_f32_conv (n: U32): #[F32] =>
  let out: #[F32] = #[]
  for i in 0u32..n:
    out := self.push i.to_f32
  return out

@[noinline]
func range_u8_xor (xs: &[U8]): #[U8] =>
  let out: #[U8] = #[]
  for i in 0u32..xs.length:
    out := self.push (xs[i] ^ 1u8)
  return out

@[noinline]
func range_u8_copy (xs: &[U8]): #[U8] =>
  let out: #[U8] = #[]
  for i in 0u32..xs.length:
    out := self.push xs[i]
  return out

@[noinline]
func arr_f32_map (xs: &[F32]): #[F32] =>
  let out: #[F32] = #[]
  for x in xs:
    out := self.push (x + 1.0f32)
  return out

@[noinline]
func range_u32_pure (n: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0u32..n:
    out := self.push (i + 1u32)
  return out

@[noinline]
func range_f64_idx (xs: &[F64]): #[F64] =>
  let out: #[F64] = #[]
  for i in 0u32..xs.length:
    out := self.push (xs[i] + 1.0f64)
  return out

io run_range_f32 (n: U32): U32 => (range_f32_conv n).length
io run_range_u8_xor (xs: #[U8]): U32 => (range_u8_xor xs[..]).length
io run_range_u8_copy (xs: #[U8]): U32 => (range_u8_copy xs[..]).length
io run_arr_f32 (xs: #[F32]): U32 => (arr_f32_map xs[..]).length
io run_range_u32_pure (n: U32): U32 => (range_u32_pure n).length
io run_range_f64_idx (xs: #[F64]): U32 => (range_f64_idx xs[..]).length
"""
        with tempfile.TemporaryDirectory() as tmp:
            w = Path(tmp)
            sf = w / "r2_small.sq"
            sf.write_text(small_src)
            th_s, th_s4 = w / "th_s.wasm", w / "th_s4.wasm"
            build(sf, th_s, "--heap-mb", "1", "--transport-mb", "16", "--frontend-workers", "1")
            build(sf, th_s4, "--heap-mb", "1", "--transport-mb", "16", "--frontend-workers", "4")
            self.assertEqual(th_s.read_bytes(), th_s4.read_bytes())
            bf = w / "r2_big.sq"
            bf.write_text(big_src)
            th_b, th_b4 = w / "th_b.wasm", w / "th_b4.wasm"
            build(bf, th_b, "--heap-mb", "32", "--transport-mb", "32", "--frontend-workers", "1")
            build(bf, th_b4, "--heap-mb", "32", "--transport-mb", "32", "--frontend-workers", "4")
            self.assertEqual(th_b.read_bytes(), th_b4.read_bytes())
            subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const thS = process.argv[2], thB = process.argv[3];
// 1- & 2-element stack seeds must match scalar push 16B->32B growth under --heap-mb 1.
const b524k = new Uint8Array(524286).fill(65);
for (const fn of ["run_pad32_seed1_flt", "run_pad32_seed2_flt", "run_pad32_seed1_ne"]) {
  assert.throws(() => loadGuest(thS).invoke(fn, b524k), WebAssembly.RuntimeError, `three ${fn}`);
}
assert.throws(() => loadGuest(thS).invoke("run_pad32_seed2_u32", 131070), WebAssembly.RuntimeError);
// Short lookahead byte sinks (len < min_len) with exactly 32B heap left must pre-reserve 32B & succeed.
const b17 = new Uint8Array(17).fill(7);
const b16 = new Uint8Array(16).fill(7);
assert.equal(loadGuest(thS).invoke("run_tight32_la2", b17), 1048561);
assert.equal(loadGuest(thS).invoke("run_tight32_la1_seed", b16), 1048561);
// Exact-push >16 MiB range vs array/fast-push/append-source parity under --heap-mb 32.
assert.throws(() => loadGuest(thB).invoke("run_range_f32", 5000000), WebAssembly.RuntimeError);
const u20m = new Uint8Array(20000000).fill(3);
assert.throws(() => loadGuest(thB).invoke("run_range_u8_xor", u20m), WebAssembly.RuntimeError);
assert.equal(loadGuest(thB).invoke("run_range_u8_copy", u20m), 20000000);
const f5m = new Float32Array(5000000).fill(1.0);
assert.equal(loadGuest(thB).invoke("run_arr_f32", f5m), 5000000);
assert.equal(loadGuest(thB).invoke("run_range_u32_pure", 5000000), 5000000);
const d25m = new Float64Array(2500000).fill(1.0);
assert.throws(() => loadGuest(thB).invoke("run_range_f64_idx", d25m), WebAssembly.RuntimeError);
""", RUN.with_name("instance.mjs").as_uri(), str(th_s), str(th_b)], check=True, timeout=60)
            # Round 3 regression: local `let n = xs.length` in minimal 2- & 3-decl modules must not
            # collide Core binding ID with `ThreeStream.binding` word ID; matches stock's 16 MiB cap.
            for prefix in ("", "func d0 (): U32 => 0u32\n"):
                cf = w / f"r3_col_{len(prefix)}.sq"
                cf.write_text(prefix + """
@[noinline]
func copy_local (xs: &[U8]): #[U8] =>
  let n = xs.length
  let out: #[U8] = #[]
  for i in 0u32..n:
    out := self.push xs[i]
  return out

io run_c (xs: #[U8]): U32 => (copy_local xs[..]).length
""")
                th_c = w / f"th_c_{len(prefix)}.wasm"
                build(cf, th_c, "--heap-mb", "32", "--transport-mb", "32", "--frontend-workers", "1")
                subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const u20m = new Uint8Array(20000000).fill(7);
assert.throws(() => loadGuest(process.argv[2]).invoke("run_c", u20m), WebAssembly.RuntimeError);
""", RUN.with_name("instance.mjs").as_uri(), str(th_c)], check=True, timeout=60)

    def test_float_simd_canon_and_chunked_sink(self):
        src = """
data Vec2F = $Vec2F { x: F32, y: F32 }

@[noinline]
func f64_chain (xs: &[F64]): #[F64] =>
  let out: #[F64] = #[]
  for i in 0u32..xs.length:
    out := self.push (xs[i] * 1.5f64 + 0.25f64)
  return out

@[noinline]
func f64_neg_mul (xs: &[F64]): #[F64] =>
  let out: #[F64] = #[]
  for i in 0u32..xs.length:
    out := self.push (0.0f64 - (xs[i] * 1.5f64))
  return out

@[noinline]
func f64_neg_unary (xs: &[F64]): #[F64] =>
  let out: #[F64] = #[]
  for i in 0u32..xs.length:
    out := self.push (-(xs[i] * 1.5f64))
  return out

@[noinline]
func f32_dist (a: &[Vec2F]) -> (b: &[Vec2F]): #[F32] =>
  let out: #[F32] = #[]
  let n = if a.length < b.length then a.length else b.length
  for i in 0u32..n:
    let dx = a[i].x - b[i].x
    let dy = a[i].y - b[i].y
    out := self.push (F32.sqrt (dx * dx + dy * dy))
  return out

@[noinline]
func f32_neg_unary (xs: &[F32]): #[F32] =>
  let out: #[F32] = #[]
  for i in 0u32..xs.length:
    out := self.push (-(xs[i] * 1.5f32))
  return out

io run_f64_chain (bits: #[U64]): #[U64] =>
  let xs: #[F64] = #[]
  for i in 0u32..bits.length:
    xs := self.push (F64.from_bits bits[i])
  let ys = f64_chain xs[..]
  let out: #[U64] = #[]
  for i in 0u32..ys.length:
    out := self.push (F64.to_bits ys[i])
  return out

io run_f64_neg (bits: #[U64]): #[U64] =>
  let xs: #[F64] = #[]
  for i in 0u32..bits.length:
    xs := self.push (F64.from_bits bits[i])
  let ys = f64_neg_unary xs[..]
  let out: #[U64] = #[]
  for i in 0u32..ys.length:
    out := self.push (F64.to_bits ys[i])
  return out

io run_f32_neg (bits: #[U32]): #[U32] =>
  let xs: #[F32] = #[]
  for i in 0u32..bits.length:
    xs := self.push (F32.from_bits bits[i])
  let ys = f32_neg_unary xs[..]
  let out: #[U32] = #[]
  for i in 0u32..ys.length:
    out := self.push (F32.to_bits ys[i])
  return out

io run_f32_dist (bits: #[U32]): #[U32] =>
  let half = bits.length / 4u32
  let a: #[Vec2F] = #[]
  let b: #[Vec2F] = #[]
  for i in 0u32..half:
    let k = i * 4u32
    a := self.push ($Vec2F { x: F32.from_bits bits[k], y: F32.from_bits bits[k + 1u32] })
    b := self.push ($Vec2F { x: F32.from_bits bits[k + 2u32], y: F32.from_bits bits[k + 3u32] })
  let ys = f32_dist a[..] b[..]
  let out: #[U32] = #[]
  for i in 0u32..ys.length:
    out := self.push (F32.to_bits ys[i])
  return out
"""
        with tempfile.TemporaryDirectory() as tmp:
            w = Path(tmp)
            sf = w / "fcanon.sq"
            sf.write_text(src)
            st, th, th4 = w / "st.wasm", w / "th.wasm", w / "th4.wasm"
            build(sf, st, "--memory64", "--frontend-workers", "1")
            build(sf, th, "--frontend-workers", "1")
            build(sf, th4, "--frontend-workers", "4")
            self.assertEqual(th.read_bytes(), th4.read_bytes())
            if shutil.which("wasm2wat"):
                wat = subprocess.check_output(["wasm2wat", str(th)], text=True)
                f64_body = loop_body(wat, "f64_chain")
                self.assertIn("f64x2.mul", f64_body)
                self.assertIn("f64x2.add", f64_body)
                self.assertEqual(f64_body.count("f64x2.eq"), 1)
                f32_body = loop_body(wat, "f32_dist")
                self.assertIn("f32x4.sqrt", f32_body)
                self.assertEqual(f32_body.count("f32x4.eq"), 1)
            subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
const { loadGuest } = await import(process.argv[1]);
const st = loadGuest(process.argv[2]);
const th = loadGuest(process.argv[3]);
const f64Bits = new BigUint64Array([
  0x0000000000000000n, 0x8000000000000000n,
  0x3ff0000000000000n, 0xbff0000000000000n,
  0x7ff0000000000000n, 0xfff0000000000000n,
  0x7ff8123456789abcn, 0xfff8000000000001n,
  0x7ff0000000000001n, 0x4029000000000000n,
  0xc059000000000000n,
]);
for (const fn of ["run_f64_chain", "run_f64_neg"]) {
  assert.deepEqual([...th.invoke(fn, f64Bits, BigUint64Array)], [...st.invoke(fn, f64Bits, BigUint64Array)], fn);
}
const f32Bits = new Uint32Array([
  0x00000000, 0x80000000, 0x3f800000, 0xbf800000,
  0x7f800000, 0xff800000, 0x7fc12345, 0xffc00001,
  0x7f800001, 0x40400000, 0x40800000, 0xc0a00000,
  0x3f800000, 0x40000000, 0x40800000, 0x40c00000,
  0x7f800000, 0x7f800000, 0x7f800000, 0x7f800000,
]);
assert.deepEqual([...th.invoke("run_f32_neg", f32Bits, Uint32Array)], [...st.invoke("run_f32_neg", f32Bits, Uint32Array)], "f32_neg");
assert.deepEqual([...th.invoke("run_f32_dist", f32Bits, Uint32Array)], [...st.invoke("run_f32_dist", f32Bits, Uint32Array)], "f32_dist");
""", RUN.with_name("instance.mjs").as_uri(), str(st), str(th)], check=True, timeout=60)

    def test_default_on_audit_regressions(self) -> None:
        """Regressions for default-on three adversarial audit:
        - P1 #1: Tag.update in straight-line fn must not index m.nodes[] via v.a in threeNodeHasLoop
        - P1 #2: hasMemoryCursor records plan.constants/inlined, caps at 4 limits, stops on first valid carry
        - P2 #3: --dependencies rejects --squid-three-only / --squid-three-bits upfront
        """
        from support import ProjectClient
        with tempfile.TemporaryDirectory() as tmp:
            w = Path(tmp)
            # 1. Straight-line Tag.update after a looped function produces zero `three: residual`.
            upd_sq = w / "upd.sq"
            upd_sq.write_text("""type Pt is data = $Pt { x: U32, y: U32 }

io looped (n: U32): U32 =>
  let s = 0u32
  for i in 0u32..n:
    s := self + i * i
  return s

io straight_update (a: U32): U32 =>
  let p = $Pt { x: a, y: a + 1u32 }
  p.x := self + 3u32
  p.y := self + 5u32
  return p.x + p.y
""")
            upd_rep = build(upd_sq, w / "upd.wasm").stderr
            self.assertNotIn("reason=update", upd_rep, upd_rep)

            # 2. P1 #2: 5-bound cursor with case-hidden 9u32 -> 2u32 live serve-project parity.
            scan_v0 = """io scan_5b_case (xs: &[U8]): U32 =>
  let n = xs.length
  let l1 = if n > 1u32 then n - 1u32 else 0u32
  let l2 = if n > 2u32 then n - 2u32 else 0u32
  let l3 = if n > 3u32 then n - 3u32 else 0u32
  let l4 = if n > 4u32 then n - 4u32 else 0u32
  let i = 0u32
  let acc = 0u32
  while i < n:
    let b = xs.at i
    if b != 10u8 and b != 13u8:
      i := self + 1u32
      continue
    if b == 10u8:
      case b of
        10u8 =>
          if i < l1: acc := self + 1u32
          if i < l2: acc := self + 1u32
          if i < l3: acc := self + 1u32
          if i < l4: acc := self + 1u32
          if i + 9u32 < n: acc := self + (xs.at (i + 9u32)).to_u32
          i := self + 1u32
        _ =>
          break
    else:
      break
  return acc + i
"""
            scan_v1 = scan_v0.replace("9u32", "2u32")
            scan_sq = w / "scan5b.sq"
            scan_sq.write_text(scan_v1)
            with ProjectClient(executable=str(COMPILER), entry=str(scan_sq), std_root=str(ROOT / "std"),
                               prelude=str(ROOT / "std/prelude.sq"), frontend_workers=1) as fc:
                fr1 = fc.build(timeout_ms=30_000)
                self.assertTrue(fr1.success, fr1.diagnostics)
                fresh_v1 = fr1.wasm
            scan_sq.write_text(scan_v0)
            with ProjectClient(executable=str(COMPILER), entry=str(scan_sq), std_root=str(ROOT / "std"),
                               prelude=str(ROOT / "std/prelude.sq"), frontend_workers=1) as fc:
                fr0 = fc.build(timeout_ms=30_000)
                self.assertTrue(fr0.success, fr0.diagnostics)
                fresh_v0 = fr0.wasm
            for workers in (1, 4):
                with ProjectClient(executable=str(COMPILER), entry=str(scan_sq), std_root=str(ROOT / "std"),
                                   prelude=str(ROOT / "std/prelude.sq"), frontend_workers=workers) as client:
                    r0 = client.build(timeout_ms=30_000)
                    self.assertTrue(r0.success, r0.diagnostics)
                    self.assertEqual(r0.wasm, fresh_v0, f"scan5b v0 w={workers}")
                    r1 = client.build(sources={str(scan_sq): scan_v1}, timeout_ms=30_000)
                    self.assertTrue(r1.success, r1.diagnostics)
                    self.assertEqual(r1.wasm, fresh_v1, f"scan5b v1 w={workers}")
                    r2 = client.build(sources={str(scan_sq): scan_v0}, timeout_ms=30_000)
                    self.assertTrue(r2.success, r2.diagnostics)
                    self.assertEqual(r2.wasm, fresh_v0, f"scan5b revert w={workers}")

            # 3. P2 #3: --dependencies rejects --squid-three-only and --squid-three-bits upfront.
            dep_sq = w / "dep.sq"
            dep_sq.write_text("io id (x: U32): U32 => x\n")
            dep_file = w / "dep.sqdep"
            r_dep = subprocess.run([str(COMPILER), "dependencies", str(dep_sq), str(dep_file),
                                    "--std-root", str(ROOT / "std"), "--prelude", str(ROOT / "std/prelude.sq")],
                                   capture_output=True, text=True, timeout=30)
            self.assertEqual(r_dep.returncode, 0, r_dep.stderr + r_dep.stdout)
            for flag in (STRICT, BITS):
                r_bad = subprocess.run([str(COMPILER), "build", str(dep_sq), str(w / "dep.wasm"),
                                        "--dependencies", str(dep_file), flag,
                                        "--std-root", str(ROOT / "std"), "--prelude", str(ROOT / "std/prelude.sq")],
                                       capture_output=True, text=True, timeout=30)
                self.assertNotEqual(r_bad.returncode, 0, f"expected upfront rejection for {flag}")
                self.assertNotIn("StaleArtifact", r_bad.stdout + r_bad.stderr, flag)
