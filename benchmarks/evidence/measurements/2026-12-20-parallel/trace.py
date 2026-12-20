"""Re-link an existing Linux x64 build for worker traces, or collect paired traces."""

import argparse
from collections import Counter
import csv
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[2] / "tools"))
import profile_parallel as bench


def link(target):
    # Use this checkout's own driver, object files and prelude. Verify the
    # ordinary link before adding probes to a separate disposable executable.
    root = Path("compiler-goose").resolve()
    build = root / "build"
    spec = importlib.util.spec_from_file_location("driver", root / "build.py")
    driver = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(driver)
    args = json.loads((build / "stages/link-bootstrap.json").read_text())["command"]
    first = next(i for i, arg in enumerate(args) if Path(arg).name.startswith("squid_goose-"))
    end = next(i for i in range(first, len(args)) if not args[i].endswith(".o"))
    objects = list(map(Path, args[first:end]))
    original = build / "squidc-goose"
    if target.resolve() == original:
        raise ValueError("Choose a separate output for the probe")

    def stage(name, argv, timeout):
        subprocess.run(argv, check=True, timeout=timeout)
        if name == "link program":
            if bench.digest(target) != bench.digest(original):
                raise ValueError("Uninstrumented link differs from release")
            probes = ["set_workers", "claim", "wait_batch", "publish"]
            extra = [HERE / "trace.c", *["-Wl,--wrap=squid_persist_" + fn for fn in probes]]
            subprocess.run(argv[:-2] + extra + argv[-2:], check=True, timeout=timeout)

    driver.call = stage
    driver.link_with_prelude(args[:1], args[1:first], *objects[:2], objects[2:],
                             args[end:-2], target.resolve(), build, 300)


def collect(out):
    expected = json.loads((out / "inputs.json").read_text())["wasm"]
    with tempfile.TemporaryDirectory() as tmp, (out / "units.csv").open("w") as stream, \
            (out / "waits.csv").open("w") as waits:
        units = csv.writer(stream, lineterminator="\n")
        edges = csv.writer(waits, lineterminator="\n")
        units.writerow("project round version module lane start_us end_us cpu_us wait_us check_us freeze_us lower_us".split())
        edges.writerow("project round version consumer producer wait_us".split())
        wasm = Path(tmp) / "trace.wasm"
        for project in bench.PROJECTS:
            for i in range(-1, 12):
                versions = ["before", "after"]
                if i % 2:
                    versions.reverse()
                for version in versions:
                    wasm.unlink(missing_ok=True)
                    cmd = bench.command(out.resolve() / version, project, wasm, 0, True) + ["--report-alloc"]
                    run = subprocess.run(cmd, check=True, capture_output=True, timeout=60)
                    if bench.digest(wasm) != expected[project]:
                        raise ValueError(f"{project} output changed")
                    record = json.loads(run.stdout.splitlines()[-1])
                    names, records, blocked = {}, [], Counter()
                    for line in run.stderr.decode().splitlines():
                        if line.startswith("source-unit: "):
                            _, unit, path = line.split(maxsplit=2)
                            names[int(unit)] = str(Path(path).relative_to(bench.ROOT.parent))
                        if line.startswith("unit "):
                            records.append(list(map(int, line.split()[1:])))
                        if line.startswith("wait "):
                            unit, producer, duration = map(int, line.split()[1:4])
                            blocked[unit, producer] += duration
                    counters = record["phase_profile"]["checking"]
                    assert len(records) == counters["parallel_worker_jobs"]
                    assert all(row[0] in names for row in records)
                    assert sum(sum(row[-3:]) for row in records) == counters["parallel_worker_cpu_us"]
                    assert sum(blocked.values()) == sum(row[5] for row in records)
                    if i < 0:
                        continue
                    lanes = {}
                    for unit, pid, *data in sorted(records, key=lambda row: row[2]):
                        units.writerow([project, i, version, names[unit], lanes.setdefault(pid, len(lanes)), *data])
                    for (unit, producer), duration in blocked.items():
                        edges.writerow([project, i, version, names[unit], names[producer], duration])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--link", type=Path)
    mode.add_argument("--collect", type=Path)
    args = parser.parse_args()
    if args.link:
        link(args.link)
    else:
        collect(args.collect)
