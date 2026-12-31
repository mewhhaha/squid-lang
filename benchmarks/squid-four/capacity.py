"""Measure native limits on literal emission and build an isolated comparison tool."""
import argparse
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile

from common import digest, write_json
from guest import AOT

WTIME = "47afe32494665893ec676c0fc2d19ba48904875c"


def fingerprint(tool):
    return digest(tool.read_bytes())


def profile(tool, module, work):
    counts = work / "counts"
    counts.unlink(missing_ok=True)
    result = subprocess.run([tool, module, "-o", work / "probe.so", *AOT, "--count-blocks", counts],
                            capture_output=True)
    instructions = None
    if counts.exists():
        with counts.open("rb") as source:
            magic, _, instructions = struct.unpack("<8sQQ", source.read(24))
        assert magic == b"WTCOUNT1" and counts.stat().st_size == 4096 + 4 * instructions
    return result, instructions


def run(args):
    tool = Path(shutil.which("wtime-aot")).resolve()
    src = args.out.resolve()
    src.mkdir(parents=True, exist_ok=False)
    with subprocess.Popen(["git", "-C", args.wtime, "archive", WTIME], stdout=subprocess.PIPE) as archive:
        subprocess.run(["tar", "-xf", "-", "-C", src], stdin=archive.stdout, check=True)
        assert not archive.wait()

    entry = src / "src/wtime_aot.goose"
    old = entry.read_text()
    reader = "if native { 67108864 } else"
    parser = "return wtype::limits_large_aot();"
    assert old.count(reader) == old.count(parser) == 1
    assert b"max_instructions: 40000000" in (src / "src/types/features.goose").read_bytes()
    literal = args.literal.resolve()
    app = dict(wasm=fingerprint(literal), bytes=literal.stat().st_size)
    assert 67108864 < app["bytes"] <= 100663296
    table = {}
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        for label, size, instructions, checks in (("pinned", 64, 40, 10), ("input", 96, 40, 10),
                                                   ("instructions", 96, 60, 10), ("comparison", 96, 60, 60)):
            if label != "pinned":
                # Raise finite module budgets for the x64 compiler only. Keep
                # all other validation, Wasm budgets and guest flags intact.
                limits = "var lim = wtype::limits_large_aot(); lim.max_module_bytes = 100663296; "
                if instructions == 60:
                    limits += "lim.max_instructions = 60000000; "
                if checks == 60:
                    limits += "lim.max_type_work = 60000000; "
                entry.write_text(old.replace(reader, "if native { 100663296 } else")
                                 .replace(parser, limits + "return lim;"))
                subprocess.run([sys.executable, "-B", "scripts/build.py", "--target", "wtime-aot",
                                "--goosew", args.goosew.resolve(), "--wtime-aot", args.previous.resolve()],
                               cwd=src, check=True)
                tool = src / "build/wtime-aot"
            table[label] = dict(input_bytes=size * 1024**2, instructions=instructions * 10**6, type_work=checks * 10**6,
                                entry=fingerprint(entry), tool=fingerprint(tool.with_name("wtime-aot.host.elf")))
            result, count = profile(tool, literal, work)
            table[label]["exit"] = result.returncode
            if count is not None:
                assert app.setdefault("instructions", count) == count
            if label != "comparison":
                message = {"pinned": b"maximum module limit (67108864 B)", "input": b"module instruction limit",
                           "instructions": b"type validation work budget exhausted"}[label]
                assert result.returncode == 4 and message in result.stderr, result.stderr[-400:]
            else:
                # The fourth trial can fail later in the host. Record that outcome
                # separately from the unprofiled execution comparison.
                table[label]["host_failure"] = b"Host: host failure" in result.stderr
    write_json(args.report, dict(wtime=WTIME, literal=app, limits=table, goosew=fingerprint(args.goosew),
                                previous=fingerprint(args.previous)))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("wtime", type=Path, help="repository containing the pinned wtime revision")
    cli.add_argument("out", type=Path, help="new directory outside all checkouts")
    cli.add_argument("literal", type=Path, help="unchanged CLI from the literal audit")
    cli.add_argument("report", type=Path)
    cli.add_argument("--goosew", type=Path, required=True)
    cli.add_argument("--previous", type=Path, required=True)
    run(cli.parse_args())
