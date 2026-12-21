"""Check code generation, pool startup and headless behavior outside timed runs."""
import csv
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

from compare import INK, ROOT, EXPECTED, command, digest


def check(work, compilers):
    output = csv.writer(sys.stdout, lineterminator="\n")
    output.writerow(["entry", "variant", "workers", "queued", "opens", "serial_before", "wasm"])
    env = dict(os.environ, SQUID_EMIT_TRACE="1")
    env.pop("SQUID_FIXED_START", None)
    for entry, expected in EXPECTED.items():
        for label, compiler in compilers.items():
            for workers in (0, 1, 2, 4, 8, 16):
                cmd = command(compiler, INK / "examples" / f"{entry}.sq", "build", work, workers)
                cmd[3].unlink(missing_ok=True)
                result = subprocess.run(cmd, check=True, capture_output=True, env=env, text=True)
                trace = re.search(r"emit_trace: total_q=(\d+) opens=(\d+) chunks=\d+ pre=(\d+)", result.stderr)
                if not trace or digest(cmd[3]) != expected:
                    raise RuntimeError((entry, label, workers, result.stderr))
                output.writerow([entry, label, workers, *trace.groups(), expected])

        # All variants and worker counts produced the exact same module.
        wasm = work / "app.wasm"
        subprocess.run(["wasm-validate", wasm], check=True)
        for args in CALLS[entry]:
            value = subprocess.check_output([ROOT / "build/squid", "run", wasm, *args], text=True)
            print(*args, value.strip(), file=sys.stderr)


CALLS = {
    "d2_lighting": [("test_d2_lighting_room",)],
    "cinematic": [("cinematic", "0.0"), ("cinematic", "4.5"), ("cinematic", "6.0")],
}
if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as work:
        check(Path(work), {"release": Path(sys.argv[1]), "candidate": Path(sys.argv[2])})
