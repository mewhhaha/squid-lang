"""Compare two native compilation routes for identical medium Suite 1 Wasm."""
import argparse
import hashlib
import json
import os
import re
import statistics
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[2] / "goose-suite"))
import run_suite as suite


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def slug(name, label):
    return re.sub(r"[^A-Za-z0-9]+", "_", f"{name}_medium_{label}").strip("_")


def checked_run(command):
    run = suite.run_measured([str(arg) for arg in command])
    if run["code"]:
        raise RuntimeError(f"{command}: {run['err']}")
    return run


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--modules", required=True, type=Path, help="Directory with matching Squid .wasm and wtime .so files")
    parser.add_argument("--simde", required=True, type=Path, help="Directory containing simde/wasm/simd128.h")
    parser.add_argument("--work", required=True, type=Path, help="Scratch directory for building native executables")
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--comparison", type=Path, default=HERE / "comparison.json")
    parser.add_argument("--cpu", type=int, default=6)
    parser.add_argument("--reps", type=int, default=9)
    args = parser.parse_args()
    if args.reps < 1:
        parser.error("--reps must be positive")

    os.sched_setaffinity(0, {args.cpu})
    suite._MEASURE_BIN = suite.WORK_DIR / "measure_proc"
    args.work.mkdir(parents=True, exist_ok=True)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    reference = json.loads(args.comparison.read_text())["benchmarks"]
    flags = ["-O2", "-march=native", "-ffp-contract=off"]
    result = {
        "cpu": args.cpu, "warmups": 1, "repetitions": args.reps, "clang_flags": flags,
        "clang": subprocess.check_output(["clang", "--version"], text=True).splitlines()[0],
        "wasm2c": subprocess.check_output(["wasm2c", "--version"], text=True).strip(),
        "simde_commit": subprocess.check_output(["git", "-C", args.simde, "rev-parse", "HEAD"], text=True).strip(),
        "benchmarks": {},
    }
    for bench in suite.BENCHMARKS:
        name = bench["name"]
        ref = reference[name]
        stem = name if (args.modules / f"{name}.wasm").exists() else slug(name, bench["squid"][0]["label"])
        wasm = args.modules / f"{stem}.wasm"
        wtime_lib = args.modules / f"{stem}.so"
        build = args.work / name
        build.mkdir(exist_ok=True)
        c_file = build / "control.c"
        exe = build / "bench"
        emit = checked_run(["wasm2c", "--module-name", "control", wasm, "-o", c_file])
        compile_c = checked_run(["clang", *flags, "-I", args.simde, "-I", build,
                                 HERE / "wasm2c_runner.c", c_file, "-lwasm-rt-impl", "-lm", "-o", exe])
        cpp = next(v["label"] for v in ref["variants"] if v["language"] == "cpp" and v["tier"] == "expert")
        goose = min((v["label"] for v in ref["variants"] if v["language"] == "goose"),
                    key=ref["median_cpu_ms"].get)
        commands = {
            "wtime": [suite.WORK_DIR / "squid_runner", wtime_lib], "wasm2c_clang": [exe],
            "expert_cpp": [suite.WORK_DIR / "cpp" / slug(name, cpp)],
            "goose": [suite.WORK_DIR / "goose" / slug(name, goose)],
        }
        for variant, label in [("wtime", "candidate"), ("expert_cpp", cpp), ("goose", goose)]:
            if sha256(commands[variant][-1]) != ref["sha256"][label]:
                raise ValueError(f"{name}: {label} executable differs from comparison file")
        samples = {key: [] for key in commands}
        for rep in range(-1, args.reps):
            keys = list(commands)
            offset = rep % len(keys)
            order = keys[offset:] + keys[:offset]
            if (rep // len(keys)) % 2:
                order.reverse()
            for key in order:
                run = checked_run(commands[key])
                if run["out"].splitlines() != ref["stdout"]:
                    raise RuntimeError(f"{name} {key}: unexpected output {run['out']}")
                if rep >= 0:
                    samples[key].append(run["ms"])
        medians = {k: statistics.median(v) for k, v in samples.items()}
        result["benchmarks"][name] = {
            "wasm_sha256": sha256(wasm), "exe_sha256": sha256(exe), "goose_label": goose,
            "stdout": ref["stdout"], "translation_ms": emit["ms"], "clang_ms": compile_c["ms"],
            "samples_cpu_ms": samples, "median_cpu_ms": medians,
        }
        args.out.write_text(json.dumps(result, indent=2) + "\n")
        print(name, {k: round(v, 2) for k, v in medians.items()}, flush=True)


if __name__ == "__main__":
    main()
