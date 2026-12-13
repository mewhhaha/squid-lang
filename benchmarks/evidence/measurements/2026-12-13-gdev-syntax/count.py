"""Count inspected names on the reference compiler with probe.patch."""
import argparse
from hashlib import sha256
import json
from pathlib import Path

from scripts.integration.gdev_project import gdev_project
from scripts.integration.project_client import ProjectClient


class ScanClient(ProjectClient):
    def _collect_stderr(self):
        # The client's rolling diagnostic buffer can discard early counts.
        self._stderr = self._child.stderr.read()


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
    scans = [list(map(int, line.split()[1:])) for line in client._stderr.splitlines()
             if line.startswith(b"SCAN ")]
    old, new = map(sum, zip(*scans, strict=True))
    print(json.dumps(dict(modules=b.stats["freshModules"], calls=len(scans),
                          before=old, after=new, wasm=sha256(b.wasm).hexdigest())))


if __name__ == "__main__":
    main()
