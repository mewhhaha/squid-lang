"""Measure two live windows around a pair of writes with the slice study runners."""
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "2026-12-21-ranges"))
from bench import benchmark


def source(size, variant):
    mid = size // 2
    reads = [f"let left = &xs[..{mid}]", f"let right = &xs[{mid + 2}..]"]
    writes = [f"xs[{mid}] := i + 1", f"xs[{mid + 1}] := i + 2"]
    statements = [*reads, *writes]
    if variant == "copy":
        statements = ["let old = xs.copy", *(r.replace("&xs", "&old") for r in reads), *writes]
    if variant == "reordered":
        statements = [*writes, *reads]
    body = "\n    ".join(statements)
    return f"""io run (n: U32): U32 =>
  let xs: #[{size + 2}; U32] = Array.create {size + 2} n
  let sum = 0u32
  for i in 0..n:
    xs[0] := i
    {body}
    if left.length == 0 or right.length < {mid}: return 0
    sum := self + left[0] + right[{mid - 1}] + xs[{mid}] + xs[{mid + 1}]
  return sum
"""


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        benchmark(Path(directory), source)
