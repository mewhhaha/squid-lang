"""Measure fresh compiler processes and warm V8 and optional native calls on the issue 108 traces."""

import argparse
import hashlib
import os
import resource
import subprocess
import tempfile
import time
from contextlib import ExitStack
from pathlib import Path
from statistics import median

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def cpu_ms():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return 1000 * (usage.ru_utime + usage.ru_stime)


def measure(compiler, source, std, output):
    cmd = [
        compiler,
        "build-project",
        source,
        output,
        "--std-root",
        std,
        "--prelude",
        std / "prelude.sq",
    ]
    cpu = cpu_ms()
    start = time.perf_counter()
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, cwd=ROOT)
    return 1000 * (time.perf_counter() - start), cpu_ms() - cpu


def native_rounds(outputs, rounds, nested):
    """Time the same scalar traces with Wtime's C backend and Clang."""
    commands = {}
    for key, module in outputs.items():
        generated = module.with_suffix(".c-src")
        generated.mkdir()
        subprocess.run(
            [
                os.environ.get("WTIME_AOT_BIN", "wtime-aot"),
                module, "--backend", "c", "--cdylib", "--guard-pages", "-o", generated,
            ],
            check=True,
        )
        sources = sorted(p for p in generated.glob("*.c") if p.name != "rt_exports.c")
        commands[key] = generated / "bench"
        subprocess.run(
            [
                "clang", "-O3", "-march=native", "-ffp-contract=off",
                "-DWT_LINEAR_MEMORY_NO_THP=1", "-I", generated,
                *(["-DNESTED_BUILDERS"] if nested else []),
                HERE / "native.c", *sources, "-lm", "-o", commands[key],
            ],
            check=True,
        )

    samples = {key: [] for key in outputs}
    with ExitStack() as stack:
        processes = {
            key: stack.enter_context(subprocess.Popen(
                [binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True
            ))
            for key, binary in commands.items()
        }
        for i in range(rounds + 1):
            for key in processes if i % 2 == 0 else reversed(processes):
                proc = processes[key]
                print(50000, file=proc.stdin, flush=True)
                ns = int(proc.stdout.readline())
                if i:
                    samples[key].append(ns / 550000)
    for key, proc in processes.items():
        if proc.returncode:
            raise subprocess.CalledProcessError(proc.returncode, commands[key])
        print(f"{key}: {median(samples[key]):.2f} ns/call (native thread CPU)")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, help="saved unmodified squidc-goose")
    parser.add_argument(
        "--baseline-std", type=Path, help="also build the candidate with this std directory"
    )
    parser.add_argument(
        "--compiler",
        type=Path,
        default=Path(
            os.environ.get("SQUIDC_BIN", ROOT / "compiler-goose/build/squidc-goose")
        ),
    )
    parser.add_argument("--candidate", type=Path)
    workload = parser.add_mutually_exclusive_group()
    workload.add_argument(
        "--nested", action="store_true", help="compare scoped builders and helpers"
    )
    workload.add_argument(
        "--factory", action="store_true", help="compare a returned stream with an emitter helper"
    )
    workload.add_argument(
        "--push", action="store_true", help="compare two nested push sources"
    )
    parser.add_argument("--native", action="store_true", help="also measure Wtime C AOT")
    parser.add_argument("--rounds", type=int, default=15)
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be positive")
    nested = args.nested or args.factory
    if args.factory:
        control, default = "nested.sq", "nested_stream.sq"
    elif args.nested:
        control, default = "nested_manual.sq", "nested.sq"
    elif args.push:
        control, default = "push_manual.sq", "push.sq"
    else:
        control, default = "manual.sq", "producer.sq"
    candidate = (args.candidate or HERE / default).resolve()
    cases = {}
    std = Path("std")
    compiler = args.compiler.resolve()
    if args.baseline:
        baseline_source = candidate if args.factory else HERE / control
        cases["base"] = args.baseline.resolve(), baseline_source, std
    cases["helper" if args.factory else "manual"] = compiler, HERE / control, std
    if not nested:
        cases["reference"] = compiler, HERE / "reference.sq", std
    if args.baseline_std:
        cases["previous"] = compiler, candidate, args.baseline_std.resolve()
    cases["candidate"] = compiler, candidate, std
    with tempfile.TemporaryDirectory() as tmp:
        outputs = {key: Path(tmp) / (key + ".wasm") for key in cases}
        times = {key: [] for key in cases}
        for i in range(args.rounds + 1):
            for key in cases if i % 2 == 0 else reversed(cases):
                sample = measure(*cases[key], outputs[key])
                if i:
                    times[key].append(sample)
        for key in cases:
            wall, cpu = map(median, zip(*times[key], strict=True))
            print(
                f"{key}: {wall:.2f} ms wall, {cpu:.2f} ms CPU, "
                f"{outputs[key].stat().st_size} B, "
                f"sha256={hashlib.sha256(outputs[key].read_bytes()).hexdigest()}",
                flush=True,
            )
        subprocess.run(
            [
                "node",
                "--no-liftoff",
                "--no-wasm-lazy-compilation",
                HERE / "trace.mjs",
                str(args.rounds),
                *(["--nested"] if nested else []),
                *outputs.values(),
            ],
            check=True,
        )
        if args.native:
            native_rounds(outputs, args.rounds, nested)


if __name__ == "__main__":
    main()
