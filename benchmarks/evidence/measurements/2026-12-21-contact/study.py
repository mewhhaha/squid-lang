"""Fresh release timings for the Ink contact and shapes experiment."""
import csv
import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tools"))
import profile_parallel as bench

PROJECTS = {"game": 48, "physics": 40, "steps": 24, "joints": 24, "editor": 24}
for name in PROJECTS:
    bench.PROJECTS.setdefault(name, bench.INK / "examples" / (name + ".sq"))

# Balance both position within a round and the preceding variant.
ORDERS = [
    ("base", "typed", "both", "bounds"),
    ("typed", "bounds", "base", "both"),
    ("bounds", "both", "typed", "base"),
    ("both", "base", "bounds", "typed"),
]


def variants(source):
    start = source.index("// Bounds ---")
    end = source.index("// Mass properties ---")
    dest = source.index("// Hulls from planes ---")
    moved = source[:dest] + source[start:end] + source[dest:start] + source[end:]
    versions = {"base": source, "bounds": moved}
    for old, new in (("base", "typed"), ("bounds", "both")):
        literal = "pub const far = 1000000000.0"
        assert versions[old].count(literal) == 1
        versions[new] = versions[old].replace(literal, "pub const far: F32 = 1000000000.0")
    return versions


def inputs(compiler):
    data = bench.inputs({"release": compiler})
    for name in ("physics", "physics_owners", "steps", "joints"):
        key = f"ink/examples/{name}.sq"
        data["sources"][key] = bench.digest(bench.ROOT.parent / key)
    data["cpus"] = sorted(os.sched_getaffinity(0))
    return data


def rounds(repeat):
    if repeat:
        # Keep each pair adjacent but spread each project across the run.
        for i in range(-1, 48):
            for j, project in enumerate(PROJECTS):
                pair = ["base", "typed"]
                if (i + j) % 2:
                    pair.reverse()
                yield project, i, pair
        return
    for project, count in PROJECTS.items():
        for i in range(-1, count):
            yield project, i, ORDERS[i % 4]


def run(compiler, out, repeat):
    out.mkdir(exist_ok=True, parents=True)
    metadata = inputs(compiler)
    expected = {}
    with tempfile.TemporaryDirectory() as tmp, (out / "timings.csv").open("w") as stream:
        library = Path(tmp) / "lib"
        shutil.copytree(bench.INK / "lib", library)
        shapes = library / "physics/shapes.sq"
        sources = variants(shapes.read_text())
        wasm = Path(tmp) / "app.wasm"
        writer = None
        for project, i, order in rounds(repeat):
            cmd = bench.command(compiler, project, wasm, 0, False)
            cmd[cmd.index("--alias") + 1] = f"ink/={library}"
            for version in order:
                shapes.write_text(sources[version])
                sample = bench.measure(cmd, wasm, expected, project, False)
                if i < 0:
                    continue
                row = dict(project=project, round=i, version=version, **sample)
                if writer is None:
                    writer = csv.DictWriter(stream, row.keys(), lineterminator="\n")
                    writer.writeheader()
                writer.writerow(row)
            stream.flush()
    if inputs(compiler) != metadata:
        raise ValueError("Inputs changed during measurement")
    metadata["wasm"] = expected
    metadata["shapes"] = {k: hashlib.sha256(v.encode()).hexdigest() for k, v in sources.items()}
    (out / "inputs.json").write_text(json.dumps(metadata, indent=2) + "\n")


if __name__ == "__main__":
    run(Path(sys.argv[1]).resolve(), Path(sys.argv[2]), "--repeat" in sys.argv[3:])
