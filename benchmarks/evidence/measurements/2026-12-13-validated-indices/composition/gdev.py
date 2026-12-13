"""Interleave uncached Gdev builds with each compiler's own standard library."""
from contextlib import chdir
from hashlib import sha256
import json
from pathlib import Path
import struct
import sys
import tempfile

from libraries import prepare, library

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "2026-12-13-gdev-methods"))
from instructions import compiler_counter, digest, measure


def compare(before, after, inputs, directory):
    old, current = prepare(directory)
    roots = {"before": old, "after": current}
    compilers = {"before": before, "after": after}

    def identity():
        meta = {}
        for tag, folder in roots.items():
            with chdir(directory), library(folder):
                assert Path("std/prelude.sq").is_file()
                meta[tag] = dict(inputs=digest(inputs), compiler=sha256(compilers[tag].read_bytes()).hexdigest())
        return meta

    meta = identity()
    print(json.dumps(meta), flush=True)
    for pair in range(12):
        for tag in list(roots)[::(-1)**pair]:
            with chdir(directory), library(roots[tag]), compiler_counter() as counter:
                row = measure(compilers[tag], inputs, False, False)
                instructions, = struct.unpack("Q", counter.read(8))
            assert instructions > 0
            print(json.dumps(dict(pair=pair, tag=tag, instructions=instructions, **row)), flush=True)
    assert meta == identity()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        compare(*(Path(p).resolve() for p in sys.argv[1:]), Path(tmp))
