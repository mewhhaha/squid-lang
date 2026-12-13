"""Compile each loop three ways and check the runtime-mode control."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from scripts.integration.project_client import ProjectClient


def build(binary, source, checked):
    with ProjectClient(executable=str(Path(binary).resolve()), entry=str(source),
                       std_root="std", prelude="std/prelude.sq",
                       runtime_index_checks=checked) as client:
        return client.build(timeout_ms=60000)


def compare(before, after, name):
    root = Path(__file__).resolve().parent
    source = root / (name + ".sq")
    rejected = build(before, source, False)
    assert not rejected.success and rejected.diagnostics[0]["code"] == "index_proof_required"
    runtime = build(before, source, True)
    strict = build(after, source, False)
    control = build(after, source, True)
    for result in (runtime, strict, control):
        assert result.success, result.diagnostics
    assert control.wasm == runtime.wasm
    with tempfile.TemporaryDirectory() as tmp:
        metrics = {}
        for tag, result in (("runtime", runtime), ("strict", strict)):
            path = Path(tmp) / (tag + ".wasm")
            path.write_bytes(result.wasm)
            wat = subprocess.check_output(["wasm2wat", "--enable-all", path])
            metrics[tag] = dict(bytes=len(result.wasm),
                                sha256=hashlib.sha256(result.wasm).hexdigest(),
                                ge_u=wat.count(b"i32.ge_u"), traps=wat.count(b"unreachable"))
        print(json.dumps(dict(case=name, **metrics)), flush=True)
        subprocess.run(["node", root / "runtime.mjs", tmp, name], check=True)


if __name__ == "__main__":
    for case in ("rows", "props"):
        compare(sys.argv[1], sys.argv[2], case)
