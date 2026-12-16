"""Time first and subsequent lighting edits separately, from the repository root."""
import argparse
from contextlib import nullcontext
from hashlib import sha256
import json
from pathlib import Path
import struct
import sys
from time import perf_counter

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[3]))
sys.path.insert(0, str(HERE.parent / "2026-12-12-gdev-declarations"))
from measure import digest
from scripts.integration.gdev_project import LIGHTING_PRESET, gdev_project, lighting_source
from scripts.integration.project_client import ProjectClient


def build(client, overlay=None):
    result = client.build(sources=overlay, timeout_ms=60_000)
    if not result.success or not result.wasm or result.stats.get("artifactHit"):
        raise RuntimeError(result.diagnostics or "Expected a compiled module")
    return result


def count(counter):
    return struct.unpack("Q", counter.read(8))[0] if counter else 0


def session(project, workers, overlays, controls, counter):
    started = perf_counter()
    with ProjectClient(**project, frontend_workers=workers) as client:
        cold = build(client)
        cold_ms = round(1000 * (perf_counter() - started), 3)
        cold_count = count(counter)
        assert cold.stats["cachedModules"] == 0
        if workers == 1:
            assert sha256(cold.wasm).hexdigest() == controls[0]
        samples, paths, operands, restored = [], [], [], []
        instructions = []
        for i in range(1, 11):
            before = count(counter)
            started = perf_counter()
            result = build(client, overlays[i % 2])
            samples.append(round(1000 * (perf_counter() - started), 3))
            instructions.append(count(counter) - before)
            if workers == 1:
                assert sha256(result.wasm).hexdigest() == controls[i % 2]
            if i % 2 == 0:
                restored.append(result.wasm == cold.wasm)
            paths.append(result.stats["analysis"]["path"])
            operands.append(result.stats.get("relocatedOperands"))
        counters = {}
        if counter:
            assert cold_count > 0 and min(instructions) > 0
            counters = dict(coldInstructions=cold_count, editInstructions=instructions)
        return dict(**counters, coldMs=cold_ms, editsMs=samples, firstPath=paths[0],
                    firstOperands=operands[0], relocations=paths.count("relocate"),
                    exactReverts=sum(restored), modules=cold.stats["freshModules"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--instructions", action="store_true", help="Linux x86-64 perf counters")
    args = parser.parse_args()
    counter_context = nullcontext
    if args.instructions:
        sys.path.insert(0, str(HERE.parent / "2026-12-13-gdev-methods"))
        from instructions import compiler_counter
        counter_context = compiler_counter
    binaries = dict(baseline=args.baseline, candidate=args.candidate)
    root = Path("..")
    before = digest(root)
    leaf, text = lighting_source(root / "gdev")
    overlays = [{leaf: text}, {leaf: text.replace(LIGHTING_PRESET, "const proposed = $Look { sun: false,")}]
    projects = {k: gdev_project(root / "gdev", "std", "src/main.sq", v) for k, v in binaries.items()}
    hashes = {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    controls = []
    for overlay in (None, overlays[1]):
        with ProjectClient(**projects["baseline"], frontend_workers=1) as client:
            controls.append(sha256(build(client, overlay).wasm).hexdigest())
    assert controls[0] != controls[1]
    print(json.dumps(dict(inputs=before, binaries=hashes, controls=controls)), flush=True)
    for workers, pairs in [(None, 12), (1, 4)]:
        for i in range(pairs):
            for name in list(projects)[::(-1) ** i]:
                with counter_context() as counter:
                    row = session(projects[name], workers, overlays, controls, counter)
                print(json.dumps(dict(workers=workers or "auto", pair=i, tag=name, **row)), flush=True)
    assert before == digest(root)
    assert hashes == {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}


if __name__ == "__main__":
    main()
