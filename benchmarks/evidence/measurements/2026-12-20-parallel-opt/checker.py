"""One-worker control with unchanged body counts on each compiler."""
import csv
import json
from pathlib import Path
import shutil
import sys
import tempfile

sys.path.insert(0, "benchmarks/tools")
import profile_parallel as bench

out = Path(sys.argv[1])
expected = json.loads((out / "inputs.json").read_text())["wasm"]
tools = [("before", Path(sys.argv[2])), ("after", Path(sys.argv[3]))]
with tempfile.TemporaryDirectory() as tmp, (out / "checker.csv").open("w") as stream:
    library = Path(tmp) / "std"
    shutil.copytree(bench.ROOT / "std", library)
    for name in ("iter.sq", "word.sq"):
        with (library / name).open("ab") as source:
            source.write(b"\n// force rechecking\n")
    wasm = Path(tmp) / "project.wasm"
    writer = None
    for project in bench.PROJECTS:
        work = set()
        for i in range(-1, 24):
            for version, compiler in tools:
                cmd = bench.command(compiler, project, wasm, 1, False, library)
                stats = bench.measure(cmd, wasm, expected, project, False)
                work.add((stats["body_elaborations"], stats["body_lowerings"]))
                if len(work) != 1:
                    raise ValueError(f"{project} checks different bodies")
                if i < 0:
                    continue
                row = dict(project=project, round=i, version=version, **stats)
                if writer is None:
                    writer = csv.DictWriter(stream, fieldnames=row, lineterminator="\n")
                    writer.writeheader()
                writer.writerow(row)
            tools.reverse()
        stream.flush()
        print(project, work, flush=True)
