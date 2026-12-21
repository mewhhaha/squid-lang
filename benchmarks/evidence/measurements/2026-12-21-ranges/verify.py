"""Check every pair of U32 comparisons in two common slice guards."""
import itertools
import json
import operator
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[4]
TEMPLATE = (ROOT / "compiler-goose/tests/fixtures/ownership_ranges.sq").read_text()
TEMPLATE = TEMPLATE.replace("edit 1 3 n", "edit (n >> 6) ((n >> 3) & 7) (n & 7)")
OPS = {"<": operator.lt, "<=": operator.le, ">": operator.gt,
       ">=": operator.ge, "==": operator.eq, "!=": operator.ne}
RUN = """
const mod = new WebAssembly.Module(require("fs").readFileSync(process.argv[1]))
const api = new WebAssembly.Instance(mod).exports
for (const [n, expected] of JSON.parse(process.argv[2])) {
  if (api.run(n) !== expected || api["squid:finish_invocation"]() !== 0)
    throw Error("wrong result for " + n)
}
"""


def verify(work, a, b, invert):
    condition = f"i {a} lo and i {b} hi"
    if invert:
        condition = f"not (i {a} lo or i {b} hi)"
    cases = []
    safe = True
    for lo, hi in itertools.combinations(range(5), 2):
        for i in range(4):
            left = OPS[a](i, lo)
            right = OPS[b](i, hi)
            exits = left and right
            if invert:
                exits = not (left or right)
            value = 1
            if not exits:
                safe &= not (lo <= i < hi)
                value = 32 + lo
            cases.append([(lo << 6) | (hi << 3) | i, value])
    path = work / "test.sq"
    wasm = path.with_suffix(".wasm")
    path.write_text(TEMPLATE.replace("i >= lo and i < hi", condition))
    result = subprocess.run([sys.argv[1], "build-project", path, wasm,
                             "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq",
                             "--require-index-proofs"], capture_output=True)
    if safe:
        assert result.returncode == 0, (condition, result.stdout)
        subprocess.run(["node", "-e", RUN, wasm, json.dumps(cases)], check=True)
    else:
        assert result.returncode and json.loads(result.stdout.splitlines()[0])["code"] == "aliased_update", condition
    return safe


with tempfile.TemporaryDirectory() as directory:
    accepted = sum(verify(Path(directory), *args)
                   for args in itertools.product(OPS, OPS, (False, True)))
    print(f"{accepted} accepted, {accepted * 40} invocations checked, {72 - accepted} rejected")
