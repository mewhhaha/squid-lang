"""Count user instructions for complete fresh strict builds of an index sort."""
from hashlib import sha256
from itertools import permutations
import json
from pathlib import Path
import runpy
import struct
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root.parent / "2026-12-13-gdev-methods"))
from instructions import compiler_counter
# The counter imports a different module named measure.
harness = runpy.run_path(str(root / "measure.py"))


def main(before, after, variant="merging"):
    name = {"merging": "merged_index_runs.sq", "radix": "radix_indices.sq"}[variant]
    fixture = Path("compiler-goose/tests/fixtures") / name
    source = fixture.read_text()
    guarded = harness["guarded_sort"](source, variant)
    print(json.dumps({tag: sha256(path.read_bytes()).hexdigest() for tag, path in
                      [("before", before), ("after", after), ("fixture", fixture)]}))
    with tempfile.TemporaryDirectory() as tmp:
        entry = Path(tmp) / "main.sq"
        cases = {"before": (before, guarded), "after": (after, guarded), "inferred": (after, source)}
        hashes = {}
        for round_id, order in enumerate(list(permutations(cases)) * 3):
            for tag in order:
                binary, program = cases[tag]
                entry.write_text(program)
                with compiler_counter() as counter:
                    result = harness["build"](binary, entry)
                    instructions, = struct.unpack("Q", counter.read(8))
                assert result.success and result.stats["cachedModules"] == 0
                assert instructions > 0
                digest = sha256(result.wasm).hexdigest()
                assert hashes.setdefault(tag, digest) == digest
                print(json.dumps(dict(round=round_id, tag=tag, instructions=instructions)))
        assert hashes["before"] == hashes["after"]
        print(json.dumps(hashes))


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]), *sys.argv[3:])
