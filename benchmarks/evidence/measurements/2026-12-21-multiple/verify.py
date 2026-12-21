"""Enumerate two simultaneous slices and two writes to a four-element owner."""
from concurrent.futures import ThreadPoolExecutor
from itertools import combinations, product
import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[4]
SLICES = [(a, b, f"{a}..{b}") for a, b in combinations(range(5), 2)]
SLICES.extend((a, 4, f"{a}..") for a in range(4))
RUN = """
const mod = new WebAssembly.Module(require("fs").readFileSync(process.argv[1]))
const api = new WebAssembly.Instance(mod).exports
if (api.run(1) !== Number(process.argv[2]) || api["squid:finish_invocation"]() !== 0)
  throw Error("wrong result")
"""


def check(pair):
    (a, b, left), (c, d, right) = pair
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp) / "two.sq"
        wasm = src.with_suffix(".wasm")
        passed = 0
        for i, j in product(range(4), repeat=2):
            src.write_text(f"""io run (n: U32): U32 =>
  let xs = #[n, 2, 3, 4]
  let left = &xs[{left}]
  let right = &xs[{right}]
  xs[{i}] := 5
  xs[{j}] := 6
  if left.length == 0 or right.length == 0: return 0
  return left[0] + right[0] + xs[0] + xs[1] + xs[2] + xs[3]
""")
            result = subprocess.run([sys.argv[1], "build-project", src, wasm,
                                     "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq",
                                     "--require-index-proofs"], capture_output=True)
            if any(a <= k < b or c <= k < d for k in (i, j)):
                assert result.returncode and json.loads(result.stdout.splitlines()[0])["code"] == "aliased_update", (pair, i, j)
                continue
            assert result.returncode == 0, (pair, i, j, result.stdout[:500])
            xs = [1, 2, 3, 4]
            xs[i], xs[j] = 5, 6
            expected = sum(xs) + a + c + 2
            subprocess.run(["node", "-e", RUN, wasm, str(expected)], check=True)
            passed += 1
        return passed


with ThreadPoolExecutor(4) as pool:
    accepted = sum(pool.map(check, product(SLICES, repeat=2)))
print(f"{accepted} executed, {len(SLICES)**2 * 16 - accepted} rejected")
