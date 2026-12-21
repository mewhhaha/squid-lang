"""Interleave three release compilers on fresh, unshared Ink builds."""
import argparse
import csv
from itertools import permutations
from pathlib import Path
import sys
import tempfile

measurements = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(measurements / "2026-12-21-shared"))
from measure import cpu_us
from survey import INK, ROOT, command, digest, run

ENTRIES = ("examples/cinematic.sq", "tests/hardening.sq", "tests/physics.sq",
           "tests/prepared-physics.sq", "examples/d2_lighting.sq")


def compare(compilers, rounds, work, start=0, entries=ENTRIES):
    orders = list(permutations(compilers))
    fields = ("wall_us", "load_us", "check_us", "emit_us", "wasm")
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["round", "entry", "compiler", "cpu_us", *fields])
    expected = {}
    for label, compiler in compilers.items():
        print(label, digest(compiler), file=sys.stderr)
    for r in range(start, start + rounds):
        for i, entry in enumerate(entries):
            mode = "build"
            if entry.startswith("tests/"):
                mode = "test"
            for label in orders[(r + i) % len(orders)]:
                cmd = command(compilers[label], INK / entry, mode, work)
                cpu_start = cpu_us()
                row, stats, _ = run(cmd)
                cpu = cpu_us() - cpu_start
                if not row["wasm"] or stats["shared_modules"]:
                    raise RuntimeError((entry, label, row))
                # The historical compiler predates the new bounds proofs.
                if label != "historical" and row["wasm"] != expected.setdefault(entry, row["wasm"]):
                    raise RuntimeError(f"Wasm mismatch for {entry} on {label}")
                writer.writerow([r, entry, label, cpu, *(row[field] for field in fields)])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("historical", type=Path)
    parser.add_argument("before", type=Path)
    parser.add_argument("--after", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--rounds", type=int, default=18)
    parser.add_argument("--targets-only", action="store_true")
    parser.add_argument("--start", type=int, default=0)
    args = parser.parse_args()
    entries = ENTRIES
    if args.targets_only:
        entries = entries[:2]
    with tempfile.TemporaryDirectory() as work:
        compare(dict(historical=args.historical, before=args.before, after=args.after),
                args.rounds, Path(work), args.start, entries)
