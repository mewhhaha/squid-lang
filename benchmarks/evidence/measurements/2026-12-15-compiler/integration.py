"""Summarize the two single-worker Gdev runs, edit logs and alternating build pairs."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def summary(root, name, edit_log):
    wasm, = (root / name).glob("*/main.wasm")
    wat = subprocess.check_output(["wasm2wat", wasm], text=True)
    # Static patterns only. Some checks are required and some are cold.
    trap = r"i32\.ge_u\s+if[^\n]*\n\s*unreachable\s+end"
    offset = (r"i32\.const ([1-9]\d*)\s+i32\.add\s+local\.set (\d+)\s+"
              r"local\.get \2\s+local\.get \d+\s+" + trap)
    offsets = [int(value) for value, _ in re.findall(offset, wat)]
    growth = r"i32\.const 1073741823\s+i32\.and\s+local\.get \d+\s+i32\.lt_u\s+if"
    pen = root / (name + "-pen")
    assert json.loads((pen / "result.json").read_text())["success"]
    edits = []
    for line in (root / edit_log).read_text().splitlines():
        row = json.loads(line)
        edits.append({k: round(v, 3) if isinstance(v, float) else v for k, v in row.items()
                      if k != "diagnostics"})
    assert edits[0]["sha256"] == digest(wasm)
    return dict(wasm=digest(wasm), bytes=wasm.stat().st_size,
                frame=digest(pen / "frame.png"), trace=digest(pen / "frames.trace"),
                indirect=wat.count("call_indirect"), unsignedTraps=len(re.findall(trap, wat)),
                positiveOffset=len(offsets), unitOffset=offsets.count(1),
                pushCalls=wat.count("call $runtime.push"), capacityBranches=len(re.findall(growth, wat)),
                edits=edits)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    root = parser.parse_args().root
    metadata, *pairs, end = map(json.loads, (root / "pairs.jsonl").read_text().splitlines())
    assert metadata["inputs"] == end["inputs"]
    baseline = summary(root, "old", "gdev-base.jsonl")
    candidate = summary(root, "new", "gdev-new.jsonl")
    for key in ("frame", "trace"):
        assert baseline[key] == candidate[key]
    print(json.dumps(dict(**metadata, pairs=pairs, baseline=baseline, candidate=candidate), indent=2))


if __name__ == "__main__":
    main()
