"""Interleave fresh Gdev builds and keep loader profiling separate from elapsed time."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import resource
import sys
import time

from scripts.integration.gdev_project import gdev_project
from scripts.integration.project_client import ProjectClient

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-12-gdev-declarations")
from measure import digest


def total_cpu():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return usage.ru_utime + usage.ru_stime


def measure(binary, root, profile, cpu):
    project = gdev_project(root / "gdev", "std", "src/main.sq", binary)
    if cpu:
        before = total_cpu()
    start = time.monotonic_ns()
    with ProjectClient(**project, frontend_workers=8, profile_backend=profile) as client:
        build = client.build(timeout_ms=60000)
        elapsed = (time.monotonic_ns() - start) / 1e6
    assert build.success and build.wasm, build.diagnostics
    stats = build.stats
    assert stats["cachedModules"] == stats["sourceLoad"]["reusedSyntaxModules"] == 0
    assert not stats.get("artifactHit")
    row = dict(ms=round(elapsed, 3), wasm=sha256(build.wasm).hexdigest(),
               modules=stats["freshModules"], sourceBytes=stats["sourceBytes"])
    if cpu:
        row["cpu_ms"] = round((total_cpu() - before) * 1000, 3)
    if profile:
        phases = stats["phaseProfile"]["phases"]
        checking = stats["phaseProfile"]["checking"]
        assert checking["parallel_worker_jobs"] == row["modules"]
        assert not checking["parallel_retries"]
        row.update(load_us=phases["load"]["us"], load_kib=phases["load"]["rss_growth_kib"],
                   check_us=phases["check"]["us"], worker_us=checking["parallel_worker_cpu_us"],
                   backend_us=phases["backend"]["us"])
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--root", type=Path, default=Path(".."))
    parser.add_argument("--pairs", type=int, default=32)
    parser.add_argument("--cpu", action="store_true", help="only run plain pairs and record process tree CPU")
    args = parser.parse_args()
    binaries = dict(baseline=args.baseline, candidate=args.candidate)
    before = digest(args.root)
    hashes = {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    print(json.dumps(dict(inputs=before, binaries=hashes)), flush=True)
    profiles = (False,) if args.cpu else (False, True)
    for pair in range(args.pairs):
        for profile in profiles[::(-1)**(pair // 2)]:
            for tag in list(binaries)[::(-1)**(pair + int(profile))]:
                row = measure(binaries[tag], args.root, profile, args.cpu)
                print(json.dumps(dict(pair=pair, tag=tag, **row)), flush=True)
    after = digest(args.root)
    print(json.dumps(dict(inputs=after)), flush=True)
    assert before == after
    assert hashes == {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}


if __name__ == "__main__":
    main()
