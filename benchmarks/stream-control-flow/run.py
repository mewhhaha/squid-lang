"""Measure fresh compiler processes and warm V8 calls on the issue 108 traces."""

import argparse
import hashlib
import os
import resource
import subprocess
import tempfile
import time
from pathlib import Path
from statistics import median

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def cpu_ms():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return 1000 * (usage.ru_utime + usage.ru_stime)


def measure(compiler, source, output):
    cmd = [
        compiler,
        "build-project",
        source,
        output,
        "--std-root",
        "std",
        "--prelude",
        "std/prelude.sq",
    ]
    cpu = cpu_ms()
    start = time.perf_counter()
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, cwd=ROOT)
    return 1000 * (time.perf_counter() - start), cpu_ms() - cpu


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, help="saved unmodified squidc-goose")
    parser.add_argument(
        "--compiler",
        type=Path,
        default=Path(
            os.environ.get("SQUIDC_BIN", ROOT / "compiler-goose/build/squidc-goose")
        ),
    )
    parser.add_argument("--candidate", type=Path, default=HERE / "producer.sq")
    parser.add_argument("--rounds", type=int, default=15)
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be positive")
    ref = HERE / "reference.sq"
    manual = HERE / "manual.sq"
    cases = {}
    if args.baseline:
        cases["base"] = args.baseline.resolve(), manual
    cases["manual"] = args.compiler.resolve(), manual
    cases["reference"] = args.compiler.resolve(), ref
    cases["candidate"] = args.compiler.resolve(), args.candidate.resolve()
    with tempfile.TemporaryDirectory() as tmp:
        outputs = {key: Path(tmp) / (key + ".wasm") for key in cases}
        times = {key: [] for key in cases}
        for i in range(args.rounds + 1):
            for key in cases if i % 2 == 0 else reversed(cases):
                compiler, source = cases[key]
                sample = measure(compiler, source, outputs[key])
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
                *outputs.values(),
            ],
            check=True,
        )


if __name__ == "__main__":
    main()
