"""Measure fresh lighting builds with balanced, adjacent pairs on Linux."""
import argparse
import csv
from itertools import product
import json
import os
from pathlib import Path
import random
import resource
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "2026-12-21-survey"))
from survey import INK, ROOT, command, digest

SWITCH = "SQUID_PREVIOUS_GATE"
PHASES = ("load_us", "check_us", "emit_us", "write_us", "teardown_us")


def orders(blocks, seed):
    # Balance which comparison comes first as well as both within-pair orders.
    rng = random.Random(seed)
    block = list(product((False, True), repeat=3))
    for _ in range(blocks):
        rng.shuffle(block)
        for probe_first, release_reverse, probe_reverse in block:
            release = ["previous", "current"]
            probe = ["early", "late"]
            if release_reverse:
                release.reverse()
            if probe_reverse:
                probe.reverse()
            if probe_first:
                yield probe + release
            else:
                yield release + probe


def measure(args, work):
    compilers = dict(previous=args.previous, current=args.current, early=args.probe, late=args.probe)
    for label, path in compilers.items():
        print(label, digest(path), file=sys.stderr)
    env = os.environ.copy()
    env.pop("SQUID_EMIT_TRACE", None)
    env.pop(SWITCH, None)
    results = csv.writer(sys.stdout, lineterminator="\n")
    results.writerow(["entry", "round", "position", "variant", "wall_us", "cpu_us", *PHASES, "wasm"])
    for entry, blocks in [("d2_lighting", args.blocks), ("cinematic", args.control_blocks)]:
        if not blocks:
            continue
        path = INK / "examples" / f"{entry}.sq"
        expected = None
        # The first untimed pass checks the actual pool startup point.
        schedule = [list(compilers), *orders(blocks, args.seed)]
        for index, order in enumerate(schedule):
            for position, label in enumerate(order):
                child_env = env.copy()
                if label == "early":
                    child_env[SWITCH] = "1"
                if index == 0:
                    child_env["SQUID_EMIT_TRACE"] = "1"
                cmd = command(compilers[label], path, "build", work)
                output = cmd[3]
                output.unlink(missing_ok=True)
                previous = resource.getrusage(resource.RUSAGE_CHILDREN)
                start = time.perf_counter_ns()
                proc = subprocess.run(cmd, check=True, env=child_env, capture_output=True, timeout=60)
                wall = (time.perf_counter_ns() - start) // 1000
                usage = resource.getrusage(resource.RUSAGE_CHILDREN)
                cpu = round(1e6 * (usage.ru_utime + usage.ru_stime - previous.ru_utime - previous.ru_stime))
                stats = json.loads(proc.stdout.splitlines()[-1])
                wasm = digest(output)
                if expected is None:
                    expected = wasm
                if not stats["success"] or stats["shared_modules"] or wasm != expected:
                    raise RuntimeError((entry, label, index, wasm, stats))
                if index == 0:
                    print(entry, label, proc.stderr.decode().strip(), file=sys.stderr)
                    continue
                results.writerow([entry, index - 1, position, label, wall, cpu,
                                  *(stats[key] for key in PHASES), wasm])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("previous", type=Path)
    parser.add_argument("probe", type=Path)
    parser.add_argument("--current", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--seed", type=int, default=56239)
    parser.add_argument("--blocks", type=int, default=12, help="Eight rounds per block")
    parser.add_argument("--control-blocks", type=int, default=3)
    with tempfile.TemporaryDirectory() as work:
        measure(parser.parse_args(), Path(work))
