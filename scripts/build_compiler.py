#!/usr/bin/env python3
"""Build a Squid compiler under the shared compiler artifact lease."""

import argparse
from pathlib import Path
import shutil
import sys
import tempfile

if __package__:
    from .compiler_lease import compiler_lease
    from .compiler_phase import Cancellation, cancel_on_signal, run_phase, show_log_tails
else:
    from compiler_lease import compiler_lease
    from compiler_phase import Cancellation, cancel_on_signal, run_phase, show_log_tails

ROOT = Path(__file__).resolve().parents[1]
RELEASE_COMPILER = "compiler-goose/build/squidc-goose"
DEVELOPMENT_COMPILER = RELEASE_COMPILER + "-dev"
PGO_COMPILER = RELEASE_COMPILER + "-pgo"


def build_command(mode="release", extra=()):
    flags = {
        "release": ["--release"],
        # The build driver's default is debug, with no --dev switch of its own.
        "dev": ["--output", DEVELOPMENT_COMPILER],
        "pgo": ["--pgo"],
    }
    return ["sh", "compiler-goose/build.sh", *flags[mode], *extra]


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--dev", dest="mode", action="store_const", const="dev")
    modes.add_argument("--release", dest="mode", action="store_const", const="release")
    modes.add_argument("--pgo", dest="mode", action="store_const", const="pgo")
    parser.set_defaults(mode="release")
    parser.add_argument("--output", type=Path, help="override the compiler executable path")
    parser.epilog = "Other build options are forwarded to compiler-goose/build.sh."
    args, extra = parser.parse_known_args(argv)
    if extra[:1] == ["--"]:
        extra = extra[1:]
    if args.output is not None:
        extra = ["--output", str(args.output), *extra]

    cancellation = Cancellation()
    try:
        with cancel_on_signal(cancellation), compiler_lease(ROOT):
            directory = tempfile.mkdtemp(prefix="compiler-build-", dir=ROOT / "build")
            phase = run_phase(f"{args.mode}-build", build_command(args.mode, extra),
                              directory, ROOT, cancellation=cancellation,
                              interrupt_first=True)
            if phase.code:
                show_log_tails(phase)
                print(f"Build logs: {directory}", file=sys.stderr)
                return phase.code
            for path, output in ((phase.stdout, sys.stdout), (phase.stderr, sys.stderr)):
                with open(path, encoding="utf-8", errors="replace") as log:
                    shutil.copyfileobj(log, output)
            if not any(flag in extra for flag in ("--identity-only", "--help", "-h")):
                default = {"dev": DEVELOPMENT_COMPILER, "release": RELEASE_COMPILER,
                           "pgo": PGO_COMPILER}
                print(f"Compiler executable: {ROOT / (args.output or default[args.mode])}")
    except (OSError, RuntimeError) as error:
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
