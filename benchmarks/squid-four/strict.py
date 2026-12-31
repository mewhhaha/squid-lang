"""Try every original Squid-TS entry with ordinary checked-body fallback disabled."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile

from common import COMPILER, STD, check_client, digest
from measure import BUDGETS, LIMIT, inventory


def attempt(compiler, root, entry, test, out):
    command = [compiler, "build-project", root / entry, out, "--std-root", STD, "--prelude", STD / "prelude.sq",
               *BUDGETS, "--inference-budget", str(LIMIT), "--frontend-workers", "1", "--semantic-workers", "1",
               "--squid-three-only"]
    if test:
        command.append("--test")
    run = subprocess.run(command, env={}, capture_output=True, timeout=3600)
    record = json.loads(run.stdout.splitlines()[0])
    if not run.returncode:
        assert record["success"]
        subprocess.run(["wasm-validate", "--enable-all", out], check=True)
        return dict(ok=True, wasm=digest(out.read_bytes()), bytes=out.stat().st_size)
    # A compiler crash or an ordinary type error is never a successful refusal.
    assert run.returncode > 0 and not out.exists()
    reason = re.fullmatch(r"Direct backend: squid-three-only cannot lower ([\w-]+)", record["message"])
    assert reason, record["message"]
    return dict(ok=False, reason=reason[1], status=run.returncode)


def run(compiler, ts):
    check_client(ts)
    binary = digest(compiler.read_bytes())
    entries, inputs = inventory(ts)
    with tempfile.TemporaryDirectory() as temp:
        for i, (entry, test) in enumerate(entries.items()):
            result = attempt(compiler, ts, entry, test, Path(temp) / f"{i}.wasm")
            yield dict(compiler=binary, inputs=inputs["sha256"], entry=str(entry), **result)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("ts", type=Path)
    cli.add_argument("--compiler", type=Path, default=COMPILER)
    args = cli.parse_args()
    for row in run(args.compiler.resolve(), args.ts.resolve()):
        print(json.dumps(row), flush=True)
