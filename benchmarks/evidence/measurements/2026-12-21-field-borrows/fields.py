"""Measure two live slices of an owned array field, with a sibling update."""
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "2026-12-21-ranges"))
from bench import benchmark


def source(size, variant):
    mid = size // 2
    reads = [f"let left = &state.xs[..{mid}]", f"let right = &state.xs[{mid + 2}..]"]
    writes = [f"state.xs[{mid}] := i + 1", "state.serial := i",
              f"state.xs[{mid + 1}] := state.serial + 2"]
    statements = [*reads, *writes]
    if variant == "copy":
        statements = ["let old = state.xs.copy", *(r.replace("state.xs", "old") for r in reads), *writes]
    if variant == "reordered":
        statements = [*writes, *reads]
    body = "\n    ".join(statements)
    return f"""type State is data = $State {{ xs: #[{size + 2}; U32], serial: U32 }}

io run (n: U32): U32 =>
  let state = $State {{ xs: Array.create {size + 2} n, serial: n }}
  let sum = 0u32
  for i in 0..n:
    state.xs[0] := i
    {body}
    if left.length == 0 or right.length < {mid}: return 0
    sum := self + left[0] + right[{mid - 1}] + state.xs[{mid}] + state.xs[{mid + 1}]
  return sum
"""


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        benchmark(Path(directory), source)
