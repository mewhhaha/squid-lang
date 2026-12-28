"""Locate the checkout toolchain and run its public commands."""
import os
from pathlib import Path
import re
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


def with_calls(wat):
    """Write the copies of `runtime.check` in the text of a module as calls again."""
    copy = r"\s+".join([
        r"local\.get (\d+)", "i32.const 6", "i32.shr_u", "i32.const 16380", "i32.and", "i32.load offset=1024",
        r"local\.get \1", "i32.const 255", "i32.and", "i32.const 4", "i32.shl", "i32.add",
        r"local\.tee (\d+)", "i32.load offset=12", r"local\.get (\d+)", "i32.ne",
        r"if[^\n]*", "unreachable", "end", r"local\.get \2"])
    return re.sub(copy, r"local.get \1 local.get \3 call $runtime.check", wat)


# A check is short enough to go into its callers. The flat owner table folds its base into the generation load.
GENERATION_CHECK = (r"i32\.load offset=(?:12|20492)\s+(?:local\.get \d+\s+(?:i32\.load[^\n]*\s+)?)?i32\.ne\s+"
                    r"if\b[^\n]*\s+unreachable\s+end\b")


def generation_checks(body):
    return body.count("call $runtime.check") + len(re.findall(GENERATION_CHECK, body))


def without_generation_checks(body):
    return re.sub(GENERATION_CHECK, "", body)
