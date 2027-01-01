"""Static string pool, lazy unwrap_or, builder-extend fusion, and .get loop hoisting."""

import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

from support import COMPILER, ProjectClient, ROOT, generation_checks

WABT_BIN = Path("/home/jacobt/.cache/deno/npm/registry.npmjs.org/wabt/1.0.39/bin")
WASM2WAT = shutil.which("wasm2wat") or str(WABT_BIN / "wasm2wat")
WASM_VALIDATE = shutil.which("wasm-validate") or str(WABT_BIN / "wasm-validate")

NODE_RUNNER = r"""
import { readFileSync } from "node:fs";

const [wasmPath, fnName, mode, argJson] = process.argv.slice(1);
const mod = new WebAssembly.Module(readFileSync(wasmPath));
const isSingleShot = WebAssembly.Module.customSections(mod, "squid:single_shot").length > 0;
const imports = { "squid:host/1": {}, "squid:par": {} };
let ex;
for (const e of WebAssembly.Module.imports(mod)) {
  if (e.module === "squid:par") {
    imports["squid:par"][e.name] = (fn, s, en, env) => {
      const r = ex["squid:par_run"];
      for (let i = s; i < en; i++) r(fn, i, env);
    };
  } else if (e.module === "squid:host/1") {
    imports["squid:host/1"][e.name] = (cb, a) => cb(a);
  }
}
ex = new WebAssembly.Instance(mod, imports).exports;
const mem = ex["squid:memory"];
const arg = JSON.parse(argJson);

function callOnce(val) {
  if (!isSingleShot) ex["squid:reset"]?.(0);
  let ok = false;
  try {
    let rawArg = val;
    if (Array.isArray(val)) {
      const buf = Buffer.from(val);
      const ptr = ex["squid:allocate"]((7 + buf.byteLength) & ~3);
      new DataView(mem.buffer).setUint32(ptr, buf.byteLength, true);
      new Uint8Array(mem.buffer, ptr + 4, buf.byteLength).set(buf);
      rawArg = ptr;
    }
    const res = ex[fnName](rawArg);
    let out;
    if (mode === "bytes") {
      const len = new DataView(mem.buffer).getUint32(res, true);
      out = Buffer.from(mem.buffer.slice(res + 4, res + 4 + len)).toString("utf8");
    } else if (mode === "u32") {
      out = res >>> 0;
    } else {
      out = res;
    }
    ok = true;
    return out;
  } finally {
    if (!isSingleShot && ok) {
      const rem = ex["squid:finish_invocation"]();
      if (rem !== 0) throw new Error(`finish_invocation returned ${rem}`);
    }
  }
}

console.log(JSON.stringify(callOnce(arg)));
"""


def compile_source(work: Path, source: str, name: str = "main", extra_flags=()):
    src = work / f"{name}.sq"
    out = work / f"{name}.wasm"
    src.write_text(source, encoding="utf-8")
    proc = subprocess.run(
        [
            str(COMPILER), "build-project", str(src), str(out),
            "--std-root", str(ROOT / "std"),
            "--prelude", str(ROOT / "std/prelude.sq"),
            *extra_flags,
        ],
        capture_output=True, text=True, timeout=120,
    )
    if proc.returncode != 0:
        raise AssertionError(f"compile failed:\n{proc.stdout}\n{proc.stderr}")
    val = subprocess.run([WASM_VALIDATE, "--enable-all", str(out)], capture_output=True, text=True, timeout=30)
    if val.returncode != 0:
        raise AssertionError(f"wasm-validate failed:\n{val.stdout}\n{val.stderr}")
    return out


def to_wat(wasm: Path) -> str:
    proc = subprocess.run([WASM2WAT, "--enable-all", str(wasm)], capture_output=True, text=True, timeout=30)
    if proc.returncode != 0:
        raise AssertionError(f"wasm2wat failed:\n{proc.stderr}")
    return proc.stdout


