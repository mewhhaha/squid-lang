#!/usr/bin/env python3
"""Compare two extracted Linux releases on the same Gdev project."""
import argparse
import json
import resource
import subprocess
import sys
import time
from hashlib import sha256
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "benchmarks/evidence/measurements/2026-12-12-gdev-declarations"))
from measure import digest
from scripts.integration.gdev_project import LIGHTING_PRESET, gdev_project, lighting_source
from scripts.integration.project_client import ProjectClient


def cpu_ms():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return (usage.ru_utime + usage.ru_stime) * 1000


def fingerprint(build):
    if not build.success:
        raise RuntimeError(build.diagnostics)
    if build.stats.get("artifactHit"):
        raise RuntimeError("Unexpected disk cache hit")
    return sha256(build.wasm).hexdigest()


def measure(project, change, artifacts):
    cpu = cpu_ms()
    start = time.perf_counter_ns()
    with ProjectClient(**project) as client:
        cold = client.build(timeout_ms=60000)
        cold_ms = (time.perf_counter_ns() - start) / 1e6
        cold_hash = fingerprint(cold)
        if cold.stats["cachedModules"] or cold.stats["sourceLoad"]["reusedSyntaxModules"]:
            raise RuntimeError("Expected a complete source build")
        row = dict(coldMs=cold_ms, modules=cold.stats["freshModules"],
                   sourceBytes=cold.stats["sourceBytes"], wasmBytes=len(cold.wasm), wasm=cold_hash)
        outputs = {cold_hash: cold.wasm}
        for label, sources in (("edit", change), ("revert", None)):
            start = time.perf_counter_ns()
            build = client.build(sources=sources, timeout_ms=60000)
            row[label + "Ms"] = (time.perf_counter_ns() - start) / 1e6
            row[label] = fingerprint(build)
            outputs[row[label]] = build.wasm
            row[label + "Fresh"] = build.stats["freshModules"]
            row[label + "Cached"] = build.stats["cachedModules"]
        if row["edit"] in (cold_hash, row["revert"]):
            raise RuntimeError("Lighting edit did not change Wasm")
    if artifacts:
        for key, data in outputs.items():
            dest = artifacts / (key + ".wasm")
            if not dest.exists():
                dest.write_bytes(data)
    row["sessionCpuMs"] = round(cpu_ms() - cpu, 3)
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("previous", type=Path)
    parser.add_argument("current", type=Path)
    parser.add_argument("--root", type=Path, default=ROOT.parent)
    parser.add_argument("--artifacts", type=Path, help="Save distinct Wasm outputs for validation")
    parser.add_argument("--pairs", type=int, default=24)
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("Expected at least one pair")
    if args.artifacts:
        args.artifacts.mkdir(parents=True, exist_ok=True)
    root = args.root.resolve()
    leaf, source = lighting_source(root / "gdev")
    change = {leaf: source.replace(LIGHTING_PRESET, "const proposed = $Look { sun: false,")}
    before = digest(root)
    projects, versions = {}, {}
    for bundle in (args.previous, args.current):
        cli = bundle / "bin/squid"
        compiler = bundle / "bin/squidc"
        version = subprocess.check_output([cli, "--version"], text=True).split()[1]
        versions[version] = dict(commit=(bundle / "source-commit").read_text().strip(),
                                 compiler=sha256(compiler.read_bytes()).hexdigest())
        projects[version] = dict(gdev_project(root / "gdev", "std", "src/main.sq", compiler),
                                 frontend_workers=8)
    if len(versions) != 2:
        parser.error("Expected two different releases")
    print(json.dumps(dict(inputs=before, versions=versions, pairs=args.pairs)), flush=True)
    seen = {v: [] for v in projects}
    for pair in range(args.pairs):
        order = reversed(projects) if pair % 2 else projects
        for version in order:
            row = measure(projects[version], change, args.artifacts)
            seen[version].append(row)
            print(json.dumps(dict(pair=pair, version=version, **row)), flush=True)
    # Parallel builds may emit more than one layout. Qualify each hash
    # against an independent cold compilation of the identical source.
    controls = {}
    for version, rows in seen.items():
        for label, sources in (("edit", change), ("revert", None)):
            missing = {r[label] for r in rows}
            known = {r["wasm"] for r in rows} if label == "revert" else set()
            for _ in range(24):
                if missing <= known:
                    break
                with ProjectClient(**projects[version]) as client:
                    known.add(fingerprint(client.build(sources=sources, timeout_ms=60000)))
            controls[version + "/" + label] = sorted(known)
            if missing - known:
                raise RuntimeError(f"{version} {label} differed from fresh results: {missing - known}")
    if digest(root) != before:
        raise RuntimeError("Inputs changed during the comparison")
    print(json.dumps(dict(inputs=before, complete=True, controls=controls)))


if __name__ == "__main__":
    main()
