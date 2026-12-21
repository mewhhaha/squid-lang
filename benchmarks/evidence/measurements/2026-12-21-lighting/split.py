"""Split emission at the eight-worker pool allocation, outside the main benchmark."""
import bisect
import csv
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from paired import INK, SWITCH, command, digest


def split(timestamps, emit_us):
    opening, *clocks = map(int, timestamps.split())
    assert opening and len(clocks) < 65536
    # Find the two compiler clock reads that surround the allocation and
    # reproduce the exact duration reported by the compiler in microseconds.
    hits = []
    for start in clocks:
        if start >= opening:
            break
        end = bisect.bisect_left(clocks, start + emit_us * 1000)
        if end < len(clocks) and clocks[end] > opening and (clocks[end] - start) // 1000 == emit_us:
            hits.append((start, clocks[end]))
    assert hits and hits[-1][0] - hits[0][0] < 2000, hits
    start, end = hits[0]
    return (opening - start) // 1000, (end - opening) // 1000


def measure(probe, library, work):
    cmd = command(probe, INK / "examples/d2_lighting.sq", "build", work)
    output = csv.writer(sys.stdout, lineterminator="\n")
    output.writerow(["round", "variant", "pre_pool_us", "from_pool_us", "emit_us"])
    order = ["late", "early"]
    for index in range(32):
        for label in order:
            env = dict(os.environ, LD_PRELOAD=str(library))
            env.pop(SWITCH, None)
            env.pop("SQUID_EMIT_TRACE", None)
            if label == "early":
                env[SWITCH] = "1"
            cmd[3].unlink(missing_ok=True)
            result = subprocess.run(cmd, capture_output=True, env=env, check=True, timeout=60)
            assert digest(cmd[3]) == "e6f85023946ceac4f5d1afe8d4322659105015b837f2f7b73cbadffb225f2e06"
            emit = json.loads(result.stdout.splitlines()[-1])["emit_us"]
            output.writerow([index, label, *split(result.stderr, emit), emit])
        order.reverse()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as work:
        measure(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve(), Path(work))