def func_wat(wat: str, fragment: str) -> str:
    matches = []
    for m in re.finditer(r"  \(func (\$[^\s)]+) .*?\n(?=  \((?:func|table|memory|global|export|elem|data|start) |\))", wat, re.S):
        if fragment in m.group(1):
            matches.append((m.group(1), m.group(0)))
    if not matches:
        raise AssertionError(f"function matching {fragment!r} not found in WAT")
    # Prefer worker over wrapper when both exist.
    for name, body in matches:
        if name.startswith("$worker."):
            return body
    return matches[0][1]


def run_wasm(wasm: Path, fn: str, mode: str, arg=0):
    proc = subprocess.run(
        ["node", "--input-type=module", "-e", NODE_RUNNER, str(wasm), fn, mode, json.dumps(arg)],
        capture_output=True, text=True, timeout=30,
    )
    if proc.returncode != 0:
        return None, proc.stderr
    return json.loads(proc.stdout.strip()), ""


STATIC_STRINGS_SQ = """
const GREETING: String = "hello"
const EMPTY_CONST: String = ""

@[noinline]
func append_literals (out: own #[U8]): #[U8] =>
  let a = "hello"
  let b = " "
  let e = ""
  let u = "café"
  out := self.extend_view a.as_bytes
  out := self.extend_view b.as_bytes
  out := self.extend_view e.as_bytes
  out := self.extend_view u.as_bytes
  out := self.extend_view "!".as_bytes
  return out

@[noinline]
func check_ops (flag: U32): String =>
  if flag == 0: return ""
  if flag == 1:
    let $Just g = String.from_ascii_bytes_own GREETING.to_bytes else: return "bad"
    return g
  if flag == 2:
    let $Just e = String.from_ascii_bytes_own EMPTY_CONST.to_bytes else: return "bad"
    return e
  let s = "hello"
  let copied = s.to_bytes
  copied := self.push '!'
  let $Just out = String.from_ascii_bytes_own copied else: return "bad"
  return out

io run_append (_: U32): #[U8] =>
  return append_literals #[]

io run_ops (flag: U32): String =>
  return check_ops flag

io run_fork (_: U32): #[U8] =>
  let xs: #[String] = #["hello", ""]
  let _: U32 = fork xs:
    xs := self.push "world"
    xs[0] := "mutated"
    return 1
  let out: #[U8] = #[]
  for s in xs:
    out := self.extend_view s.as_bytes
    out := self.push '|'
  return out

func hash_bytes (bs: #[U8]): U32 =>
  let h: U32 = 2166136261u32
  for b in bs:
    h := (self ^ b.to_u32) * 16777619u32
  return h

io run_append_hash (_: U32): U32 =>
  return hash_bytes (append_literals #[])

io run_ops_hash (flag: U32): U32 =>
  return hash_bytes (check_ops flag).to_bytes
"""


UNWRAP_OR_SQ = """
@[invariant(lo <= hi)]
type Span is data = $Span { lo: U32, hi: U32 }

type Tick is effect = { get: Unit -> U32, set: U32 -> Unit }
const tick_state = @effect.state Tick.get Tick.set 0u32

@[noinline]
func lazy_maybe (rows: #[#[U8]]) -> (idx: U32): #[U8] =>
  let found = rows.get idx |> Maybe.unwrap_or #[]
  let out: #[U8] = #[]
  out := self.extend found
  return out.push 'Z'

@[noinline]
func lazy_result (ok: U32): #[U8] =>
  let r: Result [#[U8], U32] = if ok != 0 then $Ok b"ab" else $Err 1
  let found = Result.unwrap_or #[] r
  let out: #[U8] = #[]
  out := self.extend found
  return out.push '!'

io run_maybe (idx: U32): #[U8] =>
  let rows: #[#[U8]] = #[b"hi", b"ok"]
  return lazy_maybe rows idx

io run_result (ok: U32): #[U8] =>
  return lazy_result ok

io trap_panic (_: U32): U32 =>
  let x: Maybe U32 = $Just 7
  return Maybe.unwrap_or (@panic "eager trap") x

io trap_invariant (bad_lo: U32): U32 =>
  let good = $Span { lo: 1, hi: 5 }
  let x: Maybe Span = $Just good
  let res = Maybe.unwrap_or ($Span { lo: bad_lo, hi: 2 }) x
  let $Span { lo, hi } = res
  return lo + hi

func bump_tick (): U32 ! { Tick.get, Tick.set } =>
  use cur <- Tick.get ()
  use Tick.set (cur + 3)
  return cur + 3

io keep_effect (_: U32): U32 =>
  let (count, result) = do tick_state:
    let m: Maybe U32 = $Just 10
    use bumped <- bump_tick ()
    return Maybe.unwrap_or bumped m
  return result * 100 + count

// Adversarial P0 #1: wildcard-first case must NOT be miscompiled as unwrap_or.
func always_fb (d: U32) -> (m: Maybe U32): U32 =>
  case m of
    _ => d
    $Just x => x

io wildcard_first_call (_: U32): U32 =>
  return always_fb 99u32 ($Just 42u32)

io wildcard_first_pipe (_: U32): U32 =>
  return ($Just 42u32) |> always_fb 99u32
"""


