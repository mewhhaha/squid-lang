"""Verify the unchanged Ink sort module at both algorithm cutoffs."""
from hashlib import sha256
from pathlib import Path
import subprocess
import sys
import tempfile

from scripts.integration.project_client import ProjectClient

root = Path(__file__).resolve().parent
ink = Path("../ink/lib").resolve()


def compile_sort(binary, runtime):
    with ProjectClient(executable=str(binary.resolve()), entry=str(root / "ink.sq"),
                       std_root="std", prelude="std/prelude.sq",
                       imports={"ink/": str(ink)}, runtime_index_checks=runtime) as client:
        return client.build(timeout_ms=60000)


def verify(before, after):
    source = (ink / "sort.sq").read_bytes()
    assert sha256(source).hexdigest() == "8d077a72aba73b40b445b7fa34494c0d8ef7d71bfb6bde4ecfdd69fae72a52bf"
    rejected = compile_sort(before, False)
    assert not rejected.success
    diagnostic = rejected.diagnostics[0]
    assert diagnostic["code"] == "index_proof_required"
    assert source[diagnostic["start"]:].startswith(b"next[at] := id")
    checked = compile_sort(before, True)
    control = compile_sort(after, True)
    strict = compile_sort(after, False)
    for result in checked, control, strict:
        assert result.success, result.diagnostics
    assert checked.wasm == control.wasm
    with tempfile.TemporaryDirectory() as tmp:
        for name, result in [("runtime", checked), ("strict", strict)]:
            path = Path(tmp) / (name + ".wasm")
            path.write_bytes(result.wasm)
            print(name, len(result.wasm), sha256(result.wasm).hexdigest(), flush=True)
            subprocess.run(["node", root / "ink.mjs", path], check=True)


if __name__ == "__main__":
    verify(*map(Path, sys.argv[1:]))
