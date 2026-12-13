"""Fresh compilation of one index lookup and an import with unused array helpers."""
from hashlib import sha256
import json
from pathlib import Path
import struct
import sys
import tempfile

from scripts.integration.project_client import ProjectClient

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "2026-12-13-gdev-methods"))
from instructions import compiler_counter

lookup = """import * as index from "std/index"

io read (values: #[U32]): U32 =>
  return @storage.with_indices values (func domain => return do:
    let $Just position = index.checked domain 1 else:
      break 0
    break domain[position]
  )
"""
use_one = """import * as lib from "./lib"

io read (values: #[U32]): U32 =>
  return lib.count0 values
"""


def measure(directory, binaries):
    (directory / "lib.sq").write_text("".join(
        f"pub func count{i} (xs: #[U32]): U32 =>\n  return @storage.length xs\n"
        for i in range(512)
    ))
    entry = directory / "main.sq"
    for case, source in [("lookup", lookup), ("helpers", use_one)]:
        entry.write_text(source)
        hashes = set()
        for pair in range(12):
            for tag in list(binaries)[::(-1)**pair]:
                with compiler_counter() as counter:
                    with ProjectClient(executable=str(binaries[tag].resolve()), entry=str(entry),
                                       std_root="std", prelude="std/prelude.sq") as client:
                        result = client.build(timeout_ms=60000)
                    count, = struct.unpack("Q", counter.read(8))
                assert result.success, result.diagnostics[:1]
                assert count > 0 and result.stats["cachedModules"] == 0
                digest = sha256(result.wasm).hexdigest()
                hashes.add(digest)
                assert len(hashes) == 1
                print(json.dumps(dict(case=case, pair=pair, tag=tag, instructions=count,
                                      modules=result.stats["freshModules"], wasm=digest)))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        measure(Path(tmp), dict(baseline=Path(sys.argv[1]), candidate=Path(sys.argv[2])))
