"""Time an extracted Linux x64 package with the same workload as Squid 0.16."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
from runpy import run_path
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[3]))
from scripts.integration.gdev_project import LIGHTING_PRESET, gdev_project, lighting_source
from scripts.integration.project_client import ProjectClient

digest = run_path(str(HERE.parent / "2026-12-12-gdev-declarations/measure.py"))["digest"]
workload = run_path(str(HERE.parent / "2026-12-16-squid-0.16/measure.py"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bundle", type=Path)
    parser.add_argument("--root", type=Path, default=Path(".."),
                        help="Directory containing the Gdev and Ink source snapshots")
    args = parser.parse_args()
    root = args.root.resolve()
    inputs = digest(root)
    compiler = args.bundle / "bin/squidc"
    aot = args.bundle / "bin/wtime-aot"
    project = gdev_project(root / "gdev", "std", "src/main.sq", compiler)
    leaf, original = lighting_source(root / "gdev")
    changed = original.replace(LIGHTING_PRESET, "const proposed = $Look { sun: false,")
    sources = [{leaf: original}, {leaf: changed}]
    controls = []
    for source in (None, sources[1]):
        with ProjectClient(**project, frontend_workers=1) as client:
            result = workload["build"](client, source)
            controls.append(sha256(result.wasm).hexdigest())
    if controls[0] == controls[1]:
        raise RuntimeError("The lighting edit did not change the module")
    sessions = [workload["retained"](project, sources, controls) for _ in range(4)]
    builds = [workload["fresh"](project, aot) for _ in range(11)]
    if inputs != digest(root):
        raise RuntimeError("Project inputs changed during measurement")
    print(json.dumps(dict(commit=(args.bundle / "source-commit").read_text().strip(),
                          compiler=sha256(compiler.read_bytes()).hexdigest(),
                          aot=sha256(aot.read_bytes()).hexdigest(), inputs=inputs,
                          controls=controls, sessions=sessions, fresh=builds), indent=2))


if __name__ == "__main__":
    main()
