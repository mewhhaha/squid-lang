"""Cross-check two live record slices and two writes against explicit sets."""
from concurrent.futures import ThreadPoolExecutor
from itertools import combinations, product
import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[4]
SLICES = list(combinations(range(4), 2))
SLOTS = list(product(("xs", "ys"), range(3)))
RUN = """
const mod = new WebAssembly.Module(require("fs").readFileSync(process.argv[1]))
const api = new WebAssembly.Instance(mod).exports
if (api.run(1) !== Number(process.argv[2]) || api["squid:finish_invocation"]() !== 0)
  throw Error("wrong result")
"""


def check(case):
    (a, b), (c, d), field = case
    held = {("xs", i) for i in range(a, b)} | {(field, i) for i in range(c, d)}
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp) / "fields.sq"
        wasm = src.with_suffix(".wasm")
        passed = 0
        for first, last in product(SLOTS, repeat=2):
            src.write_text(f"""type State is data = $State {{ xs: #[3; U32], ys: #[3; U32], counter: U32 }}
io run (n: U32): U32 =>
  let state = $State {{ xs: #[n, 2, 3], ys: #[4, 5, 6], counter: 1 }}
  let left = &state.xs[{a}..{b}]
  let right = &state.{field}[{c}..{d}]
  state.{first[0]}[{first[1]}] := 7
  state.counter := 8
  state.{last[0]}[{last[1]}] := state.counter
  if left.length == 0 or right.length == 0: return 0
  return left[0] + right[0] + state.xs[0] + state.xs[1] + state.xs[2] + state.ys[0] + state.ys[1] + state.ys[2]
""")
            result = subprocess.run([sys.argv[1], "build-project", src, wasm,
                                     "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq",
                                     "--require-index-proofs"], capture_output=True)
            if first in held or last in held:
                assert result.returncode and json.loads(result.stdout.splitlines()[0])["code"] == "aliased_update", (case, first, last)
                continue
            assert result.returncode == 0, (case, first, last, result.stdout[:500])
            values = dict(zip(SLOTS, range(1, 7)))
            saved = values["xs", a] + values[field, c]
            values[first], values[last] = 7, 8
            subprocess.run(["node", "-e", RUN, wasm, str(saved + sum(values.values()))], check=True)
            passed += 1
        return passed


with ThreadPoolExecutor(4) as pool:
    accepted = sum(pool.map(check, product(SLICES, SLICES, ("xs", "ys"))))
print(f"{accepted} executed, {2 * len(SLICES)**2 * len(SLOTS)**2 - accepted} rejected")
