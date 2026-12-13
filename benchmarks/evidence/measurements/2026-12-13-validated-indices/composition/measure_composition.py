"""Measure Ink's lexicographic ordering and a separate index composition."""
from hashlib import sha256
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

from libraries import prepare, library
from scripts.integration.project_client import ProjectClient

root = Path(__file__).resolve().parent
sys.path.insert(0, str(root.parents[1] / "2026-12-13-gdev-methods"))
from instructions import compiler_counter

ink = Path("../ink/lib").resolve()


def build(binary, std, entry, runtime):
    with ProjectClient(executable=str(binary.resolve()), entry=str(entry),
                       std_root=str(std), prelude=str(std / "prelude.sq"),
                       imports={"ink/": str(ink)}, runtime_index_checks=runtime) as client:
        return client.build(timeout_ms=60000)


def sources():
    mesh = (ink / "mesh.sq").read_text()
    assert sha256(mesh.encode()).hexdigest() == "937c903aa39ed9fc474da3e58a14c91bd993cbfae19c24a606248722fb223bb3"
    assert sha256((ink / "sort.sq").read_bytes()).hexdigest() == "8d077a72aba73b40b445b7fa34494c0d8ef7d71bfb6bde4ecfdd69fae72a52bf"
    typed = (root / "mesh.sq").read_text()
    start, end = "pub func lexicographic", "func coord"
    original = ('import * as sort from "ink/sort"\n\n'
                + typed[typed.index("pub type"):typed.index(start)]
                + mesh[mesh.index(start):mesh.index("// Each vertex")]
                + typed[typed.index(end):])
    join = (root / "compose.sq").read_text()
    guarded = join.replace("    h := h * 31 + xs[b[i]]", """    let k = index.to_u32 i
    if k >= b.length:
      @panic "out of range"
    h := h * 31 + xs[b[k]]""")
    assert guarded != join
    return original, typed, guarded, join


def measure(before, after, directory):
    old, current = prepare(directory)
    entry = directory / "main.sq"
    original, typed, guarded, join = sources()
    for source, code in [(original, "index_proof_required"), (join, "type_mismatch")]:
        entry.write_text(source)
        rejected = build(before, old, entry, False)
        assert not rejected.success and rejected.diagnostics[0]["code"] == code
    entry.write_text(original)
    control = build(after, current, entry, True)
    assert control.success
    broad = 'import * as sort from "std/sort"\n' + typed.replace("index.reorder_f32", "sort.reorder_f32")
    index_only = join.replace('import * as sort from "std/sort"\n', '').replace("sort.order_u32", "index.order_u32")
    checked = """import * as index from "std/index"

io read (values: #[U32]): U32 =>
  return @storage.with_indices values (func domain => return do:
    let $Just position = index.checked domain 1 else:
      break 0
    break domain[position]
  )
"""
    cases = {
        "ink": (before, old, original, True),
        "dynamic": (after, current, typed, True),
        "strict": (after, current, typed, False),
        "broad": (after, current, broad, False),
        "guarded": (before, old, guarded, False),
        "guardedAfter": (after, current, guarded, False),
        "composed": (after, current, join, False),
        "indexOnly": (after, current, index_only, False),
        "checked": (before, old, checked, False),
        "checkedAfter": (after, current, checked, False),
    }
    programs = {}
    modules = {}
    counts = {tag: [] for tag in cases}
    order = list(cases)
    for r in range(16):
        for tag in order:
            compiler, snapshot, source, runtime = cases[tag]
            entry.write_text(source)
            with library(snapshot) as std, compiler_counter() as counter:
                result = build(compiler, std, entry, runtime)
                value, = struct.unpack("Q", counter.read(8))
            assert result.success, result.diagnostics
            assert value > 0 and result.stats["cachedModules"] == 0
            counts[tag].append(value)
            modules[tag] = result.stats["freshModules"]
            info = dict(bytes=len(result.wasm), sha256=sha256(result.wasm).hexdigest())
            assert programs.setdefault(tag, info) == info
            if tag == "ink":
                assert control.wasm == result.wasm
            if r == 0:
                (directory / (tag + ".wasm")).write_bytes(result.wasm)
        order.append(order.pop(0))
        if r == 7:
            order.reverse()
    assert programs["strict"] == programs["broad"]
    assert programs["composed"] == programs["indexOnly"]
    assert programs["guarded"] == programs["guardedAfter"]
    assert programs["checked"] == programs["checkedAfter"]
    data = json.loads(subprocess.check_output(["node", root / "run.mjs", directory]))
    data.update(programs=programs, modules=modules, instructions=counts,
                baseline=sha256(before.read_bytes()).hexdigest(), candidate=sha256(after.read_bytes()).hexdigest())
    print(json.dumps(data, indent=2))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        measure(Path(sys.argv[1]), Path(sys.argv[2]), Path(tmp))