BUILDER_FUSION_SQ = r"""
import * as string from "std/string"
import * as bytes from "std/bytes"

type State is data = $State { out: #[U8], base: U32 }
type Printer is data = $Printer { state: #[1; State] }

func Printer.text (p: own Printer) -> (text: String): Printer =>
  p.state[0].out := self.extend_view text.as_bytes
  return p

func Printer.count (p: own Printer) -> (number: U32): Printer =>
  return p.text (string.from_u32 number)

@[noinline]
func p_place (p: own Printer) -> (position: U32): Printer =>
  return if position == 0xffff_ffff then p.text "-1" else p.count (position - p.state[0].base)

@[noinline]
func p_number (p: own Printer) -> (title: String) -> (number: U32): Printer =>
  if number == 0: return p
  return (((p.text " ").text title).text "=").count number

@[noinline]
func direct_format (out: own #[U8]) -> (u: U32) -> (s: I32): #[U8] =>
  out := self.extend_view b" \""
  out := self.extend_view (string.from_u32 u).as_bytes
  out := self.extend_view "".as_bytes
  out := self.extend_view ",".as_bytes
  out := self.extend_view (String.from_i32 s).as_bytes
  out := self.extend_view ",".as_bytes
  out := self.extend_view (string.from_u32 self.length).as_bytes
  return out.push '"'

// Adversarial non-append-only helper: inspects buf.length! Must NOT fuse.
func inspect_len_helper (x: U32) -> (buf: own #[U8]): #[U8] =>
  if buf.length > 0: return buf
  return buf.push (65 + x).to_u8

func inspect_len_builder (x: U32): #[U8] =>
  return inspect_len_helper x #[]

// Adversarial effectful helper: performs an effect. Must NOT fuse.
type Hits is effect = { get: Unit -> U32, set: U32 -> Unit }
const hits_state = @effect.state Hits.get Hits.set 0u32

func eff_helper (x: U32) -> (buf: own #[U8]): #[U8] ! { Hits.get, Hits.set } =>
  use n <- Hits.get ()
  use Hits.set (n + 1)
  return buf.push (65 + x + 1).to_u8

func eff_builder (x: U32): #[U8] ! { Hits.get, Hits.set } =>
  return use eff_helper x #[]

io run_printer (n: U32): #[U8] =>
  let p = $Printer { state: #[$State { out: #[], base: 10 }] }
  p := p_place self n
  p := p_number self "id" n
  return p.state[0].out

io run_direct (n: U32): #[U8] =>
  return direct_format #[] n (0i32 - n.to_i32)

io run_bad_non_append (_: U32): #[U8] =>
  let out = b"pre:"
  out := self.extend (inspect_len_builder 2)
  return out

io run_bad_effect (_: U32): #[U8] =>
  let (hits, out) = do hits_state:
    let b = b"e:"
    use built <- eff_builder 1
    return b.extend built
  return bytes.append_u32 hits out.copy

io run_fork_fusion (n: U32): #[U8] =>
  let p = $Printer { state: #[$State { out: b"orig:", base: 0 }] }
  let _: U32 = fork p:
    p := p_place self n
    return 1
  return p.state[0].out

// Adversarial P2 #2: diverging argument in builder/field-extend forwarders.
io run_diverge_direct (ok: U32): #[U8] =>
  let out = b"hi:"
  out := self.extend_view (string.from_u32 (if ok != 0 then 7u32 else @panic "boom")).as_bytes
  return out

io run_diverge_field (ok: U32): #[U8] =>
  let p = $Printer { state: #[$State { out: b"hi:", base: 0 }] }
  p := self.text (string.from_u32 (if ok != 0 then 7u32 else @panic "boom"))
  return p.state[0].out
"""


