"""Measure calls to imported functions in modules containing associated types."""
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
        (root / "source.sq").write_text("""type Identity a { item } is trait = { id: a -> item }
const U32.Identity: Identity U32 { item: U32 } = { id: func value => return value }
func make (n: U32): U32 => return n
""")
        entry = root / "main.sq"
        imports = "".join(f'import * as m{i} from "./m{i}"\n' for i in range(24))
        entry.write_text(imports + "io answer (n: U32): U32 => return m0.f0 n\n")
        for size in (32, 128, 256):
            calls = "".join(f"func f{i} n => return make (make (make n))\n" for i in range(size))
            for i in range(24):
                (root / f"m{i}.sq").write_text('import { make } from "./source"\n' + calls)
            measure(entry, binaries, args.pairs, size)


if __name__ == "__main__":
    main()
