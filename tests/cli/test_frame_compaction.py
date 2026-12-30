"""Small survivors of ordinary calls must stay valid across release and rollback."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from support import COMPILER, ROOT


RUN = """
const fs = require('node:fs');
const assert = require('node:assert/strict');
const module_ = new WebAssembly.Module(fs.readFileSync(process.argv[1]));
const guest = new WebAssembly.Instance(module_).exports;
const budget = new WebAssembly.Instance(module_).exports;
const memory = guest['squid:memory'];
const answers = [];
for (let i = 0; i < 2; i++) {
    answers.push(guest.retain(1024) >>> 0, memory.buffer.byteLength / 65536);
    guest['squid:finish_invocation']();
    answers.push(guest.aliases(17) >>> 0);
    guest['squid:finish_invocation']();
    answers.push(budget.full_heap(18) >>> 0);
    budget['squid:finish_invocation']();
}
// One more word doubles the spill class. The original logical trap must remain.
assert.throws(() => budget.full_heap(19), WebAssembly.RuntimeError);
// Measure each side of both cutoffs on a fresh instance.
for (const mode of [0, 1, 2]) {
    const probe = new WebAssembly.Instance(module_).exports;
    assert.equal(probe.boundaries(mode), 8128);
    const pages = probe['squid:memory'].buffer.byteLength / 65536;
    assert.equal(pages <= 4, mode === 1, JSON.stringify({mode, pages}));
}
console.log(JSON.stringify(answers));
"""


class FrameCompaction(unittest.TestCase):
    def test_retained_results(self):
        source = ROOT / "compiler-goose/tests/fixtures/frame_compaction.sq"
        with tempfile.TemporaryDirectory() as tmp:
            module = Path(tmp) / "rows.wasm"
            subprocess.run([COMPILER, "build-project", source, module,
                            "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq",
                            "--runtime-index-checks", "--stack-mb", "1", "--heap-mb", "1"],
                           check=True, stdout=subprocess.PIPE, timeout=60)
            result = subprocess.check_output(["node", "-e", RUN, module], text=True, timeout=30)
        values = json.loads(result)
        for start in (0, 4):
            checksum, pages, aliases, full = values[start:start + 4]
            self.assertEqual(checksum, 523776)
            self.assertEqual(aliases, 7 * 17 + 16)
            self.assertEqual(full, 36)
            if start == 0:  # before the fork can allocate its undo journal
                self.assertLessEqual(pages, 4)

    def test_truncated_result_needs_no_new_allocation(self):
        # The spill fills the heap and the row fills one nonstandard stack
        # chunk. Neither can service a new one-word allocation after rewind.
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "truncated.sq"
            module = source.with_suffix(".wasm")
            source.write_text("""
@[noinline]
func read (xs: #[U32]) -> (i: U32): U32 => xs.at i

@[noinline]
func shrink (n: U32): #[U32] =>
  let scratch = @array.fill 262144 n
  let row = @array.fill 262136 (read scratch 0)
  row := @storage.truncate self 1
  return row

io run (n: U32): U32 =>
  let row = shrink n
  return read row 0
""")
            subprocess.run([COMPILER, "build-project", source, module,
                            "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq",
                            "--runtime-index-checks", "--stack-mb", "1", "--heap-mb", "1"],
                           check=True, stdout=subprocess.PIPE, timeout=60)
            script = """
const m = new WebAssembly.Module(require('node:fs').readFileSync(process.argv[1]));
console.log(new WebAssembly.Instance(m).exports.run(42));
"""
            result = subprocess.check_output(["node", "-e", script, module], text=True, timeout=30)
            self.assertEqual(result.strip(), "42")

    def test_duplicate_owned_result_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "duplicate.sq"
            source.write_text("""
@[noinline]
func pair (i: U32): (#[U32], #[U32]) =>
  let tmp = @array.fill 4096 i
  let row = #[tmp.at (i % 4096)]
  return (row, row)

io run (n: U32): U32 =>
  let (a, b) = pair n
  return (a.at 0) + (b.at 0)
""")
            proc = subprocess.run([COMPILER, "build-project", source, Path(tmp) / "out.wasm",
                                   "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq",
                                   "--runtime-index-checks"], capture_output=True, text=True, timeout=60)
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("result_not_owned", proc.stdout)