LOOP_GET_HOIST_SQ = """
@[noinline]
func is_before (a: #[U8]) -> (b: #[U8]): Bool =>
  for i in 0..a.length:
    let $Just other = b.get i else: return false
    if a[i] != other: return a[i] < other
  return a.length < b.length

// Negative soundness test: loop mutates `xs` while also reading `xs.get i`.
// Must NOT cache a stale base pointer across reallocations.
@[noinline]
func grow_and_read (n: U32): U32 =>
  let xs: #[U32] = #[1, 2, 3]
  let acc: U32 = 0
  for i in 0..n:
    let v = xs.get i |> Maybe.unwrap_or 0
    acc := self + v
    xs := self.push (v + 1)
  return acc

io run_cmp (code: U32): U32 =>
  let r: U32 = 0
  if is_before b"abc" b"abd": r := self | 1
  if is_before b"abd" b"abc": r := self | 2
  if is_before b"abc" b"abc": r := self | 4
  if is_before b"ab" b"abc": r := self | 8
  if is_before b"abc" b"ab": r := self | 16
  if is_before b"" b"a": r := self | 32
  if is_before b"a" b"": r := self | 64
  if is_before b"" b"": r := self | 128
  return r + code * 0

io run_grow (n: U32): U32 =>
  return grow_and_read n
"""


DECIMAL_SQ = """
import * as string from "std/string"
import * as bytes from "std/bytes"

io fmt_u32 (v: U32): #[U8] =>
  let out: #[U8] = #[]
  out := bytes.append_u32 v self
  out := self.push '|'
  out := self.extend_view (string.from_u32 v).as_bytes
  out := self.push '|'
  out := self.extend_view (String.from_u32 v).as_bytes
  return out

io fmt_i32 (bits: U32): #[U8] =>
  let v = bits.to_i32
  let out: #[U8] = #[]
  out := bytes.append_i32 v self
  out := self.push '|'
  out := self.extend_view (string.from_i32 v).as_bytes
  out := self.push '|'
  out := self.extend_view (String.from_i32 v).as_bytes
  return out
func fnv32 (bs: #[U8]): U32 =>
  let h: U32 = 2166136261u32
  for b in bs:
    h := (self ^ b.to_u32) * 16777619u32
  return h

io fmt_u32_hash (v: U32): U32 =>
  let out: #[U8] = #[]
  out := bytes.append_u32 v self
  out := self.push '|'
  out := self.extend_view (string.from_u32 v).as_bytes
  out := self.push '|'
  out := self.extend_view (String.from_u32 v).as_bytes
  return fnv32 out

io fmt_i32_hash (bits: U32): U32 =>
  let v = bits.to_i32
  let out: #[U8] = #[]
  out := bytes.append_i32 v self
  out := self.push '|'
  out := self.extend_view (string.from_i32 v).as_bytes
  out := self.push '|'
  out := self.extend_view (String.from_i32 v).as_bytes
  return fnv32 out
"""


def py_fnv32(s: str) -> int:
    h = 2166136261
    for b in s.encode("utf-8"):
        h = ((h ^ b) * 16777619) & 0xFFFFFFFF
    return h


