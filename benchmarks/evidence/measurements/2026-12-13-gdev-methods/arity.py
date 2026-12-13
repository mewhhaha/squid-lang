"""Check inference budgets and emitted Wasm around the short function path."""
import argparse
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-12-gdev-literals")
from boundaries import compile_case


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    args = parser.parse_args()
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        entry = root / "main.sq"
        for count in (1, 2, 15, 16, 17):
            params = " -> ".join(f"(x{i}: U32)" for i in range(count))
            inputs = " ".join(["n"] * count)
            (root / "source.sq").write_text(f"""type Identity a {{ item }} is trait = {{ id: a -> item }}
const U32.Identity: Identity U32 {{ item: U32 }} = {{ id: func value => return value }}
func make {params} => return x0
""")
            entry.write_text('import { make } from "./source"\n'
                             f'io answer (n: U32): U32 => return make {inputs}\n')
            lo, hi = 1, 1_000_000
            while lo < hi:
                mid = (lo + hi) // 2
                if compile_case(args.baseline, entry, 1, mid)[0] == "ok":
                    hi = mid
                else:
                    lo = mid + 1
            for limit in (hi - 1, hi, hi + 1):
                expected = compile_case(args.baseline, entry, 1, limit)
                assert expected == compile_case(args.candidate, entry, 1, limit)
                assert (expected[0] == "ok") == (limit >= hi)
            print(count, hi, expected[1])


if __name__ == "__main__":
    main()
