"""Measure checker CPU as the number of unannotated helpers grows."""
import argparse
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-12-gdev-literals")
from focused import measure


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--pairs", type=int, default=8)
    args = parser.parse_args()
    binaries = dict(baseline=args.baseline, candidate=args.candidate)
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        # Ensure the parallel worker CPU counter is available at every size.
        imports = ""
        for i in range(16):
            (root / f"x{i}.sq").write_text("func id (n: U32) => return n\n")
            imports += f'import {{ id as x{i} }} from "./x{i}"\n'
        entry = root / "main.sq"
        entry.write_text(imports + "io answer (n: U32): U32 => return x0 n\n")
        for size in (400, 800, 1600, 3200):
            helpers = "".join(f"func helper{i} (n: U32) => return @u32.add n n\n" for i in range(size))
            (root / "x0.sq").write_text(helpers + "func id (n: U32) => return helper0 n\n")
            measure(entry, binaries, args.pairs, size)


if __name__ == "__main__":
    main()
