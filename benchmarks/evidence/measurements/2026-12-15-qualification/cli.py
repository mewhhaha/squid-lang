"""Measure the whole CLI process and verify the bytes delivered by checked builds."""
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import tempfile
from time import perf_counter_ns

HERE = Path(__file__).resolve().parent
CLI = Path("tools/squid-cli/target/release/squid")
COMPILER = Path("compiler-goose/build/squidc-goose")
STATE = HERE.parent / "2026-12-15-evidence" / "state.sq"


def measure(path):
    env = dict(os.environ, SQUID_HOME=str(Path.cwd()), SQUIDC_BIN=str(COMPILER.resolve()))
    ordinary = [CLI, "build", STATE, path]
    checked = ordinary + ["--json", "--function", "run", "--require", "no-indirect",
                          "--max-scratch", "48", "--max-journal", "0"]
    cases = [("ordinary", ordinary), ("checked", checked)]
    samples = []
    hashes = set()
    for i in range(10):
        sample = {}
        for tag, command in cases:
            start = perf_counter_ns()
            result = subprocess.run(command, env=env, capture_output=True, check=True)
            sample[tag] = round((perf_counter_ns() - start) / 1e6, 3)
            digest = sha256(path.read_bytes()).hexdigest()
            hashes.add(digest)
            if tag == "checked":
                proof = json.loads(result.stdout)
                assert proof["success"] and proof["wasm"] == digest
                assert proof["upperBytes"]["scratch"] == 48
        if i:
            samples.append(sample)
        cases.reverse()
    assert len(hashes) == 1
    failed = subprocess.run(checked[:-3] + ["47"], env=env, capture_output=True)
    assert failed.returncode == 1
    assert b"state.sq:6:20" in failed.stderr and not json.loads(failed.stdout)["success"]
    assert sha256(path.read_bytes()).hexdigest() == digest
    return dict(binary=sha256(CLI.read_bytes()).hexdigest(), wasm=digest, elapsedMs=samples)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        print(json.dumps(measure(Path(tmp) / "state.wasm"), indent=2))
