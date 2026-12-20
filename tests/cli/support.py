"""Locate the checkout toolchain and run its public commands."""
import os
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
CLI = ROOT / "build/squid"
COMPILER = Path(os.environ.get("SQUIDC_BIN", ROOT / "compiler-goose/build/squidc-goose"))
sys.path.insert(0, str(ROOT))
from scripts.integration.project_client import ProjectClient


def cli(*args, status=0):
    proc = subprocess.run([CLI, *args], capture_output=True, text=True, timeout=60)
    if proc.returncode != status:
        raise AssertionError((args, proc.returncode, proc.stdout, proc.stderr))
    return proc.stdout.strip()
