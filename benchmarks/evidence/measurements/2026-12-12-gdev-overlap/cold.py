"""Measure fresh Squid sessions with two compilers on the same Gdev inputs."""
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
    s = resource.getrusage(resource.RUSAGE_CHILDREN)
    return (s.ru_utime + s.ru_stime) * 1e6


def measure(binary, root, profile):
    project = gdev_project(root / "gdev", "std", "src/main.sq", binary)
    before = total_cpu()
    start = time.monotonic_ns()
    with ProjectClient(**project, frontend_workers=8, profile_backend=profile, profile_trace=profile) as client:
        b = client.build(timeout_ms=60000)
        elapsed = (time.monotonic_ns() - start) / 1e6
    process = total_cpu() - before
    assert b.success, b.diagnostics
    s = b.stats
    assert s["cachedModules"] == s["sourceLoad"]["reusedSyntaxModules"] == 0
    assert not s.get("artifactHit")
    row = dict(ms=round(elapsed, 3), process=round(process), wasm=sha256(b.wasm).hexdigest(),
               modules=s["freshModules"], sourceBytes=s["sourceBytes"])
    if profile:
        p = s["phaseProfile"]
        c = p["checking"]
        assert c["parallel_retries"] == 0 and c["parallel_worker_jobs"] == s["freshModules"]
        row.update(check=p["phases"]["check"]["us"], backend=p["phases"]["backend"]["us"],
                   cpu=c["parallel_worker_cpu_us"], bodies=s["frontend"]["body_elaborations"],
                   nodes=c["type_nodes"], imports=c["imported_schemes"], requests=c["import_requests"])
    markers = {}
    for line in client._stderr.decode().splitlines():
        key, *values = line.split()
        if key == "SQUID_PROFILE":
            event = json.loads(line.partition(" ")[2])
            if event["kind"] == "end" and event["stage"] in ("direct.lambda_sets", "direct.emit_all"):
                row[event["stage"]] = [event["us"], event["cpu_us"]]
        if key in ("launch", "finished", "accept", "consumed", "joined", "plan"):
            markers.setdefault(key, []).append(list(map(int, values)))
    if markers:
        row["overlap"] = markers
    return row


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--root", type=Path, default=Path(".."))
    parser.add_argument("--pairs", type=int, default=16)
    args = parser.parse_args()
    binaries = {"baseline": args.baseline, "candidate": args.candidate}
    before = digest(args.root)
    print(json.dumps(dict(inputs=before, binaries={
        k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()
    })), flush=True)
    for i in range(args.pairs):
        for profile in (False, True)[::(-1)**(i // 2)]:
            for tag in list(binaries)[::(-1)**(i + int(profile))]:
                row = measure(binaries[tag], args.root, profile)
                print(json.dumps(dict(pair=i, tag=tag, **row)), flush=True)
    after = digest(args.root)
    print(json.dumps(dict(inputs=after)), flush=True)
    assert before == after
