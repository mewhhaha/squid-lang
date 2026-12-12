"""Measure two Squid release executables on a sibling Gdev and Ink pair."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import time

from scripts.integration.gdev_project import gdev_project
from scripts.integration.project_client import ProjectClient


def digest(root):
    # Keep path spelling consistent with the earlier cold checker measurements.
    result = sha256()
    paths = [root / "gdev/pen.json"]
    for folder in ("gdev/devtools", "gdev/pen", "gdev/src", "ink/lib", "std"):
        base = Path("std") if folder == "std" else root / folder
        paths.extend(p for p in sorted(base.rglob("*")) if p.is_file())
    for path in paths:
        name = path if path.is_relative_to("std") else Path("..") / path.relative_to(root)
        result.update(str(name).encode())
        result.update(sha256(path.read_bytes()).digest())
    return result.hexdigest()


def measure(root, compiler, profile):
    project = gdev_project(root / "gdev", "std", "src/main.sq", compiler)
    start = time.monotonic_ns()
    with ProjectClient(**project, frontend_workers=8, profile_backend=profile) as client:
        build = client.build(timeout_ms=60000)
        elapsed = (time.monotonic_ns() - start) / 1e6
        assert build.success, build.diagnostics
        stats = build.stats
        assert not stats.get("artifactHit") and stats["cachedModules"] == 0
        assert stats["sourceLoad"]["reusedSyntaxModules"] == 0
        row = dict(ms=round(elapsed, 3), wasm=sha256(build.wasm).hexdigest(),
                   modules=stats["freshModules"], sourceBytes=stats["sourceBytes"])
        if profile:
            p = stats["phaseProfile"]
            c = p["checking"]
            assert c["parallel_retries"] == 0 and c["parallel_worker_jobs"] == row["modules"]
            assert c["parallel_worker_processes"] == 8
            row.update(check=p["phases"]["check"]["us"], cpu=c["parallel_worker_cpu_us"],
                       backend=p["phases"]["backend"]["us"], imports=c["imported_schemes"],
                       nodes=c["type_nodes"], replyBytes=c["parallel_worker_reply_bytes"],
                       bodies=stats["frontend"]["body_elaborations"])
            for counter in ("batches", "reads", "waits"):
                row[counter] = c.get("parallel_declaration_" + counter, 0)
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--root", type=Path, default=Path(".."))
    parser.add_argument("--pairs", type=int, default=24)
    args = parser.parse_args()
    binaries = {"baseline": args.baseline, "candidate": args.candidate}
    before = digest(args.root)
    print(json.dumps(dict(inputs=before, binaries={
        k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()
    })), flush=True)
    for i in range(args.pairs):
        for profile in (False, True)[::(-1)**(i // 2)]:
            for tag in list(binaries)[::(-1)**(i + int(profile))]:
                result = measure(args.root, binaries[tag], profile)
                print(json.dumps(dict(pair=i, tag=tag, **result)), flush=True)
    after = digest(args.root)
    print(json.dumps(dict(inputs=after)), flush=True)
    assert before == after, "project changed during measurement"


if __name__ == "__main__":
    main()
