"""Measure fixed and adaptive worker startup for two fresh Ink builds."""
import argparse
import csv
import json
import os
from pathlib import Path
import resource
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "2026-12-21-lighting"))
from paired import INK, ROOT, command, digest, orders
from summary import read, report

# Reuse the balanced eight-round design from the lighting investigation.
NAMES = dict(previous="release", current="candidate", early="fixed", late="adaptive")
EXPECTED = {
    "d2_lighting": "e6f85023946ceac4f5d1afe8d4322659105015b837f2f7b73cbadffb225f2e06",
    "cinematic": "27ffae357db593189f802583668fec30f902469060ee2719d1945e8138ffa558",
}
PHASES = ("load_us", "check_us", "emit_us")


def late_burst(path):
    # The same recursive functions as tests/cli/test_projects.py, exposed
    # together after twelve other exports. Padding is unreachable.
    lines = ["func pad (): #[U32] => return #[" + "1u32, " * 72000 + "0u32]"]
    calls = []
    for i in range(32):
        lines.extend([f"func sum{i} (xs: #[U32]) -> (n: U32): U32 =>",
                      f"  if n == 0u32: return {i}u32",
                      f"  return (sum{i} xs (n - 1u32)) + xs.length"])
        calls.append(f"(sum{i} xs seed)")
    lines.extend(f"io export{i} (seed: U32): U32 => return seed + {i}u32" for i in range(12))
    lines.extend(["io main (seed: U32): U32 =>", "  let xs = #[seed, 2u32]",
                  "  return " + " + ".join(calls)])
    path.write_text("\n".join(lines) + "\n")


def schedule(blocks, entries):
    entries = list(entries)
    for entry in entries:
        yield entry, -1, list(NAMES.values())
    streams = {entry: orders(blocks, 645874 + i) for i, entry in enumerate(entries)}
    for index in range(8 * blocks):
        for entry in entries:
            yield entry, index, [NAMES[k] for k in next(streams[entry])]
        entries.reverse()


def measure(args, work):
    # Equal-length executable names and environment for both arms of a pair.
    commands = {}
    for label, path in zip(NAMES.values(), (args.release, args.candidate, args.probe, args.probe)):
        binary = work / f"cc{len(commands)}"
        binary.symlink_to(path.resolve())
        commands[label] = binary
        print(label, digest(binary), file=sys.stderr)
    env = os.environ.copy()
    for key in ("SQUID_FIXED_START", "SQUID_OTHER_START", "SQUID_EMIT_TRACE"):
        env.pop(key, None)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["entry", "round", "position", "variant", "wall_us", "cpu_us", *PHASES, "wasm"])
    paths = {name: INK / "examples" / f"{name}.sq" for name in EXPECTED}
    expected = EXPECTED
    workers = 0
    if args.burst:
        paths = {"burst": work / "burst.sq"}
        late_burst(paths["burst"])
        serial = command(args.release, paths["burst"], "build", work, 1)
        subprocess.run(serial, check=True, capture_output=True)
        expected = {"burst": digest(serial[3])}
        workers = 8
    for entry, index, order in schedule(args.blocks, paths):
        if args.policy_only:
            order = [label for label in order if label in ("fixed", "adaptive")]
        for position, variant in enumerate(order):
            child = env.copy()
            flag = "SQUID_OTHER_START"
            if variant == "fixed":
                flag = "SQUID_FIXED_START"
            child[flag] = "1"
            if index < 0:
                child["SQUID_EMIT_TRACE"] = "1"
            cmd = command(commands[variant], paths[entry], "build", work, workers)
            cmd[3].unlink(missing_ok=True)
            before = resource.getrusage(resource.RUSAGE_CHILDREN)
            start = time.perf_counter_ns()
            result = subprocess.run(cmd, check=True, env=child, capture_output=True, timeout=60)
            wall = (time.perf_counter_ns() - start) // 1000
            after = resource.getrusage(resource.RUSAGE_CHILDREN)
            cpu = round(1e6 * (after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime))
            stats = json.loads(result.stdout.splitlines()[-1])
            wasm = digest(cmd[3])
            if not stats["success"] or stats["shared_modules"] or wasm != expected[entry]:
                raise RuntimeError((entry, variant, index, wasm, stats))
            if index < 0:
                print(entry, variant, result.stderr.decode().strip(), file=sys.stderr)
                continue
            writer.writerow([entry, index, position, variant, wall, cpu, *(stats[k] for k in PHASES), wasm])


def summarize(path):
    groups = read(path)
    for entry, arms in groups.items():
        for old, new in (("release", "candidate"), ("fixed", "adaptive")):
            if old not in arms:
                continue
            report(entry, arms, old, new, ("wall_us", "emit_us", "cpu_us", "load_us", "check_us"))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("probe", type=Path)
    parser.add_argument("--release", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--policy-only", action="store_true")
    parser.add_argument("--burst", action="store_true")
    parser.add_argument("--blocks", type=int, default=24)
    with tempfile.TemporaryDirectory() as work:
        measure(parser.parse_args(), Path(work))
