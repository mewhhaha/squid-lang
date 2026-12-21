"""Enumerate guarded leaves, replacement prefixes, reads and writes."""
from concurrent.futures import ThreadPoolExecutor
from itertools import product
import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[4]
LEAVES = list(product(("left", "right"), repeat=3))
PREFIXES = [p for depth in range(4) for p in product(("left", "right"), repeat=depth)]
RUN = """
const wasm = require("fs").readFileSync(process.argv[1])
const api = new WebAssembly.Instance(new WebAssembly.Module(wasm)).exports
for (const n of [0, 1, 2, 3, -1]) {
  const expected = (n >>> 0) < 3 ? Number(process.argv[2]) : 0
  if (api.run(n) !== expected || api["squid:finish_invocation"]() !== 0) throw Error(n)
}
"""


def field(path):
    return ".".join(("state", "root", *path))


def tree(path, guarded):
    if len(path) == 3:
        if path == guarded:
            return "#[11u32, 11, 11]"
        return "#[1u32]"
    return "{ " + ", ".join(side + ": " + tree((*path, side), guarded)
                            for side in ("left", "right")) + " }"


def check(pair):
    guard, target = pair
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp) / "tree.sq"
        wasm = src.with_suffix(".wasm")
        passed = 0
        for changed, write, conditional in product(PREFIXES, (False, True), (False, True)):
            update = f"{field(changed)} := {tree(changed, None)}"
            if conditional:
                update = "if n == 2:\n    " + update
            read = f"return {field(target)}[n]"
            expected = 11
            if write:
                read = f"{field(target)}[n] := 17\n  " + read
                expected = 17
            src.write_text(f"""io run (n: U32): U32 =>
  let state = {{ root: {tree((), guard)} }}
  if n >= {field(guard)}.length: return 0
  {update}
  {read}
""")
            result = subprocess.run([sys.argv[1], "build-project", src, wasm,
                                     "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq",
                                     "--require-index-proofs"], capture_output=True)
            case = guard, target, changed, write, conditional
            if guard != target or target[:len(changed)] == changed:
                assert result.returncode and json.loads(result.stdout.splitlines()[0])["code"] == "index_proof_required", (case, result.stdout[:300])
                continue
            assert result.returncode == 0, (case, result.stdout[:500])
            subprocess.run(["node", "-e", RUN, wasm, str(expected)], check=True)
            passed += 1
        return passed


with ThreadPoolExecutor(4) as pool:
    accepted = sum(pool.map(check, product(LEAVES, repeat=2)))
print(f"{accepted} executed, {len(LEAVES)**2 * len(PREFIXES) * 4 - accepted} rejected")