class PerfAllocStringsTests(unittest.TestCase):
    def test_static_strings_dedup_empty_fork_abi_and_modes(self):
        work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        for label, flags in (("default", ()), ("memory64", ("--memory64",)), ("single_shot", ("--single-shot",))):
            with self.subTest(mode=label):
                wasm = compile_source(work, STATIC_STRINGS_SQ, f"str_{label}", flags)
                if label == "single_shot":
                    out, err = run_wasm(wasm, "run_append_hash", "u32", 0)
                    self.assertEqual(err, "")
                    self.assertEqual(out, py_fnv32("hello café!"))
                    for flag, expected in ((0, ""), (1, "hello"), (2, ""), (3, "hello!")):
                        res, err = run_wasm(wasm, "run_ops_hash", "u32", flag)
                        self.assertEqual(err, "")
                        self.assertEqual(res, py_fnv32(expected))
                else:
                    out, err = run_wasm(wasm, "run_append", "bytes", 0)
                    self.assertEqual(err, "")
                    self.assertEqual(out, "hello café!")
                    for flag, expected in ((0, ""), (1, "hello"), (2, ""), (3, "hello!")):
                        res, err = run_wasm(wasm, "run_ops", "bytes", flag)
                        self.assertEqual(err, "")
                        self.assertEqual(res, expected)
                    res, err = run_wasm(wasm, "run_fork", "bytes", 0)
                    self.assertEqual(err, "")
                    self.assertEqual(res, "hello||")
                if label == "default":
                    wat = to_wat(wasm)
                    body = func_wat(wat, "append_literals")
                    self.assertNotIn("call $runtime.open_array", body)
                    self.assertNotIn("call $runtime.create_empty", body)
                    self.assertNotIn("call $runtime.release", body)
        # Worker determinism (w=1 == w=4)
        w1 = compile_source(work, STATIC_STRINGS_SQ, "str_w1", ("--frontend-workers", "1", "--semantic-workers", "1"))
        w4 = compile_source(work, STATIC_STRINGS_SQ, "str_w4", ("--frontend-workers", "4", "--semantic-workers", "4"))
        self.assertEqual(w1.read_bytes(), w4.read_bytes())

    def test_static_string_live_edit_serve_project(self):
        work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        entry = work / "main.sq"
        template = 'io run (_: U32): String => return "{val}"\n'
        entry.write_text(template.format(val="alpha"), encoding="utf-8")
        for workers in (1, 4):
            with self.subTest(workers=workers):
                with ProjectClient(
                    executable=COMPILER, entry=entry,
                    std_root=ROOT / "std", prelude=ROOT / "std/prelude.sq",
                    frontend_workers=workers, semantic_workers=workers,
                ) as client:
                    b1 = client.build()
                    self.assertTrue(b1.success, b1.diagnostics)
                    p1 = work / f"s_{workers}_1.wasm"
                    p1.write_bytes(b1.wasm)
                    self.assertEqual(run_wasm(p1, "run", "bytes", 0), ("alpha", ""))

                    entry.write_text(template.format(val="beta-longer"), encoding="utf-8")
                    b2 = client.build()
                    self.assertTrue(b2.success, b2.diagnostics)
                    p2 = work / f"s_{workers}_2.wasm"
                    p2.write_bytes(b2.wasm)
                    self.assertEqual(run_wasm(p2, "run", "bytes", 0), ("beta-longer", ""))

                    entry.write_text(template.format(val=""), encoding="utf-8")
                    b3 = client.build()
                    self.assertTrue(b3.success, b3.diagnostics)
                    p3 = work / f"s_{workers}_3.wasm"
                    p3.write_bytes(b3.wasm)
                    self.assertEqual(run_wasm(p3, "run", "bytes", 0), ("", ""))

                    entry.write_text(template.format(val="alpha"), encoding="utf-8")
                    b4 = client.build()
                    self.assertTrue(b4.success, b4.diagnostics)
                    self.assertEqual(b4.wasm, b1.wasm)

    def test_lazy_unwrap_or_positive_and_negative(self):
        work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        wasm = compile_source(work, UNWRAP_OR_SQ, "unwrap")
        self.assertEqual(run_wasm(wasm, "run_maybe", "bytes", 0), ("hiZ", ""))
        self.assertEqual(run_wasm(wasm, "run_maybe", "bytes", 1), ("okZ", ""))
        self.assertEqual(run_wasm(wasm, "run_maybe", "bytes", 9), ("Z", ""))
        self.assertEqual(run_wasm(wasm, "run_result", "bytes", 1), ("ab!", ""))
        self.assertEqual(run_wasm(wasm, "run_result", "bytes", 0), ("!", ""))

        # Soundness: eager traps and side effects on fallbacks MUST still run on $Just.
        res, err = run_wasm(wasm, "trap_panic", "u32", 0)
        self.assertIsNone(res)
        self.assertIn("unreachable", err)

        res, err = run_wasm(wasm, "trap_invariant", "u32", 9)
        self.assertIsNone(res)
        self.assertIn("unreachable", err)
        # Valid invariant input returns $Just good (1 + 5 = 6)
        self.assertEqual(run_wasm(wasm, "trap_invariant", "u32", 1), (6, ""))

        self.assertEqual(run_wasm(wasm, "keep_effect", "u32", 0), (1003, ""))
        self.assertEqual(run_wasm(wasm, "wildcard_first_call", "u32", 0), (99, ""))
        self.assertEqual(run_wasm(wasm, "wildcard_first_pipe", "u32", 0), (99, ""))

        # Verify lazy_maybe sinks create_empty inside an `else` branch (not before the check).
        wat = to_wat(wasm)
        body = func_wat(wat, "lazy_maybe")
        self.assertIn("call $runtime.create_empty", body)
        self.assertLess(body.index("else"), body.index("call $runtime.create_empty"))

    def test_builder_and_field_extend_fusion(self):
        work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        wasm = compile_source(work, BUILDER_FUSION_SQ, "fusion")
        self.assertEqual(run_wasm(wasm, "run_printer", "bytes", 1234), ("1224 id=1234", ""))
        self.assertEqual(run_wasm(wasm, "run_printer", "bytes", 0xFFFFFFFF), ("-1 id=4294967295", ""))
        self.assertEqual(run_wasm(wasm, "run_printer", "bytes", 0), ("4294967286", ""))
        self.assertEqual(run_wasm(wasm, "run_direct", "bytes", 42), (' "42,-42,9"', ""))
        self.assertEqual(run_wasm(wasm, "run_bad_non_append", "bytes", 0), ("pre:C", ""))
        self.assertEqual(run_wasm(wasm, "run_bad_effect", "bytes", 0), ("e:C1", ""))
        self.assertEqual(run_wasm(wasm, "run_fork_fusion", "bytes", 99), ("orig:", ""))
        self.assertEqual(run_wasm(wasm, "run_diverge_direct", "bytes", 1), ("hi:7", ""))
        r_dd, e_dd = run_wasm(wasm, "run_diverge_direct", "bytes", 0)
        self.assertIsNone(r_dd)
        self.assertIn("unreachable", e_dd)
        self.assertEqual(run_wasm(wasm, "run_diverge_field", "bytes", 1), ("hi:7", ""))
        r_df, e_df = run_wasm(wasm, "run_diverge_field", "bytes", 0)
        self.assertIsNone(r_df)
        self.assertIn("unreachable", e_df)

        wat = to_wat(wasm)
        for fn in ("p_place", "p_number", "direct_format"):
            body = func_wat(wat, fn)
            self.assertNotIn("call $runtime.open_array", body, fn)
            self.assertNotIn("call $runtime.open_heap", body, fn)
            self.assertNotIn("call $runtime.create_empty", body, fn)
            self.assertNotIn("from_u32", body, fn)
            self.assertNotIn("from_i32", body, fn)
            self.assertIn("append_u32_bytes", body, fn)
        self.assertNotIn("call $runtime.release", func_wat(wat, "direct_format"))

        w1 = compile_source(work, BUILDER_FUSION_SQ, "fus_w1", ("--frontend-workers", "1", "--semantic-workers", "1"))
        w4 = compile_source(work, BUILDER_FUSION_SQ, "fus_w4", ("--frontend-workers", "4", "--semantic-workers", "4"))
        self.assertEqual(w1.read_bytes(), w4.read_bytes())

    def test_loop_borrowed_get_hoisting_and_mutation_soundness(self):
        work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        wasm = compile_source(work, LOOP_GET_HOIST_SQ, "hoist")
        # Expected bits: abc<abd (1), ab<abc (8), ""<"a" (32) => 41
        self.assertEqual(run_wasm(wasm, "run_cmp", "u32", 0), (41, ""))
        # Verify grow_and_read against Python oracle over reallocating 500 elements.
        xs = [1, 2, 3]
        expected = 0
        for i in range(500):
            v = xs[i] if i < len(xs) else 0
            expected += v
            xs.append(v + 1)
        self.assertEqual(run_wasm(wasm, "run_grow", "u32", 500), (expected, ""))

        wat = to_wat(wasm)
        body = func_wat(wat, "is_before")
        self.assertEqual(generation_checks(body), 0)
        self.assertNotIn("call ", body)

    def test_update_boxed_intermediate_no_scope_leak(self):
        # Adversarial P0 #2: updating through a boxed intermediate element with an
        # invariant allocates on the stack and must keep its scope release epilogue.
        src = """
@[invariant(f0 <= 1000000)]
type InvHuge is data = $InvHuge {
  f0: U32, f1: U32, f2: U32, f3: U32, f4: U32,
  f5: U32, f6: U32, f7: U32, f8: U32, f9: U32,
  f10: U32, f11: U32, f12: U32, f13: U32, f14: U32,
  f15: U32, f16: U32, f17: U32, f18: U32, xs: #[U8]
}
type ArrInvDirect is data = $ArrInvDirect { items: #[1; InvHuge] }

@[noinline]
func step_update_inv (o: own ArrInvDirect): ArrInvDirect =>
  for i in 0..5000:
    o.items[0].f0 := i
  return o

io run_inv (n: U32): U32 =>
  let h = $InvHuge {
    f0: 0, f1: 1, f2: 2, f3: 3, f4: 4,
    f5: 5, f6: 6, f7: 7, f8: 8, f9: 9,
    f10: 10, f11: 11, f12: 12, f13: 13, f14: 14,
    f15: 15, f16: 16, f17: 17, f18: 18, xs: b"hi"
  }
  let o = $ArrInvDirect { items: #[h] }
  for _ in 0..n:
    o := step_update_inv self
  return o.items[0].f0

io run_inv_once (_: U32): U32 =>
  let h = $InvHuge {
    f0: 0, f1: 1, f2: 2, f3: 3, f4: 4,
    f5: 5, f6: 6, f7: 7, f8: 8, f9: 9,
    f10: 10, f11: 11, f12: 12, f13: 13, f14: 14,
    f15: 15, f16: 16, f17: 17, f18: 18, xs: b"hi"
  }
  let o = step_update_inv ($ArrInvDirect { items: #[h] })
  return o.items[0].f0
"""
        work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        wasm = compile_source(work, src, "box_upd_leak")
        wat = to_wat(wasm)
        body = func_wat(wat, "step_update_inv")
        self.assertIn("call $runtime.release", body)
        self.assertEqual(run_wasm(wasm, "run_inv", "u32", 500), (4999, ""))

    def test_decimal_boundaries_all_modes(self):
        work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        u32_vals = [
            0, 1, 9, 10, 19, 99, 100, 101, 999, 1000, 9999, 10000,
            99999, 100000, 999999, 1000000, 9999999, 10000000,
            99999999, 100000000, 999999999, 1000000000, 2147483647, 4294967295,
        ]
        i32_vals = [
            -2147483648, -2147483647, -1000000000, -100000000, -1000000,
            -10000, -1000, -100, -10, -1, 0, 1, 9, 10, 9999, 2147483647,
        ]
        for label, flags in (("default", ()), ("memory64", ("--memory64",)), ("single_shot", ("--single-shot",))):
            with self.subTest(mode=label):
                wasm = compile_source(work, DECIMAL_SQ, f"dec_{label}", flags)
                for v in u32_vals:
                    exp = f"{v}|{v}|{v}"
                    if label == "single_shot":
                        self.assertEqual(run_wasm(wasm, "fmt_u32_hash", "u32", v), (py_fnv32(exp), ""))
                    else:
                        self.assertEqual(run_wasm(wasm, "fmt_u32", "bytes", v), (exp, ""))
                for v in i32_vals:
                    exp = f"{v}|{v}|{v}"
                    if label == "single_shot":
                        self.assertEqual(run_wasm(wasm, "fmt_i32_hash", "u32", v & 0xFFFFFFFF), (py_fnv32(exp), ""))
                    else:
                        self.assertEqual(run_wasm(wasm, "fmt_i32", "bytes", v & 0xFFFFFFFF), (exp, ""))


if __name__ == "__main__":
    unittest.main()
