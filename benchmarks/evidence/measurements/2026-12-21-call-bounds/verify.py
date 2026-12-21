"""Exercise every guarded leaf and replacement prefix across a call."""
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
  let expected = 0
  if ((n >>> 0) < 3) expected = 11 + n
  if (expected && process.argv[2] === "True") expected = 13
  if (api.run(n) !== expected || api["squid:finish_invocation"]() !== 0) throw Error(n)
}
"""


def field(path):
    return ".".join(("state", "root", *path))


def tree(path, guarded, other="#[1u32]"):
    if len(path) == 3:
        if path == guarded:
            return "#[11u32, 12, 13]"
        return other
    return "{ " + ", ".join(side + ": " + tree((*path, side), guarded, other)
                            for side in ("left", "right")) + " }"


def check(pair):
    guard, target = pair
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp) / "tree.sq"
        wasm = src.with_suffix(".wasm")
        passed = 0
        for changed, via_helper, conditional in product(PREFIXES, (False, True), (False, True)):
            update = f"{field(changed)} := {tree(changed, None)}"
            if conditional:
                update = "if n == 2:\n    " + update
            read = field(target).replace("state", "next") + "[n]"
            test = f"n >= {field(guard)}.length"
            helper = ""
            if via_helper:
                helper = f"func third state: U32 => {field(target)}[2]"
                test = f"n >= 3 or {field(guard)}.length < 3"
                read = "third next"
            src.write_text(f"""type State = {{ root: {tree((), None, '#[U32]')} }}
{helper}
func change (state: own State) -> (n: U32) =>
  {update}
  return state
func inspect (state: own State) -> (n: U32): U32 =>
  if {test}: return 0
  let next = change state n
  return {read}
io run (n: U32): U32 => inspect {{ root: {tree((), guard)} }} n
""")
            result = subprocess.run([sys.argv[1], "build-project", src, wasm,
                                     "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq",
                                     "--require-index-proofs"], capture_output=True)
            case = guard, target, changed, via_helper, conditional
            if guard != target or target[:len(changed)] == changed:
                assert result.returncode and json.loads(result.stdout.splitlines()[0])["code"] in (
                    "index_proof_required", "array_bounds"), (case, result.stdout[:300])
                continue
            assert result.returncode == 0, (case, result.stdout[:500])
            subprocess.run(["node", "-e", RUN, wasm, str(via_helper)], check=True)
            passed += 1
        return passed


with ThreadPoolExecutor(4) as pool:
    accepted = sum(pool.map(check, product(LEAVES, repeat=2)))
print(f"{accepted} executed, {len(LEAVES)**2 * len(PREFIXES) * 4 - accepted} rejected")
