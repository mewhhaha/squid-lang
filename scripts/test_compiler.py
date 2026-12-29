#!/usr/bin/env python3
"""Run the native Squid compiler gate, guest suites, or a debug test cycle."""

import argparse
from dataclasses import asdict, dataclass
from datetime import datetime, timezone
from functools import partial
import json
import math
import os
from pathlib import Path
import sys
import tempfile
import threading
import time

if __package__:
    from .build_compiler import ROOT, DEVELOPMENT_COMPILER, RELEASE_COMPILER, build_command
    from .compiler_gate_state import failed_guest_files, recent_failures, repo_test_path, write_json
    from .compiler_lease import compiler_lease
    from .compiler_phase import Cancellation, cancel_on_signal, run_phase, show_log_tails, together
else:
    from build_compiler import ROOT, DEVELOPMENT_COMPILER, RELEASE_COMPILER, build_command
    from compiler_gate_state import failed_guest_files, recent_failures, repo_test_path, write_json
    from compiler_lease import compiler_lease
    from compiler_phase import Cancellation, cancel_on_signal, run_phase, show_log_tails, together

MAX_JOBS = 16
REFERENCE_CHECKS = (
    ("reference-direct", "compiler-goose/tools/test_direct.py"),
    ("reference-uniqueness", "compiler-goose/tools/test_uniqueness.py"),
    ("reference-fixtures", "compiler-goose/tools/test_fixtures.py"),
)
VERIFIERS = ("goosehash_constants", "lexer_pow10", "bytes_pow10")
TOOLING_COMMAND = ["python3", "-m", "unittest", "discover", "-s", "tests/tooling",
                   "-p", "test_*.py"]


@dataclass
class Step:
    name: str
    command: list[str]
    cwd: Path = Path(".")
    guests: tuple[str, ...] = ()
    compiler: str | None = None
    parallel_group: str | None = None


class GateFailure(RuntimeError):
    def __init__(self, message, code):
        super().__init__(message)
        self.code = code


