"""Remeasure prebuilt medium Suite 1 executables, interleaving implementations."""
import argparse
import hashlib
import json
import os
import re
import statistics
import sys
from pathlib import Path

def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--repo", type=Path, default=Path.cwd())
    cli.add_argument("--baseline", type=Path, required=True, help="Directory of Squid benchmark .so files")
    cli.add_argument("--candidate", type=Path, required=True)
    cli.add_argument("--reference", type=Path, required=True, help="Standard run_suite.py results with validated stdout")
    cli.add_argument("--output", type=Path, required=True)
    cli.add_argument("--cpu", type=int, default=2)
    cli.add_argument("--reps", type=int, default=8)
    args = cli.parse_args()
    sys.path.insert(0, str(args.repo / "benchmarks/goose-suite"))
    import run_suite as suite

    os.sched_setaffinity(0, {args.cpu})
    work = suite.WORK_DIR
    suite._MEASURE_BIN = work / "measure_proc"
    reference = json.loads(args.reference.read_text())["benchmarks"]
    result = {"cpu": args.cpu, "warmups": 1, "repetitions": args.reps, "benchmarks": {}}
    for bench in suite.BENCHMARKS:
        name = bench["name"]
        commands = {}
        for label, root in [("baseline", args.baseline), ("candidate", args.candidate)]:
            artifact = root / (name + ".so")
            if not artifact.is_file():
                tag = re.sub(r"[^A-Za-z0-9]+", "_", name + "_medium_" + bench["squid"][0]["label"]).strip("_")
                artifact = root / (tag + ".so")
            commands[label] = [work / "squid_runner", artifact]
        variants = []
        for lang in ["cpp", "goose", "rust"]:
            for entry in bench[lang]:
                label = entry["label"]
                tag = re.sub(r"[^A-Za-z0-9]+", "_", name + "_medium_" + label).strip("_")
                commands[label] = [work / lang / tag]
                variants.append({"language": lang, "label": label, "tier": entry.get("tier")})
        rows = reference[name]["sizes"]["medium"]["rows"]
        expected = rows[variants[0]["label"]]["stdout"]
        samples = {label: [] for label in commands}
        labels = list(commands)
        for repeat in range(-1, args.reps):
            shift = repeat % len(labels)
            order = labels[shift:] + labels[:shift]
            if repeat % 2:
                order.reverse()
            for label in order:
                run = suite.run_measured(list(map(str, commands[label])))
                if run["code"] != 0 or run["out"].splitlines() != expected:
                    raise RuntimeError(f"{name} {label} stdout mismatch: {run}")
                if repeat >= 0:
                    samples[label].append(run["ms"])
        medians = {label: statistics.median(times) for label, times in samples.items()}
        result["benchmarks"][name] = {
            "input": bench["sizes"][1], "stdout": expected, "variants": variants,
            "sha256": {label: hashlib.sha256(cmd[-1].read_bytes()).hexdigest() for label, cmd in commands.items()},
            "samples_cpu_ms": samples, "median_cpu_ms": medians,
        }
        args.output.write_text(json.dumps(result, indent=2) + "\n")
        print(name, round(medians["baseline"], 2), round(medians["candidate"], 2),
              min(variants, key=lambda v: medians[v["label"]])["label"], flush=True)

if __name__ == "__main__":
    main()
