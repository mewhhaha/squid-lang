#!/usr/bin/env python3
"""Build every program of compiler-goose/tests/fixtures and compare with the record.

tests/fixtures/expected.json holds the recorded baseline for each program:
the exit code, the SHA-256 and size of the Wasm, and the JSON records without
clocks, memory counts and `symbol_bytes` (which counts the absolute path).

Usage: python3 compiler-goose/tools/test_fixtures.py [--compiler EXE] [NAME ...]
       --record EXE writes expected.json from that compiler instead.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
REPOSITORY = ROOT.parent
FIXTURES = ROOT / "tests/fixtures"
EXPECTED = FIXTURES / "expected.json"
DROPPED = ("memory", "memory_scope", "phase_profile", "symbol_bytes")


def build(compiler, name, scratch, index=0):
    """The normalized outcome of build-project for one fixture."""
    output = Path(scratch) / f"out-{index}.wasm"
    if output.exists():
        output.unlink()
    result = subprocess.run(
        [str(compiler), "build-project", str(FIXTURES / name), str(output),
         "--std-root", str(REPOSITORY / "std"), "--prelude", str(REPOSITORY / "std/prelude.sq")],
        capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=600)
    text = result.stdout.replace(str(FIXTURES) + "/", "").replace(str(REPOSITORY) + "/", "")
    records = []
    for line in text.splitlines():
        record = json.loads(line)
        for key in list(record):
            if key.endswith("_us") or key in DROPPED:
                del record[key]
        records.append(record)
    outcome = {"exit": result.returncode, "records": records}
    if output.exists():
        data = output.read_bytes()
        outcome["wasm_sha256"] = hashlib.sha256(data).hexdigest()
        outcome["wasm_bytes"] = len(data)
    if result.stderr.strip():
        outcome["stderr"] = result.stderr.strip()
    return outcome


def names():
    return sorted(str(path.relative_to(FIXTURES)) for path in FIXTURES.rglob("*.sq"))


def default_jobs(count: int) -> int:
    return max(1, min(count, os.cpu_count() or 4, 16))


def build_batch(compiler, selected, scratch, jobs):
    items = list(enumerate(selected))
    workers = min(jobs, max(1, len(items)))
    if workers == 1:
        return [(name, build(compiler, name, scratch, idx)) for idx, name in items]
    with ThreadPoolExecutor(max_workers=workers) as pool:
        return list(pool.map(lambda item: (item[1], build(compiler, item[1], scratch, item[0])), items))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("names", nargs="*")
    parser.add_argument("--compiler", type=Path, default=ROOT / "build/squidc-goose")
    parser.add_argument("--record", type=Path, help="write expected.json from this compiler")
    parser.add_argument("--jobs", type=int, default=None, help="parallel worker count")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="squid-fixtures-") as scratch:
        if args.record:
            selected = names()
            jobs = default_jobs(len(selected)) if args.jobs is None else args.jobs
            if jobs < 1:
                raise SystemExit("--jobs must be positive")
            programs = dict(build_batch(args.record.resolve(), selected, scratch, jobs))
            EXPECTED.write_text(json.dumps({"programs": programs, "differences": {}}, indent=1, sort_keys=True) + "\n")
            print(f"recorded {len(programs)} programs")
            return
        expected = json.loads(EXPECTED.read_text())
        selected = args.names or names()
        jobs = default_jobs(len(selected)) if args.jobs is None else args.jobs
        if jobs < 1:
            raise SystemExit("--jobs must be positive")
        failed = 0
        to_build = []
        wants = {}
        for name in selected:
            want = json.loads(json.dumps(expected["programs"].get(name)))
            if want is None:
                print(f"{name}: no record")
                failed += 1
                continue
            for change in expected["differences"].get(name, []):
                record = want["records"][change["record"]]
                if "expected" in change:
                    assert record[change["counter"]] == change["expected"], (name, change)
                record[change["counter"]] = change["actual"]
            wants[name] = want
            to_build.append(name)
        for name, got in build_batch(args.compiler.resolve(), to_build, scratch, jobs):
            want = wants[name]
            if got != want:
                failed += 1
                detail = [key for key in sorted(set(got) | set(want)) if got.get(key) != want.get(key)]
                print(f"{name}: differs in {', '.join(detail)}")
                if "records" in detail:
                    for index, (left, right) in enumerate(zip(got["records"], want["records"])):
                        keys = [key for key in sorted(set(left) | set(right)) if left.get(key) != right.get(key)]
                        if keys:
                            print(f"  record {index}: " + "; ".join(
                                f"{key}: {json.dumps(left.get(key))[:80]} (recorded {json.dumps(right.get(key))[:80]})" for key in keys[:4]))
        extra = sorted(set(expected["programs"]) - set(names())) if not args.names else []
        for name in extra:
            print(f"{name}: recorded, but the program is gone")
        print(f"{len(selected) - failed} of {len(selected)} fixtures match the record")
        if failed or extra:
            sys.exit(1)


if __name__ == "__main__":
    main()
