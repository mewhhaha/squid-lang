"""Measure checked-module reuse independently of the final Wasm cache."""
import argparse
import csv
from hashlib import sha256
from itertools import permutations
import json
import os
from pathlib import Path
import resource
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "2026-12-21-survey"))
from survey import INK, ROOT, command


def cpu_us():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return int(1e6 * (usage.ru_utime + usage.ru_stime))


def stability(cc, work, rounds):
    hashes = set()
    for workers in (0, 2, 4, 8, 16):
        cmd = command(cc, INK / "tests/hardening.sq", "test", work, workers)
        if workers:
            cmd.extend(["--semantic-workers", str(workers)])
        for _ in range(rounds):
            cmd[3].unlink(missing_ok=True)
            subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)
            hashes.add(sha256(cmd[3].read_bytes()).hexdigest())
    print(rounds * 5, "builds", sorted(hashes))
    if len(hashes) != 1:
        raise RuntimeError("Parallel Wasm mismatch")


def prepare(compiler, work, label, libraries):
    cache = work / label
    cache.mkdir()
    env = dict(os.environ, SQUID_CACHE_DIR=str(cache))
    roots = cache / "libraries.sq"
    roots.write_text("".join(f'import * as lib{i} from "ink/{name}"\n'
                             for i, name in enumerate(libraries)))
    bundle = cache / "library.sqdep"
    flags = command(compiler, INK / "tests/codec.sq", "test", work)[4:]
    started = time.monotonic_ns()
    subprocess.run([compiler, "dependencies", roots, bundle, *flags], check=True,
                   stdout=subprocess.DEVNULL, env=env)
    print(f"{label} preparation {(time.monotonic_ns()-started)/1e6:.1f} ms", file=sys.stderr)
    return compiler, env, ["--shared-dependencies", bundle]


def compare(args, work):
    libraries = ("codec", "math")
    entries = ("numeric", "codec", "physics", "hardening")
    if args.physics:
        libraries = ("physics", "physics/scene", "physics/shapes", "physics/rigid")
        entries = ("physics", "prepared-physics", "hardening")
    variants = {"source": (args.compiler, os.environ, []),
                "shared": prepare(args.compiler, work, "shared", libraries)}
    if args.previous:
        variants["previous"] = prepare(args.previous, work, "previous", libraries)
    orders = list(permutations(variants))
    results = csv.writer(sys.stdout, lineterminator="\n")
    results.writerow(["round", "entry", "mode", "workers", "wall_us", "cpu_us", "load_us", "check_us",
                      "shared_modules", "body_elaborations", "body_lowerings", "sha256"])
    checks = {}
    for r in range(args.rounds):
        for name in entries:
            entry = INK / f"tests/{name}.sq"
            for mode in orders[r % len(orders)]:
                compiler, env, flags = variants[mode]
                cmd = command(compiler, entry, "test", work, args.workers) + flags
                cmd[3].unlink(missing_ok=True)
                cpu = cpu_us()
                started = time.monotonic_ns()
                report = subprocess.check_output(cmd, env=env)
                wall = (time.monotonic_ns() - started) // 1000
                record = json.loads(report.splitlines()[-1])
                digest = sha256(cmd[3].read_bytes()).hexdigest()
                results.writerow([r, name, mode, args.workers, wall, cpu_us() - cpu, record["load_us"],
                                  record["check_us"], record["shared_modules"], record["body_elaborations"],
                                  record["body_lowerings"], digest])
                sys.stdout.flush()
                if bool(record["shared_modules"]) != (mode != "source"):
                    raise RuntimeError(f"Unexpected reuse in {name}")
                if digest != checks.setdefault(name, digest):
                    raise RuntimeError(f"Wasm mismatch in {name}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rounds", default=6, type=int)
    parser.add_argument("--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--previous", type=Path, help="Compiler from 6d26d6a3 for a third comparison")
    parser.add_argument("--stability", action="store_true")
    parser.add_argument("--physics", action="store_true", help="Share the Ink physics dependencies")
    parser.add_argument("--workers", type=int, default=0)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        if args.stability:
            stability(args.compiler, Path(tmp), args.rounds)
        else:
            compare(args, Path(tmp))


if __name__ == "__main__":
    main()
