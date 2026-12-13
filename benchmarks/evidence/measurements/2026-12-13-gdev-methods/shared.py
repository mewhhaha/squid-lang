"""Measure how checker CPU scales with shared imports in a fixed-size graph."""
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
    options = dict(prelude=str(Path("std/prelude.sq").resolve()), std_root=str(Path("std").resolve()))
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        width = 64
        entry = root / "main.sq"
        imports = ""
        for i in range(width):
            (root / f"leaf{i}.sq").write_text("func read (x: U32) => return x + 1\n")
            imports += f'import * as m{i} from "./m{i}"\n'
        entry.write_text(imports + "io answer (n: U32): U32 => return m0.read n\n")
        for fan_in in (1, 8, 32, 64):
            for i in range(width):
                leaves = "".join(f'import * as leaf{j} from "./leaf{(i+j) % width}"\n'
                                 for j in range(fan_in))
                (root / f"m{i}.sq").write_text(leaves + "func read (n: U32) => return leaf0.read n\n")
            measure(entry, binaries, args.pairs, fan_in, **options)


if __name__ == "__main__":
    main()
