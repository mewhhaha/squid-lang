"""Count consumer methods covered by the worker's prelude index using probe.patch."""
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
    rows = [list(map(int, line.split()[1:])) for line in client._stderr.splitlines()
            if line.startswith(b"BASE ")]
    units, methods, shared, operators = zip(*rows, strict=True)
    assert len(set(units)) == len(rows) == b.stats["freshModules"]
    assert all(0 <= ops <= base <= total for _, total, base, ops in rows)
    print(json.dumps(dict(modules=len(rows), consumers=sum(n > 0 for n in methods),
                          sharing=sum(n > 0 for n in shared), methods=sum(methods),
                          shared_methods=sum(shared), shared_operators=sum(operators),
                          wasm=sha256(b.wasm).hexdigest()), indent=2))


if __name__ == "__main__":
    main()
