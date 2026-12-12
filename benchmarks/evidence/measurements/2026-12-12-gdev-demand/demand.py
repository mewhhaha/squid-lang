"""Measure concrete requests, retries and their per-job CPU cost on Gdev."""
import argparse
from collections import defaultdict
from hashlib import sha256
import json
from pathlib import Path
import sys

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-12-gdev-overlap")
from arrivals import TraceClient, digest, gdev_project


def summarize(lines):
    fields = defaultdict(list)
    for line in lines:
        words = line.split()
        if not words:
            continue
        kind = words[0]
        if kind == "core":
            words = words[:4]
        if kind in ("core", "start", "joined", "request", "scan", "final", "reply", "redo", "failed"):
            fields[kind].append(tuple(map(int, words[1:])))
    start, entry = fields["start"][0]
    end = fields["joined"][0][0]
    ready = {unit: when for unit, when, _ in fields["core"]}
    # A direct Core call can name an ordinary instance without additional
    # context. Only compare exact interned type IDs within this same build.
    final = {i: (unit, binding, ty)
             for i, unit, binding, ty, kind, parent, evidence, site, deps in fields["final"]
             if kind == parent == evidence == 0}
    requests = {}
    for site, unit, binding, ty in fields["request"]:
        key = unit, binding, ty
        requests[key] = min(requests.get(key, end), max(ready[site], ready[unit]))
    replies = {i: ns for i, ns, *_ in fields["reply"]}
    leaves = {i for i, ns, deps, events, *_ in fields["reply"] if deps == events == 0}
    retries = dict(fields["redo"])
    assert len(fields["reply"]) == len(replies)
    assert retries.keys() == {r[0] for r in fields["failed"]}
    timeline = {}
    for percent in (25, 50, 75, 90, 100):
        cut = start + (end - start) * percent // 100
        available = {k for k, when in requests.items() if when <= cut}
        matches = {i for i, key in final.items() if key in available}
        timeline[percent] = dict(requests=len(available), matched=len(matches),
                                 replyUs=sum(replies.get(i, 0) for i in matches) // 1000,
                                 leaves=len(matches & leaves),
                                 leafUs=sum(replies[i] for i in matches & leaves) // 1000)
    failures = defaultdict(lambda: dict(jobs=0, failedNs=0, serialNs=0))
    for i, ns, first, reason, readonly, diagnostic in fields["failed"]:
        # Prefer the first abort, even if a later request added a reason.
        cause = {20558: "staged", 110329: "lambda"}.get(first, f"reason{reason}")
        group = failures[cause]
        group["jobs"] += 1
        group["failedNs"] += ns
        group["serialNs"] += retries[i]
    count, scan_ns = fields["scan"][0]
    return dict(modules=len(ready), checkUs=(end-start)//1000, entryLeadUs=(end-ready[entry])//1000,
                final=len(fields["final"]), contextFree=len(final), scanned=count,
                concrete=len(fields["request"]), scanUs=scan_ns//1000, timeline=timeline,
                replies=len(replies), replyUs=sum(replies.values())//1000,
                retries=len(retries), serialUs=sum(retries.values())//1000, failures=failures)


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
