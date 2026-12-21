"""Enumerate nested record slices, writes and ancestor lifetimes."""
from concurrent.futures import ThreadPoolExecutor
from itertools import combinations, permutations, product
import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[4]
SLICES = list(combinations(range(4), 2))
PATHS = ("left.xs", "left.ys", "right.xs")
SLOTS = list(product(PATHS, range(3)))
CHECK = " + ".join(f"state.{field}[{i}] * {weight}"
                   for weight, (field, i) in enumerate(SLOTS, 1))
PREFIX = """type Column is data = $Column { xs: #[3; U32], ys: #[3; U32], counter: U32 }
type State is data = $State { left: Column, right: Column }
io run (n: U32): U32 =>
  let state = $State {
    left: $Column { xs: #[n, 2, 3], ys: #[4, 5, 6], counter: 1 },
    right: $Column { xs: #[7, 8, 9], ys: #[10, 11, 12], counter: 2 }
  }
"""
RUN = """
const fs = require("fs")
for (const [file, expected] of JSON.parse(fs.readFileSync(0, "utf8"))) {
  const api = new WebAssembly.Instance(new WebAssembly.Module(fs.readFileSync(file))).exports
  const actual = api.run(1)
  if (actual !== expected || api["squid:finish_invocation"]() !== 0)
    throw Error(file + " expected " + expected + " got " + actual)
}
"""


def writes(case):
    (p, (a, b)), (q, (c, d)) = case
    held = {(p, i) for i in range(a, b)} | {(q, i) for i in range(c, d)}
    for first, last in product(SLOTS, repeat=2):
        source = PREFIX + f"""  let left = &state.{p}[{a}..{b}]
  let right = &state.{q}[{c}..{d}]
  state.{first[0]}[{first[1]}] := 17
  state.left.counter := 18
  state.{last[0]}[{last[1]}] := state.left.counter
  if left.length == 0 or right.length == 0: return 0
  return left[0] + right[0] + {CHECK}
"""
        values = dict(zip(SLOTS, range(1, len(SLOTS) + 1)))
        saved = values[p, a] + values[q, c]
        values[first], values[last] = 17, 18
        expected = saved + sum(i * v for i, v in enumerate(values.values(), 1))
        yield source, first in held or last in held, expected


def lifetimes(order):
    readers = ["state", "state.left", "&state.left.xs[..1]"]
    uses = ["r0.left.xs[0]", "r1.xs[0]", "r2[0]"]
    prefix = [f"let r{i} = {readers[i]}" for i in order] + ["if r2.length == 0: return 0"]
    for release, boundary, index in product(permutations(order), range(4), range(2)):
        lines = [f"let a{i} = {uses[i]}" for i in release]
        lines.insert(boundary, f"state.left.xs[{index}] := 17")
        lines.append(f"return a0 + a1 + a2 + state.left.xs[{index}]")
        live = set(release[boundary:])
        conflict = bool(live & {0, 1}) or (index == 0 and 2 in live)
        yield PREFIX + text_indent(prefix + lines), conflict, 20


def text_indent(lines):
    return "".join(f"  {line}\n" for line in lines)


def check(programs):
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp) / "nested.sq"
        passed = []
        rejected = 0
        for num, (source, conflict, expected) in enumerate(programs):
            src.write_text(source)
            wasm = Path(tmp) / f"{num}.wasm"
            result = subprocess.run([sys.argv[1], "build-project", src, wasm,
                                     "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq",
                                     "--require-index-proofs"], capture_output=True)
            if conflict:
                assert result.returncode and json.loads(result.stdout.splitlines()[0])["code"] == "aliased_update", source
                rejected += 1
            else:
                assert result.returncode == 0, (source, result.stdout[:500])
                passed.append((str(wasm), expected))
        subprocess.run(["node", "-e", RUN], input=json.dumps(passed), text=True, check=True)
        return len(passed), rejected


with ThreadPoolExecutor(4) as pool:
    for generate, cases in [(lifetimes, permutations(range(3))),
                            (writes, product(product(PATHS, SLICES), repeat=2))]:
        results = list(pool.map(check, map(generate, cases)))
        print(generate.__name__, sum(n for n, _ in results), "executed,",
              sum(n for _, n in results), "rejected", flush=True)
