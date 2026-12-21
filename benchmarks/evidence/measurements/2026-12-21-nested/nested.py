"""Measure two live slices of a nested array field, with a sibling update."""
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "2026-12-21-ranges"))
from bench import benchmark


def source(size, variant):
    mid = size // 2
    reads = [f"let left = &state.table.xs[..{mid}]", f"let right = &state.table.xs[{mid + 2}..]"]
    writes = [f"state.table.xs[{mid}] := i + 1", "state.table.serial := i",
              f"state.table.xs[{mid + 1}] := state.table.serial + 2"]
    statements = [*reads, *writes]
    if variant == "copy":
        statements = ["let old = state.table.xs.copy", *(r.replace("state.table.xs", "old") for r in reads), *writes]
    if variant == "reordered":
        statements = [*writes, *reads]
    body = "\n    ".join(statements)
    return f"""type Column is data = $Column {{ xs: #[{size + 2}; U32], serial: U32 }}
type State is data = $State {{ table: Column }}

io run (n: U32): U32 =>
  let state = $State {{ table: $Column {{ xs: Array.create {size + 2} n, serial: n }} }}
  let sum = 0u32
  for i in 0..n:
    state.table.xs[0] := i
    {body}
    if left.length == 0 or right.length < {mid}: return 0
    sum := self + left[0] + right[{mid - 1}] + state.table.xs[{mid}] + state.table.xs[{mid + 1}]
  return sum
"""


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        benchmark(Path(directory), source)
