"""Execute deferred batches with and without the guest worker dispatcher."""

from pathlib import Path
import subprocess
import tempfile
import unittest

from support import COMPILER, ROOT, ProjectClient


PROBE = """
func probe (d: U32): Maybe U32 => do try:
  use a <~ (if d == 0 then $Nothing else $Just 1u32)
  use b <~ $Just (10u32 / d)
  return $Just (a + b)

io run (d: U32): U32 =>
  return case probe d of
    $Nothing => 99
    $Just x => x
"""

ORDER = """
func divide (x: U32): U32 => 10u32 / x

io custom (d: U32): U32 => do divide:
  use _ <~ d
  use value <~ (11u32 % d)
  return value

func ordered (d: U32): Result [U32, U32] => do try:
  use _ <~ (if d == 0 then $Err 10u32 else $Ok d)
  use (x, y) <~ (if d < 2 then $Err 20u32 else $Ok (d, d + 1))
  return $Ok (x + y)

io errors (d: U32): U32 =>
  return case ordered d of
    $Err code => code
    $Ok x => x

func allocating (d: U32): Maybe U32 => do try:
  use a <~ (if d == 0 then $Nothing else $Just 1u32)
  use xs <~ $Just #[10u32 / d, d]
  return $Just (a + xs.length)

io array (d: U32): U32 => Maybe.unwrap_or 99 (allocating d)

func strict (d: U32): Maybe U32 => do try:
  use a <- (if d == 0 then $Nothing else $Just 1u32)
  use b <- $Just (10u32 / d)
  return $Just (a + b)

io sequential (d: U32): U32 => Maybe.unwrap_or 99 (strict d)
"""

RUN = """
const assert = require("node:assert/strict");
const mod = new WebAssembly.Module(require("node:fs").readFileSync(process.argv[1]));
const expected = Number(process.argv[2]);
function check(name, d, result, dispatches = expected) {
  let calls = 0;
  const guest = new WebAssembly.Instance(mod, {
    "squid:par": {dispatch(p) { ++calls; return guest["squid:par_run"](p); }}
  }).exports;
  const run = () => guest[name](d);
  if (result instanceof RegExp) assert.throws(run, result, name);
  else assert.equal(run(), result, name);
  assert.equal(calls, dispatches, name);
}
"""


class DeferredBatches(unittest.TestCase):
    def execute(self, source, enabled, calls, checks):
        with tempfile.TemporaryDirectory() as work:
            entry = Path(work) / "probe.sq"
            entry.write_text(source)
            with ProjectClient(executable=COMPILER, entry=entry, std_root=ROOT / "std",
                               prelude=ROOT / "std/prelude.sq", parallel_dispatch=enabled) as client:
                result = client.build()
                self.assertTrue(result.success, result.diagnostics)
            wasm = entry.with_suffix(".wasm")
            wasm.write_bytes(result.wasm)
            subprocess.run(["node", "-e", RUN + checks, wasm, str(calls)], check=True, timeout=30)

    def test_raw_trap_precedes_adapter_exit(self):
        # The worker descriptor holds up to 32 operands. At 33 the compiler
        # must decline dispatch even when the host supports it.
        for width in (2, 32, 33):
            source = PROBE.replace("  use b", "  use _ <~ $Just d\n" * (width - 2) + "  use b")
            for enabled in (True, False):
                with self.subTest(width=width, enabled=enabled):
                    self.execute(source, enabled, int(enabled and width <= 32), """
                        check("run", 1, 11);
                        check("run", 2, 6);
                        check("run", 0, /divide by zero/);
                    """)

    def test_ordered_adapters_and_patterns(self):
        for enabled in (True, False):
            with self.subTest(enabled=enabled):
                self.execute(ORDER, enabled, int(enabled), """
                    // The second raw operand traps before the first adapter.
                    check("custom", 0, /remainder by zero/);
                    check("custom", 2, 10);
                    // The first failing adapter wins even when discarded.
                    check("errors", 0, 10);
                    check("errors", 1, 20);
                    check("errors", 2, 5);
                    // An allocating operand declines dispatch even in a small batch.
                    check("array", 0, /divide by zero/, 0);
                    check("array", 2, 3, 0);
                    // Strict use still exits before evaluating the division.
                    check("sequential", 0, 99, 0);
                """)
