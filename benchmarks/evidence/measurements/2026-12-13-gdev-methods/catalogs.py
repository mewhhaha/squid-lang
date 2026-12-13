"""Count method imports on the reference compiler with probe.patch."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import sys

from scripts.integration.gdev_project import gdev_project

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-13-gdev-syntax")
from count import ScanClient


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--root", type=Path, default=Path(".."))
    args = parser.parse_args()
    project = gdev_project(args.root / "gdev", "std", "src/main.sq", args.compiler.resolve())
    with ScanClient(**project, frontend_workers=8, profile_backend=True) as client:
        b = client.build(timeout_ms=60000)
    assert b.success, b.diagnostics
    assert b.stats["phaseProfile"]["checking"]["parallel_retries"] == 0
    catalogs = [list(map(int, line.split()[1:])) for line in client._stderr.splitlines()
                if line.startswith(b"CAT ")]
    names = ("incoming", "forwarded", "prefix", "same_position", "added",
             "nominals", "new_nominals", "impls", "new_impls", "prior_size")
    totals = dict(zip(names, map(sum, zip(*catalogs, strict=True)), strict=True))
    assert totals["prefix"] <= totals["same_position"] <= totals["forwarded"] <= totals["incoming"]
    print(json.dumps(dict(modules=b.stats["freshModules"], catalogs=len(catalogs),
                          whole_matches=sum(row[0] == row[2] > 0 for row in catalogs),
                          **totals, wasm=sha256(b.wasm).hexdigest()), indent=2))


if __name__ == "__main__":
    main()
