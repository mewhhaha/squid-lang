"""Reproduce the observed eight-worker module variants and compare their game responses."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from scripts.integration.gdev_project import gdev_project
from scripts.integration.project_client import ProjectClient

HERE = Path(__file__).resolve().parent
REPLAY = HERE.parent / "2026-12-15-loops" / "frames.mjs"


def check(compiler, reference):
    study = json.loads((HERE / "integration.json").read_text())
    assert hashlib.sha256(compiler.read_bytes()).hexdigest() == study["binaries"]["candidate"]
    sets = [{r["wasm"] for r in study["pairs"] if r["tag"] == t} for t in ("baseline", "candidate")]
    assert sets[0] == sets[1]
    expected = json.loads((HERE / "paired.json").read_text())["digest"]
    project = gdev_project(Path("../gdev"), "std", "src/main.sq", compiler)
    seen = {}
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "game.wasm"
        for _ in range(48):
            with ProjectClient(**project, frontend_workers=8) as client:
                result = client.build(timeout_ms=60000)
                assert result.success, result.diagnostics
            sha = hashlib.sha256(result.wasm).hexdigest()
            if sha not in seen:
                path.write_bytes(result.wasm)
                out = subprocess.check_output(["node", "--no-liftoff", REPLAY, reference, path])
                seen[sha] = json.loads(out)["digest"]
                assert seen[sha] == expected
            if sets[0].issubset(seen):
                break
    assert sets[0].issubset(seen), seen.keys()
    return seen


if __name__ == "__main__":
    print(json.dumps(check(Path(sys.argv[1]), Path(sys.argv[2])), indent=2))
