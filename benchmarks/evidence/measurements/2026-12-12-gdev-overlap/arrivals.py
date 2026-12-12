"""Measure Core availability for eventual direct-backend instances."""
import argparse
from hashlib import sha256
import json
from pathlib import Path

from cold import digest, gdev_project, ProjectClient


class TraceClient(ProjectClient):
    def _collect_stderr(self):
        # The default client keeps only the last 64 KiB of the trace.
        self._stderr = self._child.stderr.read()


def summarize(lines):
    ready = {}
    instances = []
    jobs = []
    stages = {}
    phases = {}
    for line in lines:
        kind, *data = line.split()
        if kind == "start":
            start, entry = map(int, data)
        elif kind == "joined":
            end = int(data[0])
        elif kind == "core":
            ready[int(data[0])] = int(data[1])
        elif kind == "job":
            jobs.append(tuple(map(int, data)))
        elif kind == "inst":
            instances.append(tuple(map(int, data)))
        elif kind == "ls":
            stages[data[0]] = int(data[1])
        elif kind == "SQUID_PROFILE":
            event = json.loads(line.partition(" ")[2])
            if event["kind"] == "end":
                phases[event["stage"]] = event["us"]
    stages_us = {a: (stages[b] - stages[a]) // 1000 for a, b in zip(stages, list(stages)[1:])}
    points = {}
    for percent in (25, 50, 75, 90):
        cut = start + (end - start) * percent // 100
        # Compiler-created instances without a source unit count as late.
        points[percent] = dict(
            modules=sum(t <= cut for t in ready.values()),
            both=sum(max(ready.get(i[0], end), ready.get(i[5], end)) <= cut for i in instances),
            bodyCpuUs=sum(j[5] for j in jobs if ready.get(j[0], end) <= cut) // 1000,
        )
    return dict(checkUs=(end - start) // 1000, entryLeadUs=(end - ready[entry]) // 1000,
                entryLast=ready[entry] == max(ready.values()), modules=len(ready),
                instances=len(instances), jobs=len(jobs), jobCpuUs=sum(j[5] for j in jobs) // 1000,
                points=points, lambdaCpuUs=stages_us, elapsedUs=phases)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--root", type=Path, default=Path(".."))
    parser.add_argument("--runs", type=int, default=6)
    args = parser.parse_args()
    before = digest(args.root)
    print(json.dumps(dict(inputs=before, compiler=sha256(args.compiler.read_bytes()).hexdigest())))
    for _ in range(args.runs):
        project = gdev_project(args.root / "gdev", "std", "src/main.sq", args.compiler)
        with TraceClient(**project, frontend_workers=8, profile_backend=True, profile_trace=True) as c:
            b = c.build(timeout_ms=60000)
        assert b.success and b.stats["cachedModules"] == 0
        assert b.stats["phaseProfile"]["checking"]["parallel_retries"] == 0
        row = summarize(c._stderr.decode().splitlines())
        assert row["modules"] == b.stats["freshModules"]
        print(json.dumps(dict(wasm=sha256(b.wasm).hexdigest(), **row)))
    assert digest(args.root) == before


if __name__ == "__main__":
    main()
