"""Measure the experimental declaration groups on their recorded Gdev inputs."""

import argparse
from hashlib import sha256
from itertools import permutations
import json
import shlex
import tempfile
from pathlib import Path
import random
import sys
import time

from scripts.integration.gdev_project import gdev_project
from scripts.integration.project_client import ProjectClient

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.with_name("2026-12-12-gdev-declarations")))
from measure import digest

INPUT = "a6b34d85aa792893c0e8a18e79e67d3f47a585ee3039ea1200951246e7dfdb22"
GROUPS = {177: (52, 96, 80), 297: (32, 29, 56), 37: (4, 17, 18)}
FIELDS = {
    "L": "common left replay offered bytes commonCpu leftCpu leftWall joinedWall replayCpu",
    "R": "right rightCpu publishCpu childWall",
    "S": "commonCpu leftCpu rightCpu serialWall",
}


def trace(messages, mode):
    parts = {}
    for line in messages.decode().splitlines():
        code, unit, *fields = line.split()
        row = parts.setdefault(int(unit), {})
        if code == "H":
            row.setdefault("hits", []).append(list(map(int, fields)))
        else:
            row.update(zip(FIELDS[code].split(), map(int, fields), strict=True))
    if mode == "standard":
        assert not parts
    else:
        assert parts.keys() == GROUPS.keys()
    if mode == "split":
        for unit, counts in GROUPS.items():
            item = parts[unit]
            assert (item["common"], item["left"], item["right"]) == counts
            assert item["replay"] == item["right"]
    return parts


def sample(root, compiler, mode):
    project = gdev_project(root / "gdev", "std", "src/main.sq", compiler)
    start = time.monotonic_ns()
    with ProjectClient(**project, frontend_workers=8, profile_backend=True) as client:
        result = client.build(timeout_ms=60000)
        elapsed = time.monotonic_ns() - start
        assert result.success, result.diagnostics
        stats = result.stats
        assert not stats.get("artifactHit") and stats["cachedModules"] == 0
        assert stats["sourceLoad"]["reusedSyntaxModules"] == 0
        profile = stats["phaseProfile"]
        counters = profile["checking"]
        assert counters["parallel_retries"] == 0
        assert counters["parallel_worker_jobs"] == stats["freshModules"] == 339
        assert counters["parallel_worker_processes"] == 8
    return dict(mode=mode, ms=round(elapsed / 1e6, 3), check=profile["phases"]["check"]["us"],
                cpu=counters["parallel_worker_cpu_us"], requests=counters["import_requests"],
                imports=counters["imported_schemes"], nodes=counters["type_nodes"],
                bodies=stats["frontend"]["body_elaborations"], wasm=sha256(result.wasm).hexdigest(),
                parts=trace(client._stderr, mode))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--blocks", type=int, default=2)
    args = parser.parse_args()
    assert digest(args.root) == INPUT
    print(json.dumps(dict(inputs=INPUT, compiler=sha256(args.compiler.read_bytes()).hexdigest())))
    # ProjectClient launches the compiler with a clean environment. Give
    # every mode the same small launcher and set its flags inside the child.
    with tempfile.TemporaryDirectory() as tmp:
        launcher = Path(tmp) / "squidc"
        rng = random.Random(20261212)
        orders = list(permutations(("standard", "serial", "split")))
        for block in range(args.blocks):
            rng.shuffle(orders)
            for i, order in enumerate(orders):
                for mode in order:
                    lines = ["#!/bin/sh"]
                    if mode != "standard":
                        lines.append("export SQUID_PROBE_GROUPS=1")
                    if mode == "serial":
                        lines.append("export SQUID_PROBE_SERIAL=1")
                    lines.append(f'exec {shlex.quote(str(args.compiler.resolve()))} "$@"')
                    launcher.write_text("\n".join(lines) + "\n")
                    launcher.chmod(0o700)
                    row = sample(args.root, launcher, mode)
                    print(json.dumps(dict(pair=block * len(orders) + i, **row)), flush=True)
    assert digest(args.root) == INPUT
    print(json.dumps(dict(inputs=INPUT)))


if __name__ == "__main__":
    main()
