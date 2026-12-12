"""Interleave joined and ordinary cold builds with the same compiler binary."""

import argparse
from hashlib import sha256
import json
from pathlib import Path
import shlex
import sys
import tempfile
import time

from scripts.integration.gdev_project import gdev_project
from scripts.integration.project_client import ProjectClient

sys.path.insert(0, str(Path("benchmarks/evidence/measurements/2026-12-12-gdev-declarations")))
from measure import digest

FIELDS = {
    "P": "roots leftBytes rightBytes commonBytes planCpu",
    "R": "childInferred childLowered childCpu finishCpu lowerCpu writeCpu packetBytes childWall",
    "L": "common left right leftCpu leftWall readCpu adoptCpu joinedWall",
    "M": "elaborations bodies mergeCpu totalWall",
}


def trace(messages):
    parts = {}
    units = {}
    for line in messages.decode().splitlines():
        code, unit, *fields = line.split()
        if code == "T":
            assert int(unit) not in units
            units[int(unit)] = dict(zip(("checked", "published", "workerCpu", "start", "end"),
                                        map(int, fields), strict=True))
            continue
        record = parts.setdefault(int(unit), {})
        record.update(zip(FIELDS[code].split(), map(int, fields), strict=True))
    for unit, item in parts.items():
        assert item["childInferred"] == item["right"]
        assert item["childLowered"] == item["right"] + item["common"]
        assert item["bodies"] == item["elaborations"] == item["roots"]
        units[unit]["workerCpu"] += sum(item[k] for k in CHILD_CPU)
    return parts, units


CHILD_CPU = ("childCpu", "finishCpu", "lowerCpu", "writeCpu")


def sample(root, compiler, profile, joined, out):
    project = gdev_project(root / "gdev", "std", "src/main.sq", compiler)
    start = time.monotonic_ns()
    with ProjectClient(**project, frontend_workers=8, profile_backend=profile) as client:
        result = client.build(timeout_ms=60000)
        elapsed = time.monotonic_ns() - start
        assert result.success, result.diagnostics
        stats = result.stats
        assert not stats.get("artifactHit") and stats["cachedModules"] == 0
        assert stats["sourceLoad"]["reusedSyntaxModules"] == 0
    wasm = sha256(result.wasm).hexdigest()
    if out and not (out / wasm).exists():
        (out / wasm).write_bytes(result.wasm)
    parts, units = trace(client._stderr)
    assert bool(parts) == joined, client._stderr
    row = dict(tag="candidate" if joined else "baseline", ms=round(elapsed / 1e6, 3),
               modules=stats["freshModules"], sourceBytes=stats["sourceBytes"],
               wasm=wasm, lowerings=stats["frontend"]["body_lowerings"],
               bodies=stats["frontend"]["body_elaborations"], units=units)
    if profile:
        counts = stats["phaseProfile"]["checking"]
        assert counts["parallel_retries"] == 0
        assert counts["parallel_worker_jobs"] == stats["freshModules"]
        assert counts["parallel_worker_processes"] == 8
        child = sum(part[k] for part in parts.values() for k in CHILD_CPU)
        row.update(check=stats["phaseProfile"]["phases"]["check"]["us"],
                   backend=stats["phaseProfile"]["phases"]["backend"]["us"],
                   cpu=counts["parallel_worker_cpu_us"] + child // 1000,
                   imports=stats["frontend"]["imported_schemes"], parts=parts)
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--root", type=Path, default=Path(".."))
    parser.add_argument("--pairs", type=int, default=16)
    parser.add_argument("--out", type=Path)
    options = parser.parse_args()
    inputs = digest(options.root)
    print(json.dumps(dict(inputs=inputs, compiler=sha256(options.compiler.read_bytes()).hexdigest())))
    if options.out:
        options.out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        binary = Path(tmp) / "squidc"
        for pair in range(options.pairs):
            for profile in (False, True)[::(-1)**(pair // 2)]:
                for joined in (False, True)[::(-1)**(pair + int(profile))]:
                    lines = ["#!/bin/sh", "unset SQUID_PROBE_GROUPS"]
                    if joined:
                        lines.append("export SQUID_PROBE_GROUPS=1")
                    lines.append(f'exec {shlex.quote(str(options.compiler.resolve()))} "$@"')
                    binary.write_text("\n".join(lines) + "\n")
                    binary.chmod(0o700)
                    result = sample(options.root, binary, profile, joined, options.out)
                    print(json.dumps(dict(pair=pair, **result)), flush=True)
    assert digest(options.root) == inputs
    print(json.dumps(dict(inputs=inputs)))


if __name__ == "__main__":
    main()
