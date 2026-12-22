"""Measure generic iteration against typed sources and handwritten loops."""

import argparse
import json
import os
import subprocess
from contextlib import ExitStack
from pathlib import Path
from statistics import median
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
CASES = [
    f"{kind}_{route}"
    for kind in ("view", "array")
    for route in ("generic", "typed", "custom", "direct")
] + [
    f"view_{source}"
    for source in ("successors", "copy", "scalar", "unfold", "range", "stride", "step")
]


def expected(size):
    total = 0
    for i in range(size):
        x = (73 * i + 19) & 255
        for k in range(6):
            x = ((x ^ (x >> 16)) * 0x7FEB352D + k) & 0xFFFFFFFF
        total += x & 65535
    return total & 0xFFFFFFFF


def build(folder, compiler, backend, home):
    folder.mkdir()
    module = folder / "pipelines.wasm"
    env = dict(os.environ, SQUID_HOME=str(home.resolve()), SQUIDC_BIN=str(compiler.resolve()))
    cli = ROOT / "build/squid"
    subprocess.run([cli, "build", HERE / "pipelines.sq", module], env=env, check=True)
    if backend == "v8":
        return [
            "node",
            "--no-liftoff",
            "--no-wasm-lazy-compilation",
            HERE / "v8.mjs",
            module,
        ]
    generated = folder / "c"
    generated.mkdir()
    subprocess.run(
        [
            os.environ.get("WTIME_AOT_BIN", "wtime-aot"),
            module,
            "--backend",
            "c",
            "--cdylib",
            "--guard-pages",
            "-o",
            generated,
        ],
        check=True,
    )
    sources = sorted(p for p in generated.glob("*.c") if p.name != "rt_exports.c")
    binary = folder / "bench"
    subprocess.run(
        [
            "clang",
            "-O3",
            "-march=native",
            "-ffp-contract=off",
            "-DWT_LINEAR_MEMORY_NO_THP=1",
            "-I",
            generated,
            HERE / "native.c",
            *sources,
            "-lm",
            "-lpthread",
            "-o",
            binary,
        ],
        check=True,
    )
    return [binary]


def batch(proc, case, count, answer):
    print(case, count, file=proc.stdin, flush=True)
    reply = proc.stdout.readline()
    if not reply:
        raise RuntimeError(f"{case} runner exited with {proc.poll()}")
    got, elapsed = map(int, reply.split())
    if got != answer:
        raise ValueError(f"{case}: got {got}, expected {answer}")
    return elapsed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose"
    )
    parser.add_argument("--baseline", type=Path, help="another squidc-goose executable")
    parser.add_argument("--baseline-home", type=Path, help="directory containing the baseline std/")
    parser.add_argument("--backend", choices=("native", "v8"), default="native")
    parser.add_argument("--size", type=int, default=24056)
    parser.add_argument("--rounds", type=int, default=13)
    parser.add_argument("--json", type=Path)
    args = parser.parse_args()
    if args.baseline_home:
        if not (args.baseline_home / "std/iter.sq").is_file():
            parser.error("--baseline-home must contain std/iter.sq")
        if not args.baseline:
            args.baseline = args.compiler
    if not (1 <= args.size <= 65536 and args.rounds >= 1):
        parser.error("use 1 to 65536 bytes and at least one round")
    answer = expected(args.size)
    with TemporaryDirectory() as tmp, ExitStack() as stack:
        procs = {}
        for label, compiler, home in [
            ("baseline", args.baseline, args.baseline_home or ROOT),
            ("current", args.compiler, ROOT),
        ]:
            if compiler is None:
                continue
            cmd = build(Path(tmp) / label, compiler, args.backend, home)
            proc = stack.enter_context(
                subprocess.Popen(
                    cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True
                )
            )
            print(args.size, file=proc.stdin, flush=True)
            procs[label] = proc
        order = [(label, case) for case in CASES for label in procs]
        samples = {label: {case: [] for case in CASES} for label in procs}
        counts = {}
        for key in order:
            label, case = key
            count = 1
            while (ns := batch(procs[label], case, count, answer)) < 3_000_000:
                count *= 2
            counts[key] = max(1, round(18_000_000 * count / ns))
        for i in range(args.rounds):
            for label, case in order if i % 2 == 0 else reversed(order):
                n = counts[label, case]
                samples[label][case].append(batch(procs[label], case, n, answer) / n)
    print(f"{args.backend}, {args.size} bytes, median thread CPU µs/call")
    print("case".ljust(20), *(k.rjust(10) for k in procs))
    for case in CASES:
        times = [median(samples[k][case]) / 1000 for k in procs]
        ratio = f"{times[0] / times[1]:.2f}×" if len(times) == 2 else ""
        print(case.ljust(20), *(f"{t:10.3f}" for t in times), ratio)
    if args.json:
        args.json.write_text(
            json.dumps(
                dict(backend=args.backend, size=args.size, thread_cpu_ns=samples),
                indent=2,
            )
            + "\n"
        )


if __name__ == "__main__":
    main()
