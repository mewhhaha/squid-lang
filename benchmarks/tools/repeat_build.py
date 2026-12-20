"""Measure fresh and unchanged builds with two CLI/compiler pairs on the same sources."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import statistics
import subprocess
import tempfile
import time

try:
    import resource
except ImportError:
    resource = None

ROOT = Path(__file__).resolve().parents[2]
SOURCES = [
    "examples/ecs.sq",
    "examples/runtime_coordination.sq",
    "examples/streams.sq",
    "tests/lang/batch_c/recursive_component_execution_annotated_chain_1000.sq",
    "tests/std/bytes.sq",
    "benchmarks/idiomatic/fibonacci.sq",
    "benchmarks/idiomatic/array_filter.sq",
]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def child_cpu():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return usage.ru_utime + usage.ru_stime


def measure(source, tools, pairs, directory, no_cache):
    wasm = directory / "guest.wasm"
    expected = None
    phases = ["first"]
    options = []
    if no_cache:
        options.append("--no-cache")
    else:
        phases.append("repeat")
    metrics = [phase + "_ns" for phase in phases]
    if resource:
        metrics.extend(phase + "_cpu_ns" for phase in phases)
    samples = [{key: [] for key in metrics} for _ in tools]
    for pair in range(-1, pairs):
        order = (0, 1)
        if pair % 2:
            order = (1, 0)
        for i in order:
            cli, compiler = tools[i]
            with tempfile.TemporaryDirectory(dir=directory) as cache:
                env = dict(os.environ, SQUID_HOME=str(ROOT), XDG_CACHE_HOME=cache,
                           SQUIDC_BIN=str(compiler))
                for phase in phases:
                    wasm.unlink(missing_ok=True)
                    if resource:
                        cpu_start = child_cpu()
                    start = time.perf_counter_ns()
                    subprocess.run([cli, "build", source, wasm, *options], cwd=ROOT, env=env,
                                   check=True, stdout=subprocess.PIPE, timeout=90)
                    elapsed = time.perf_counter_ns() - start
                    if pair >= 0:
                        samples[i][phase + "_ns"].append(elapsed)
                        if resource:
                            samples[i][phase + "_cpu_ns"].append(round((child_cpu() - cpu_start) * 1e9))
                    actual = digest(wasm)
                    if expected is None:
                        expected = actual
                    if actual != expected:
                        raise ValueError(f"{source} emitted different Wasm on {phase} with {compiler}")
    for metric in metrics:
        before, after = [statistics.median(row[metric]) / 1e6 for row in samples]
        print(f"{Path(source).stem} {metric} {before:.2f} → {after:.2f} ms  {before/after:.2f}×", flush=True)
    return dict(source=source, source_sha256=digest(ROOT / source), wasm_sha256=expected,
                before=samples[0], after=samples[1])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline_cli", type=Path)
    parser.add_argument("baseline_compiler", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--cli", type=Path, default=ROOT / "build/squid")
    parser.add_argument("--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--pairs", type=int, default=8)
    parser.add_argument("--no-cache", action="store_true",
                        help="disable both Wasm cache reads and writes and time fresh builds only")
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("pair count must be positive")
    tools = [(args.baseline_cli.resolve(), args.baseline_compiler.resolve()),
             (args.cli.resolve(), args.compiler.resolve())]
    fingerprints = [[digest(path) for path in pair] for pair in tools]
    with tempfile.TemporaryDirectory() as temp:
        rows = [measure(source, tools, args.pairs, Path(temp), args.no_cache) for source in SOURCES]
    if fingerprints != [[digest(path) for path in pair] for pair in tools]:
        raise RuntimeError("Toolchain changed during measurement")
    report = dict(cli_compiler_sha256=fingerprints, pairs=args.pairs, no_cache=args.no_cache, runs=rows)
    args.output.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
