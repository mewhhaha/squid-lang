"""Measure Wasm linear memory after one call on a fresh instance of each UI."""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[5]
SOURCE = """import * as keys from "ink/input/keys"
import * as ui from "ink/ui"

io run (n: U32): U32 =>
  let line = $ui.Line { text: @array.fill 1024 65u32, caret: 0 }
  let sum = 0u32
  for i in 0..n:
    let code = if i % 2 == 0 then keys.right else keys.left
    BODY
    sum := self + line.caret
  return sum + line.text[0]
"""
PREVIOUS = """line := case ui.edit line code of
      $Just next => next
      $Nothing => line"""
CURRENT = "(_, line) := ui.edit line code"

MEASURE = """
const fs = require('node:fs')
const modules = process.argv.slice(1).map(path => new WebAssembly.Module(fs.readFileSync(path)))
console.log("moves,result,previous_bytes,current_bytes")
for (const n of [0, 1, 10, 100, 1000, 1001]) {
  const expected = Math.ceil(n / 2) + 65
  const sizes = modules.map(mod => {
    const api = new WebAssembly.Instance(mod).exports
    if (api.run(n) !== expected) throw new Error("incorrect caret or text")
    return api["squid:memory"].buffer.byteLength
  })
  console.log([n, expected, ...sizes].join(","))
}
"""


def build(work, compiler, ink, name, edit):
    path = work / (name + ".sq")
    wasm = path.with_suffix(".wasm")
    path.write_text(SOURCE.replace("BODY", edit))
    subprocess.run([compiler, "build-project", path, wasm, "--std-root", ROOT / "std",
                    "--prelude", ROOT / "std/prelude.sq", "--alias", f"ink/={ink}/lib",
                    "--runtime-index-checks"], check=True, stdout=sys.stderr)
    return wasm


if __name__ == "__main__":
    compiler, previous, current = [Path(arg).resolve() for arg in sys.argv[1:]]
    with tempfile.TemporaryDirectory() as work:
        old = build(Path(work), compiler, previous, "previous", PREVIOUS)
        new = build(Path(work), compiler, current, "current", CURRENT)
        subprocess.run(["node", "-e", MEASURE, old, new], check=True)
