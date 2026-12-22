"""Measure handler state and explicit Result as the number of spends grows."""

import argparse
import json
from pathlib import Path
from statistics import median
import subprocess
import tempfile

from run import HERE, STD, digest, output

SOURCES = HERE / "length"
NAMES = ("before", "local", "helper", "manual")


def measure(folder, baseline, compiler):
    hashes = {}
    for name in NAMES:
        source = name
        if name in ("before", "local"):
            source = "handler"
        binary = compiler
        if name == "before":
            binary = baseline
        wasm = folder / (name + ".wasm")
        output(binary, "build-project", SOURCES / (source + ".sq"), wasm,
               "--std-root", STD, "--prelude", STD / "prelude.sq")
        hashes[name] = digest(wasm)
    samples = []
    for order in ["0132", "1023", "3210", "2301"] * 2:
        names = [NAMES[int(i)] for i in order]
        raw = subprocess.check_output(["node", SOURCES / "measure.mjs", *names], cwd=folder)
        samples.append(json.loads(raw))
    return dict(compilers=[digest(baseline), digest(compiler)], node=output("node", "-v").strip(),
                wasm=hashes, samples=samples)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("--json", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        data = measure(Path(tmp), args.baseline.resolve(), args.compiler.resolve())
    if args.json:
        args.json.write_text(json.dumps(data, indent=2) + "\n")
    print("attempts", *NAMES, "local_vs_before")
    for n in data["samples"][0]:
        rows = [[x for sample in data["samples"] for x in sample[n][name]] for name in NAMES]
        delta = median(y / x - 1 for x, y in zip(rows[0], rows[1], strict=True))
        print(n, *(round(median(row), 1) for row in rows), f"{delta:+.1%}")


if __name__ == "__main__":
    main()
