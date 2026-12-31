"""Shared paths, input checks and commands for disposable Squid-TS builds."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
SQUID = HERE.parents[1]
STD = SQUID / "std"
FOUR = SQUID / "compiler-four"
sys.path.insert(0, str(FOUR))
TS_REV = "8cee18e8d076d29192b02a1127c56c181f09da34"
COMPILER = SQUID / "compiler-goose/build/squidc-goose"


def digest(data):
    return hashlib.sha256(data).hexdigest()


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")


def check_client(ts):
    def git(*args):
        return subprocess.check_output(["git", "-C", ts, *args], text=True).strip()
    if git("rev-parse", "HEAD") != TS_REV or git("status", "--porcelain", "--", "src", "tests", "lib", "tools",
                                               "squid.json"):
        raise ValueError(f"expected a clean Squid-TS checkout at {TS_REV}")


def copy_client(ts, dest, *, full=True):
    check_client(ts)
    dest.mkdir(parents=True, exist_ok=False)
    shutil.copy2(ts / "squid.json", dest)
    for name in (("src", "tests", "tools", "lib") if full else ("src",)):
        shutil.copytree(ts / name, dest / name, ignore=shutil.ignore_patterns("__pycache__"))


def compile_guest(compiler, source, output, *options, reports=None):
    cmd = [compiler.resolve(), "build-project", source.resolve(), output.resolve(), "--std-root", STD,
           "--prelude", STD / "prelude.sq", "--inference-budget", "100000000", "--profile",
           "--frontend-workers", "1", "--semantic-workers", "1",
           "--heap-mb", "128", "--transport-mb", "64", "--stack-mb", "64", *options]
    start = time.perf_counter_ns()
    res = subprocess.run(cmd, capture_output=True, env={}, timeout=300)
    elapsed = time.perf_counter_ns() - start
    if res.returncode:
        raise RuntimeError(source.name, res.stdout[:1300], res.stderr[-400:])
    if reports is not None:
        reports.extend(line.decode() for line in res.stderr.splitlines() if line.startswith(b"three: "))
    record = json.loads(res.stdout)
    assert record["success"]
    subprocess.run(["wasm-validate", output], check=True)
    stats = {k: record[k] for k in ("files", "source_bytes", "syntax_nodes", "core_nodes", "emitted_functions",
                                    "wasm_bytes", "total_us", "check_us", "lower_us", "emit_us")}
    return dict(stats, wall_us=elapsed // 1000, sha256=digest(output.read_bytes()))
