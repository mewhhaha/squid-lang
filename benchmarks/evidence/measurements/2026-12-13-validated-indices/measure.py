"""Measure the cost of checking indices in Wasm loops."""
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from scripts.integration.project_client import ProjectClient


def build(binary, source, checked=False):
    with ProjectClient(executable=str(Path(binary).resolve()), entry=str(source),
                       std_root="std", prelude="std/prelude.sq",
                       runtime_index_checks=checked) as client:
        return client.build(timeout_ms=60000)


def guarded_sort(source, variant):
    if variant == "insertion":
        guards = [
            ("        let prev", "        if j == 0:\n          break\n"),
            ("        if keys[prev]", "        if prev >= n:\n          return 0\n"),
            ("    hash :=", "    if id >= n:\n      return 0\n"),
        ]
    else:
        assert variant == "merging"
        guards = [
            ("    for run in 0..((n + width",
             "    if ids.length != n or dst.length != n:\n      return ids\n"
             "    for idx in ids:\n      if idx >= n:\n        return ids\n"),
            ("          dst[k] := ids[j]", "          if j >= high:\n            break\n"),
        ]
    for read, guard in guards:
        assert source.count(read) == 1
        source = source.replace(read, guard + read)
    return source


def measure(before, after, variant="."):
    root = Path(__file__).resolve().parent
    mesh = root / variant / "mesh.sq"
    if variant == "insertion":
        mesh = Path("compiler-goose/tests/fixtures/sorted_index_runs.sq").resolve()
    elif variant == "merging":
        mesh = Path("compiler-goose/tests/fixtures/merged_index_runs.sq").resolve()
    rejected = build(before, mesh)
    assert not rejected.success and rejected.diagnostics[0]["code"] == "index_proof_required"
    with tempfile.TemporaryDirectory() as tmp:
        guarded = Path(tmp) / "guarded.sq"
        source = mesh.read_text()
        if variant in {"insertion", "merging"}:
            guarded.write_text(guarded_sort(source, variant))
        elif variant in {"generated", "returned"}:
            start = "  let total = 0u32"
            assert source.count(start) == 1
            guard = "  for j in ids:\n    if j >= count:\n      return 0\n"
            guarded.write_text(source.replace(start, guard + start))
        else:
            read = "    let j = ids[k]\n"
            assert source.count(read) == 1
            limit = "positions.length / 3" if variant == "callers" else "count"
            guarded.write_text(source.replace(read, read + f"    if j >= {limit}:\n      return 0\n"))
        metrics = {}
        for tag, binary, entry, checked in [
            ("guarded", before, guarded, False),
            ("runtime", before, mesh, True),
            ("proven", after, mesh, False),
        ]:
            result = build(binary, entry, checked)
            assert result.success, result.diagnostics
            if tag != "proven":
                control = build(after, entry, checked)
                assert control.success and result.wasm == control.wasm
            path = Path(tmp) / (tag + ".wasm")
            path.write_bytes(result.wasm)
            wat = subprocess.check_output(["wasm2wat", "--enable-all", path])
            metrics[tag] = dict(bytes=len(result.wasm), sha256=sha256(result.wasm).hexdigest(),
                                ge_u=wat.count(b"i32.ge_u"), traps=wat.count(b"unreachable"))
        print(json.dumps(metrics), flush=True)
        subprocess.run(["node", root / "measure.mjs", tmp, variant], check=True)


if __name__ == "__main__":
    measure(*sys.argv[1:])
