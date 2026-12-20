"""Measure declaration stalls separately from uninstrumented wall time."""
from collections import Counter
import csv
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

from study import ORDERS, bench, variants


def globals_in(source):
    # These pinned modules number top-level functions and constants from one.
    names = re.findall(r"^(?:pub )?(?:func|const) (\w+)", source, re.M)
    return ["headers", *names]


def trace(cmd, wasm, expected, bindings, scene):
    wasm.unlink(missing_ok=True)
    run = subprocess.run(cmd, check=True, capture_output=True, timeout=60)
    if bench.digest(wasm) != expected:
        raise ValueError("Probe produced different Wasm")
    check = json.loads(run.stdout.splitlines()[-1])["phase_profile"]["checking"]
    paths, jobs, events = {}, {}, []
    for line in run.stderr.decode().splitlines():
        if line.startswith("source-unit: "):
            _, unit, path = line.split(maxsplit=2)
            paths[int(unit)] = "/".join(Path(path).parts[-2:])
        if line.startswith("unit "):
            unit, pid, *data = map(int, line.split()[1:])
            jobs[unit] = data
        if line.startswith("wait "):
            events.append(list(map(int, line.split()[1:5])))
    assert len(jobs) == check["parallel_worker_jobs"]
    assert sum(sum(row[-3:]) for row in jobs.values()) == check["parallel_worker_cpu_us"]
    assert sum(row[3] for row in jobs.values()) == sum(event[2] for event in events)
    last = max(jobs, key=lambda uid: jobs[uid][1])
    contact = next(uid for uid in jobs if paths[uid] == "physics/contact.sq")
    shapes = next(uid for uid in jobs if paths[uid] == "physics/shapes.sq")
    waits = Counter()
    scene_pack = physics_bodies = 0
    for consumer, producer, duration, binding in events:
        if consumer == contact and producer == shapes:
            waits[bindings[binding]] += duration
        if paths[consumer] == "physics/scene.sq" and producer == shapes and bindings[binding] == "pack":
            scene_pack += duration
        if paths[consumer] == "lib/physics.sq" and paths[producer] == "physics/scene.sq" and scene[binding] == "empty_bodies":
            physics_bodies += duration
    return dict(last=paths[last], span_us=jobs[last][1], shapes_end_us=jobs[shapes][1],
                contact_start_us=jobs[contact][0], contact_end_us=jobs[contact][1],
                contact_cpu_us=jobs[contact][2], edge_us=sum(waits.values()), far_us=waits["far"],
                bounds_us=waits["bounds"], scene_pack_us=scene_pack, physics_bodies_us=physics_bodies,
                waits=json.dumps(waits, sort_keys=True))


def collect(probe, out):
    record = json.loads((out / "inputs.json").read_text())
    with tempfile.TemporaryDirectory() as tmp, (out / "waits.csv").open("w") as stream:
        library = Path(tmp) / "lib"
        shutil.copytree(bench.INK / "lib", library)
        shapes = library / "physics/shapes.sq"
        scene = globals_in((library / "physics/scene.sq").read_text())
        sources = variants(shapes.read_text())
        wasm = Path(tmp) / "app.wasm"
        writer = None
        for project in ("game", "physics", "steps", "joints"):
            cmd = bench.command(probe, project, wasm, 0, True) + ["--report-alloc"]
            cmd[cmd.index("--alias") + 1] = f"ink/={library}"
            for i in range(-1, 12):
                for version in ORDERS[i % 4]:
                    source = sources[version]
                    shapes.write_text(source)
                    assert bench.digest(shapes) == record["shapes"][version]
                    sample = trace(cmd, wasm, record["wasm"][project], globals_in(source), scene)
                    if i < 0:
                        continue
                    row = dict(project=project, round=i, version=version, **sample)
                    if writer is None:
                        writer = csv.DictWriter(stream, row.keys(), lineterminator="\n")
                        writer.writeheader()
                    writer.writerow(row)
            stream.flush()
            print(project, flush=True)


if __name__ == "__main__":
    collect(Path(sys.argv[1]).resolve(), Path(sys.argv[2]))