def default_jobs():
    cpus = len(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else os.cpu_count()
    return min(MAX_JOBS, max(4, int((cpus or 8) * 0.75)))


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--dev", action="store_true", help="build and test the debug compiler")
    modes.add_argument("--guest", action="store_true", help="test the existing release compiler")
    parser.add_argument("--skip-build", action="store_true", help="reuse built compiler and CLI")
    parser.add_argument("--jobs", type=int, default=default_jobs(), metavar=f"1..{MAX_JOBS}")
    parser.add_argument("--filter", help="native test name filter for --dev or --guest")
    parser.add_argument("--preflight", action="append", default=[], metavar="FILE",
                        help="run an extra .sq file before the full gate's CLI tests (repeatable)")
    parser.add_argument("--phase-seconds", type=float)
    parser.add_argument("--budget-seconds", type=float)
    parser.add_argument("--heartbeat-seconds", type=float, default=15)
    parser.add_argument("--timings-dir", default="build/bench/iteration")
    parser.add_argument("files", nargs="*", metavar="FILE")
    args = parser.parse_intermixed_args(argv)
    if not 1 <= args.jobs <= MAX_JOBS:
        parser.error(f"--jobs must be 1 through {MAX_JOBS}")
    if not args.dev and not args.guest and (args.files or args.filter is not None):
        parser.error("The full compiler gate cannot be filtered; use --dev")
    for path in [*args.files, *args.preflight]:
        if not path.endswith(".sq"):
            parser.error(f"Expected a test file: {path}")
    if args.phase_seconds is None:
        args.phase_seconds = 600 if args.dev else 1800
    if args.budget_seconds is None:
        args.budget_seconds = 600 if args.dev else 3600
    for flag in ("phase_seconds", "budget_seconds", "heartbeat_seconds"):
        value = getattr(args, flag)
        if not math.isfinite(value) or value <= 0:
            parser.error(f"--{flag.replace('_', '-')} must be positive")
    args.mode = "development" if args.dev else "guest" if args.guest else "full"
    return args


def test_command(squid, files, jobs, filter_name=None):
    command = [squid, "test", "--jobs", str(jobs), "--bail", "--json"]
    if filter_name is not None:
        command.extend(["--filter", filter_name])
    return [*command, "--", *files]


def plan(args, root=ROOT, preflight=(), squid="squid"):
    compiler = DEVELOPMENT_COMPILER if args.dev else RELEASE_COMPILER

    def guests(name, files, filter_name=None):
        return Step(name, test_command(squid, files, args.jobs, filter_name),
                    guests=tuple(files), compiler=compiler)

    host = Step("goose-host-build", ["python3", "scripts/build_goose_host.py"])
    cli = Step("cli-build", ["python3", "scripts/build_goose_cli.py"])
    if args.dev:
        cli.command.append("--dev")
        steps = [] if args.skip_build else [Step("development-build", build_command("dev")), host, cli]
        return [*steps, guests("focused-guests", args.files or ["tests/std"], args.filter)]

    cli_test = Step("cli-test", ["python3", "tools/squid-cli-goose/test.py"], compiler=compiler)
    steps = []
    if not args.guest:
        steps.append(Step("harness", TOOLING_COMMAND))
        if not args.skip_build:
            steps.extend([Step("release-build", build_command()), host])
        for name in VERIFIERS:
            script = f"compiler-goose/tools/verify_{name}.py"
            if name != "bytes_pow10" or (root / script).is_file():
                steps.append(Step(f"verify-{name}", ["python3", script]))
        concurrent = min(args.jobs, len(REFERENCE_CHECKS))
        workers, extra_workers = divmod(args.jobs, concurrent)
        for index, (name, script) in enumerate(REFERENCE_CHECKS):
            command = ["python3", script, "--jobs", str(workers + (index < extra_workers))]
            steps.append(Step(name, command, parallel_group="references"))
        if not args.skip_build:
            steps.append(cli)
        if preflight:
            steps.append(guests("preflight-regressions", preflight))
        steps.extend([
            cli_test,
            Step("host-test", ["python3", "tools/squid-host-goose/test.py"], compiler=compiler),
            Step("editor-corpus", ["python3", "tools/squid-cli-goose/compare.py"]),
            Step("cli-integration", ["python3", "-m", "unittest", "discover", "-s", "tests/cli"],
                 compiler=compiler),
            # Named one by one: `node --test` passes when a pattern matches no file.
            Step("language-spec", ["node", "--test",
                                   *(f"tests/spec/{name}.test.mjs" for name in
                                     ("bindings", "control", "effects", "ownership", "syntax"))],
                 compiler=compiler),
            guests("guest-rejections", ["tests/cli/rejected"]),
        ])

    if args.files:
        steps.append(guests("guests", args.files, args.filter))
    else:
        steps.append(guests("guests-std", ["tests/std"], args.filter))
        if any(path.is_file() for path in (root / "tests/lang").rglob("*.sq")):
            steps.append(guests("guests-lang", ["tests/lang"], args.filter))
    if args.guest:
        steps.append(cli_test)
    return steps


def group_steps(steps):
    batches = []
    for step in steps:
        if step.parallel_group and batches and batches[-1][0].parallel_group == step.parallel_group:
            batches[-1].append(step)
        else:
            batches.append([step])
    return batches


def collect_preflight(root, failure_path, explicit):
    paths = {}
    for previous in recent_failures(failure_path):
        path = repo_test_path(root, previous)
        if path and (root / path).is_file():
            paths[path] = None
        if len(paths) >= 8:
            break
    paths.update(dict.fromkeys(explicit))
    return list(paths)


def update_recent_failures(path, phase, step, root, filtered=False):
    try:
        report = json.loads(Path(phase.stdout).read_text(encoding="utf-8"))
    except (UnicodeError, json.JSONDecodeError):
        return
    failed = failed_guest_files(report, root)
    if not failed and phase.code != 0:
        return
    previous = set(recent_failures(path))
    if phase.code == 0 and not filtered:
        covered = [(root / target).resolve() for target in step.guests]
        previous = {
            file for file in previous
            if not any((root / file).resolve().is_relative_to(target) for target in covered)
        }
    write_json(path, sorted(previous.union(failed)))
    if failed:
        print(f"Saved for preflight: {', '.join(failed)}", file=sys.stderr)


def run_gate(args, root=ROOT):
    directory = (root / args.timings_dir).resolve()
    directory.mkdir(parents=True, exist_ok=True)
    started = time.monotonic()
    report = {
        "mode": args.mode, "jobs": args.jobs, "budget_seconds": args.budget_seconds,
        "phase_seconds": args.phase_seconds, "started_at": datetime.now(timezone.utc).isoformat(),
        "wall_seconds": 0, "success": False, "active": [], "phases": [],
    }
    cancellation = Cancellation(deadline=started + args.budget_seconds)
    report_lock = threading.Lock()
    failure_path = directory / "recent-failures.json"

    with cancel_on_signal(cancellation), compiler_lease(root):
        run_directory = Path(tempfile.mkdtemp(prefix="run-", dir=directory))

        def flush():
            report["wall_seconds"] = time.monotonic() - started
            write_json(run_directory / "timings.json", report)
            write_json(directory / "timings.json", report)

        def run_step(step, token):
            if reason := token.reason():
                raise GateFailure(f"Compiler gate {reason} before {step.name}",
                                  124 if reason == "budget" else 130)
            with report_lock:
                report["active"].append(step.name)
                flush()
            try:
                env = {"SQUID_BIN": squid}
                if step.compiler:
                    if not (root / step.compiler).is_file():
                        raise GateFailure(f"Compiler executable missing: {root / step.compiler}", 1)
                    env.update(SQUIDC_BIN=str(root / step.compiler), SQUID_HOME=str(root))
                phase = run_phase(step.name, step.command, run_directory, root / step.cwd,
                                  env, seconds=args.phase_seconds, heartbeat=args.heartbeat_seconds,
                                  cancellation=token, interrupt_first=step.name.endswith("-build")
                                  and step.name != "cli-build")
                with report_lock:
                    record = asdict(phase)
                    if record["stopped"] is None:
                        del record["stopped"]
                    report["phases"].append(record)
            finally:
                with report_lock:
                    report["active"].remove(step.name)
                    flush()
            if step.guests:
                update_recent_failures(failure_path, phase, step, root, args.filter is not None)
                if phase.code == 0:
                    print(Path(phase.stdout).read_text(encoding="utf-8").rstrip(), flush=True)
            if phase.code != 0:
                show_log_tails(phase)
                raise GateFailure(f"{step.name} failed; logs: {run_directory}", phase.code)

        try:
            exe = "squid.exe" if os.name == "nt" else "squid"
            squid = str(root / "build" / exe)
            preflight = collect_preflight(root, failure_path, args.preflight) if args.mode == "full" else ()
            for batch in group_steps(plan(args, root, preflight, squid)):
                if len(batch) == 1 or args.jobs == 1:
                    for step in batch:
                        run_step(step, cancellation)
                else:
                    token = Cancellation(parent=cancellation)
                    together([partial(run_step, step, token) for step in batch], token, args.jobs)
            report["success"] = True
        finally:
            flush()
            print(f"Timing record: {directory / 'timings.json'}", flush=True)


def main(argv=None):
    args = parse_args(argv)
    try:
        run_gate(args)
    except (OSError, RuntimeError) as error:
        print(error, file=sys.stderr)
        return error.code if isinstance(error, GateFailure) else 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
