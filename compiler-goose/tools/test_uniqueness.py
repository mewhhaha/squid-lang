#!/usr/bin/env python3
"""Check the uniqueness pass against the recorded diagnostic baselines.

Each program in compiler-goose/tests/uniqueness is built as one file, with no
prelude. It may not get a lex, parse or check diagnostic, and its lowering
diagnostics must match tests/uniqueness/expected.json: code, span, message,
count, and order. The pass runs after
lowering, so `build` reaches it whether or not a backend follows. A run that
ends without a compilation record (a crash) fails.

The programs named g are about the rules every function has: its result is
the caller's alone, and a call only borrows its arguments. The programs
named h are about what stays while `=` exists: what a store may keep,
function values, and a closure that gives back what it captured after the
call it was written for. The programs named i are about `own` in function
types: lambdas and function values that take a parameter over. The programs
named j take a value apart into parts of its own, and bind names that borrow
a value and give it back. The programs named k are about a borrowed value
without a name (an argument, what a plain value is read out of, what a loop
walks), which is given back when the expression or the loop around it is
done, and about two names that borrow from one local. The programs named l
give a field of a local to an `own` parameter and put something back in it.
The programs named m are about values whose type is not known yet: a
parameter without a type is given only when it was taken over, and a
function held in a field of a record that is not known yet is called like
any function value. The programs named n are about a view, which borrows
the field it is made of, about fields of a function's own local that leave
in its result, and about an arm of a `case` or an `if` that names a local at
its last read, which moves it.

Usage: python3 compiler-goose/tools/test_uniqueness.py [--compiler EXE] [NAME ...]
       --record EXE writes expected.json from that compiler instead.
"""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

if __package__:
    from .reference_cases import job_limit, run_cases
else:
    from reference_cases import job_limit, run_cases

ROOT = Path(__file__).resolve().parents[1]
LAWS = ROOT / "tests/uniqueness"
EXPECTED = LAWS / "expected.json"


def diagnostics(compiler, source, output):
    result = subprocess.run([str(compiler), "build", str(source), str(output)], capture_output=True, text=True,
                            stdin=subprocess.DEVNULL, timeout=120)
    frontend, lowering = [], []
    if '"kind":"compilation"' not in result.stdout:
        raise SystemExit(f"{compiler} ended without a compilation record for {source.name}: {result.stderr.strip()[:300]}")
    for line in result.stdout.splitlines():
        try:
            record = json.loads(line)
        except ValueError:
            raise SystemExit(f"{compiler} printed a line that is not JSON for {source.name}: {line[:200]}")
        if record.get("kind") != "diagnostic":
            continue
        item = [record.get("code"), record.get("start"), record.get("end"), record.get("message")]
        if record.get("stage") == "lower":
            lowering.append(item)
        elif record.get("stage") in ("lex", "parse", "check"):
            frontend.append(item)
    return frontend, lowering


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("names", nargs="*")
    parser.add_argument("--compiler", type=Path, default=ROOT / "build/squidc-goose")
    parser.add_argument("--record", type=Path, help="write expected.json from this compiler")
    parser.add_argument("--jobs", type=int, default=None, help="parallel worker count")
    args = parser.parse_args()
    jobs = job_limit(args.jobs)
    every = sorted(path.stem for path in LAWS.glob("*.sq"))
    names = every if args.record else args.names or every
    compiler = args.record or args.compiler
    if not args.record:
        expected = json.loads(EXPECTED.read_text())
    with tempfile.TemporaryDirectory(prefix="squid-uniqueness-") as scratch:
        def one(name):
            return name, diagnostics(compiler, LAWS / f"{name}.sq", Path(scratch) / f"{name}.wasm")

        results = run_cases(names, one, jobs)
        if args.record:
            record = {}
            for name, (frontend, lowering) in results:
                if frontend:
                    raise SystemExit(f"{name}: frontend diagnostics {[item[0] for item in frontend]}")
                record[name] = lowering
            EXPECTED.write_text(json.dumps(record, indent=1, sort_keys=True) + "\n")
            print(f"recorded {len(record)} programs")
            return
        wrong = rejected = accepted = 0
        for name, (frontend, lowering) in results:
            problems = []
            if name not in expected:
                problems.append("no record")
            if frontend:
                problems.append(f"frontend diagnostics {[item[0] for item in frontend]}")
            if lowering != expected.get(name):
                problems.append(f"got {[item[:3] for item in lowering]}, recorded {[item[:3] for item in expected.get(name, [])]}")
            if problems:
                wrong += 1
                print(f"{name}: {'; '.join(problems)}")
            elif lowering:
                rejected += 1
            else:
                accepted += 1
        print(f"uniqueness: {rejected + accepted} of {len(names)} programs match the record ({rejected} with rejections, {accepted} accepted)")
    if wrong:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
