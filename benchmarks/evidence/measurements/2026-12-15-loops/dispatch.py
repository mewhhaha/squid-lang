"""Offline guarded direct-call experiment on the profiled single-worker module."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile


def measure(wasm, profile, scratch):
    assert hashlib.sha256(wasm.read_bytes()).hexdigest() == profile["wasm"]
    hot = profile["samples"][2]["topIndirect"][:6]
    assert all("append_render_streams" in row["caller"] and not row["deviations"]
               for row in hot)
    targets = {row["site"]: row for row in hot}
    wat = subprocess.check_output(["wasm2wat", wasm], text=True)
    calls = list(re.finditer(r"call_indirect (\(type \d+\))", wat))
    assert len(calls) == profile["sites"]["indirect"]
    changed = wat
    for i, row in sorted(targets.items(), reverse=True):
        site = calls[i]
        # All six callees use the same immutable table as in frames.py.
        # The typed block takes exactly the args under the table index.
        local = re.search(r"(local.get \d+)\s+$", wat[site.start() - 150:site.start()])
        assert local
        code = (f'i32.const {row["firstSlot"]} i32.eq if {site[1]} '
                f'call {row["firstTarget"]} else {local[1]} {site[0]} end')
        changed = changed[:site.start()] + code + changed[site.end():]
    variants = []
    for name, text in [("plain", wat), ("guarded", changed)]:
        path = scratch / f"{name}.wasm"
        subprocess.run(["wat2wasm", "-", "-o", path], input=text, text=True, check=True)
        variants.append(path)
    data = json.loads(subprocess.check_output(
        ["node", "--no-liftoff", Path(__file__).with_name("frames.mjs"), wasm, *variants]))
    assert data["digest"] == profile["digest"]
    data.update(sites=sorted(targets), bytes={p.stem: p.stat().st_size for p in variants})
    return data


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("wasm", type=Path)
    parser.add_argument("profile", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        print(json.dumps(measure(args.wasm, json.loads(args.profile.read_text()),
                                 Path(directory)), indent=2))
