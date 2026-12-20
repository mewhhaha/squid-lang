"""Measure formatter and diagnostic differences without rewriting a checkout."""
from collections import Counter
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
GOOSE = ROOT / "build/squid"
REFERENCE = ROOT / "tools/squid-cli/target/release/squid"


def run(exe, *args, data=b""):
    return subprocess.check_output([exe, *args], input=data, cwd=ROOT, timeout=60)


def findings(exe, paths):
    return json.loads(run(exe, "lint", "--json", *paths))


def main():
    paths = sys.argv[1:] or ["examples", "std", "tests/lang", "tests/std"]
    old = findings(REFERENCE, paths)
    new = findings(GOOSE, paths)
    if old != new:
        rust = Counter(tuple(sorted(entry.items())) for entry in old)
        goose = Counter(tuple(sorted(entry.items())) for entry in new)
        for group, delta in [("Goose only", goose-rust), ("Rust only", rust-goose)]:
            print(group, delta.total(), Counter(dict(entry)["code"] for entry in delta.elements()))
        if rust == goose:
            raise SystemExit("Lint diagnostic order differs")
        raise SystemExit("Lint diagnostics differ")
    print(f"Matching lint diagnostics including messages and order: {len(new)}/{len(old)}")
    total = 0
    different = []
    unstable = []
    for path in paths:
        base = ROOT / path
        files = [base] if base.is_file() else sorted(base.rglob("*.sq"))
        for file in files:
            before = file.read_bytes()
            result = run(GOOSE, "fmt", "--stdin", data=before)
            total += 1
            if run(GOOSE, "fmt", "--stdin", data=result) != result:
                unstable.append(file)
            if result != run(REFERENCE, "fmt", "--stdin", data=before):
                different.append(file)
    print(f"Identical formatting: {total-len(different)}/{total}. Stable second pass: {total-len(unstable)}/{total}.")
    if different:
        raise SystemExit(f"Formatting differs in {different}")
    if unstable:
        raise SystemExit(f"Unstable formatting in {unstable}")


if __name__ == "__main__":
    main()
