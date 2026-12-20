"""Compare fresh Squid builds and worker scaling on the iterator and Ink projects."""

import argparse
import csv
import hashlib
import json
import os
from pathlib import Path
import resource
import shutil
import statistics
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
INK = ROOT.parent / "ink"
PROJECTS = {
    "iter": ROOT / "tests/std/iter.sq",
    "game": INK / "examples/game.sq",
    "editor": INK / "examples/showcase_editor.sq",
}
TIMES = ("load_us", "check_us", "lower_us", "emit_us", "write_us", "teardown_us", "total_us")
COUNTERS = ("worker_processes", "worker_jobs", "worker_cpu_us", "worker_reply_bytes",
            "declaration_batches", "declaration_waits", "retries")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def inputs(tools):
    files = [*PROJECTS.values(), *(ROOT / "std").rglob("*.sq"), *(INK / "lib").rglob("*.sq")]
    return dict(tools={key: digest(path) for key, path in tools.items()},
                sources={str(path.relative_to(ROOT.parent)): digest(path) for path in sorted(files)})


def command(compiler, project, wasm, workers, profile, library=ROOT / "std"):
    cmd = [compiler, "build-project", PROJECTS[project], wasm,
           "--std-root", library, "--prelude", library / "prelude.sq"]
    if project == "iter":
        cmd.append("--test")
    else:
        cmd.extend(["--alias", f"ink/={INK / 'lib'}", "--runtime-index-checks"])
    if workers:
        cmd.extend(["--frontend-workers", str(workers)])
    if profile:
        cmd.append("--profile")
    return cmd


def cpu():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return usage.ru_utime + usage.ru_stime


def measure(cmd, wasm, expected, project, profile):
    wasm.unlink(missing_ok=True)
    before = cpu()
    start = time.perf_counter_ns()
    reply = subprocess.check_output(cmd, cwd=ROOT, timeout=60)
    wall = (time.perf_counter_ns() - start) // 1000
    used = round((cpu() - before) * 1e6)
    record = json.loads(reply.splitlines()[-1])
    actual = digest(wasm)
    if not record["success"] or expected.setdefault(project, actual) != actual:
        raise ValueError(f"{project} build failed or emitted different Wasm")
    row = dict(wall_us=wall, cpu_us=used)
    for key in (*TIMES, "files", "body_elaborations", "body_lowerings", "emitted_functions"):
        row[key] = record[key]
    if profile:
        check = record["phase_profile"]["checking"]
        for key in COUNTERS:
            row[key] = check["parallel_" + key]
        row["verified_preludes"] = check["verified_preludes"]
    return row


def series(name, project, pairs, rounds):
    if name == "paired":
        return pairs, [("before", 0), ("after", 0)]
    if name == "profile":
        return rounds, [("before", 0), ("after", 0), ("after", 1),
                        ("after", 2), ("after", 4), ("after", 8)]
    settings = [("before", 1), ("after", 1), ("after", 4), ("after", 8), ("after", 0)]
    if project == "iter":
        settings.append(("edited", 1))
    return 3 * len(settings), settings


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--pairs", type=int, default=36)
    parser.add_argument("--rounds", type=int, default=12)
    args = parser.parse_args()
    if min(args.pairs, args.rounds) < 1:
        parser.error("Use positive sample counts")
    tools = dict(before=args.baseline.resolve(), after=args.compiler.resolve())
    metadata = inputs(tools)
    metadata["cpus"] = sorted(os.sched_getaffinity(0))
    outputs = {}
    args.out.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory() as tmp:
        wasm = Path(tmp) / "project.wasm"
        edited = Path(tmp) / "std"
        shutil.copytree(ROOT / "std", edited)
        with (edited / "iter.sq").open("ab") as stream:
            stream.write(b"\n// force rechecking\n")
        for name in ("paired", "profile", "control"):
            profile = name == "profile"
            with (args.out / (name + ".csv")).open("w", newline="") as stream:
                writer = None
                for project in PROJECTS:
                    count, settings = series(name, project, args.pairs, args.rounds)
                    results = {setting: [] for setting in settings}
                    for i in range(-1, count):
                        # Alternate the paired order and rotate the worker sweep.
                        offset = i % len(settings)
                        for version, workers in settings[offset:] + settings[:offset]:
                            library = ROOT / "std"
                            compiler = version
                            if version == "edited":
                                library = edited
                                compiler = "after"
                            cmd = command(tools[compiler], project, wasm, workers, profile, library)
                            sample = measure(cmd, wasm, outputs, project, profile)
                            if i < 0:
                                continue
                            row = dict(project=project, round=i, version=version, workers=workers, **sample)
                            if writer is None:
                                writer = csv.DictWriter(stream, fieldnames=row, lineterminator="\n")
                                writer.writeheader()
                            writer.writerow(row)
                            results[version, workers].append(sample["wall_us"])
                    stream.flush()
                    for setting, times in results.items():
                        print(name, project, *setting, round(statistics.median(times) / 1000, 2), "ms", flush=True)
    if inputs(tools) != {key: metadata[key] for key in ("tools", "sources")}:
        raise RuntimeError("Inputs changed during measurement")
    metadata["wasm"] = outputs
    (args.out / "inputs.json").write_text(json.dumps(metadata, indent=2) + "\n")


if __name__ == "__main__":
    main()
