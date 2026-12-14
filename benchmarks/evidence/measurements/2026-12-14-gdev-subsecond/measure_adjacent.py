"""Run an adjacent alternating 8-worker cold Gdev comparison between 0.12.1 and candidate."""
import argparse
from hashlib import sha256
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-14-gdev-subsecond")
from measure_subsecond import config, digest, measure_with_size, record


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("v0121", type=Path, help="local release build of 0.12.1 (44ff69a8)")
    parser.add_argument("cand", type=Path, help="December 14 candidate release build")
    parser.add_argument("--root", type=Path, default=Path(".."))
    parser.add_argument("--pairs", type=int, default=24)
    args = parser.parse_args()

    binaries = dict(v0121=args.v0121, cand=args.cand)
    inputs = digest(args.root)
    hashes = {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    record(inputs=inputs, binaries=hashes)

    with TemporaryDirectory() as tmp:
        cases = {tag: (config(args.root, compiler), None) for tag, compiler in binaries.items()}
        for pair in range(args.pairs):
            for tag in ("v0121", "cand")[::(-1 if pair % 2 else 1)]:
                wasm = Path(tmp) / f"{tag}.wasm" if pair == 0 else None
                row = measure_with_size(*cases[tag], wasm)
                record(pair=pair, tag=tag, **row)

    assert inputs == digest(args.root)
    assert hashes == {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    record(inputs=inputs)


if __name__ == "__main__":
    main()
