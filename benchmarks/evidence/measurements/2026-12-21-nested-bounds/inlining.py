"""Isolate V8's inlining decision with identical Wasm and four engine settings."""
from pathlib import Path
import subprocess
import sys
import tempfile

from bench import BODIES, RUNNERS, build

with tempfile.TemporaryDirectory() as work:
    paths = [build(Path(work), 3, BODIES["update"], v) for v in ("before", "after", "control")]
    print("setting,round,before_us,after_us,two_fields_us")
    for setting, flags in [("tiered", []), ("optimizing", ["--no-liftoff"]),
                           ("factor6", ["--no-liftoff", "--wasm-inlining-factor=6"]),
                           ("disabled", ["--no-liftoff", "--no-wasm-inlining"])]:
        cmd = ["node", *flags]
        for path in paths[:2]:
            trace = subprocess.check_output([*cmd, "--trace-wasm-inlining", "-e",
                """const bytes = require('fs').readFileSync(process.argv[1])
                   const api = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports
                   for (let i = 0; i < 2048; i++) {
                     api.run(1024)
                     api["squid:finish_invocation"]()
                   }""", path], text=True)
            print(setting, path.stem, file=sys.stderr)
            for line in trace.splitlines():
                if "[function 0: inlining" in line or "[function 0: emitted" in line:
                    print(line, file=sys.stderr)
        for line in subprocess.check_output([*cmd, RUNNERS / "run.mjs", *paths], text=True).splitlines():
            print(f"{setting},{line}")
