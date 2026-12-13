"""Measure the prelude on a small import graph that qualifies for parallel checking."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import struct
import sys
from tempfile import TemporaryDirectory
import time

from scripts.integration.project_client import ProjectClient

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-13-gdev-methods")
from instructions import compiler_counter


def measure(binary, entry, prelude, overlay):
    with compiler_counter() as counter:
        start = time.monotonic_ns()
        with ProjectClient(executable=str(binary), entry=str(entry), prelude=str(prelude),
                           frontend_workers=4) as client:
            result = client.build(sources=overlay)
            ms = (time.monotonic_ns() - start) / 1e6
        count, = struct.unpack("Q", counter.read(8))
    assert result.success and result.wasm and count > 0
    assert result.stats["freshModules"] == 18 and result.stats["cachedModules"] == 0
    assert result.stats["sourceLoad"]["reusedSyntaxModules"] == 0
    assert not result.stats.get("artifactHit")
    return dict(instructions=count, ms=round(ms, 3), wasm=sha256(result.wasm).hexdigest())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    args = parser.parse_args()
    binaries = dict(baseline=args.baseline.resolve(), candidate=args.candidate.resolve())
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        prelude = root / "prelude.sq"
        prelude.write_bytes(Path("std/prelude.sq").read_bytes())
        imports = []
        for i in range(16):
            (root / f"side{i}.sq").write_text("func apply (x: U32): U32 => return x.count_ones + 1\n")
            imports.append(f'import * as s{i} from "./side{i}"\n')
        entry = root / "main.sq"
        entry.write_text("".join(imports) + "io answer (n: U32): U32 => return s1.apply n\n")
        overlays = dict(original=None, edited={str(prelude): prelude.read_text().replace(
            "=> @u32.popcnt value", "=> @u32.add value 3")})
        hashes = {}
        for pair in range(24):
            for case in list(overlays)[::(-1)**(pair // 2)]:
                for tag in list(binaries)[::(-1)**(pair + int(case == "edited"))]:
                    row = measure(binaries[tag], entry, prelude, overlays[case])
                    assert hashes.setdefault(case, row["wasm"]) == row["wasm"]
                    print(json.dumps(dict(pair=pair, case=case, tag=tag, **row)), flush=True)
        assert hashes["original"] != hashes["edited"]


if __name__ == "__main__":
    main()
