"""Measure Gdev project sessions and cold builds, from the Squid repository root."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from time import perf_counter

sys.path.insert(0, str(Path(__file__).resolve().parents[4]))
from scripts.integration.gdev_project import LIGHTING_PRESET, gdev_project, lighting_source
from scripts.integration.project_client import ProjectClient


def elapsed(start):
    return round((perf_counter() - start) * 1000, 3)


def build(client, sources=None):
    result = client.build(sources=sources, timeout_ms=60_000)
    if not result.success:
        raise RuntimeError(result.diagnostics)
    return result


def retained(project, sources, controls):
    samples = []
    with ProjectClient(**project, frontend_workers=1) as client:
        for i in range(11):
            start = perf_counter()
            result = build(client, sources[i % 2] if i else None)
            ms = elapsed(start)
            if sha256(result.wasm).hexdigest() != controls[i % 2]:
                raise RuntimeError("Retained build diverged from fresh output")
            stats = result.stats
            if i:
                samples.append(dict(ms=ms, operands=stats["relocatedOperands"],
                                    fresh=stats["freshModules"], analysis=stats.get("analysis")))
    return samples


def fresh(project, aot):
    with tempfile.TemporaryDirectory() as folder:
        wasm = Path(folder) / "main.wasm"
        native = Path(folder) / "main.so"
        start = perf_counter()
        with ProjectClient(**project) as client:
            result = build(client)
            wasm_ms = elapsed(start)
            wasm.write_bytes(result.wasm)
            subprocess.run([aot, wasm, "-o", native, "--cdylib", "--backend", "x64",
                            "--guard-pages"], check=True, stdout=subprocess.DEVNULL)
            total = elapsed(start)
            return dict(wasmMs=wasm_ms, nativeMs=total, modules=result.stats["freshModules"],
                        wasmBytes=wasm.stat().st_size, nativeBytes=native.stat().st_size)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("aot", type=Path)
    args = parser.parse_args()
    root = Path("../gdev").resolve()
    leaf, original = lighting_source(root)
    sources = [{leaf: original}, {leaf: original.replace(LIGHTING_PRESET,
                                                        "const proposed = $Look { sun: false,")}]
    projects, controls = {}, {}
    for key in ("baseline", "candidate"):
        project = gdev_project(root, "std", "src/main.sq", getattr(args, key))
        projects[key] = project
        controls[key] = []
        for source in (None, sources[1]):
            with ProjectClient(**project, frontend_workers=1) as client:
                controls[key].append(sha256(build(client, source).wasm).hexdigest())
    pairs = []
    for i in range(4):
        order = list(projects)[::(-1 if i % 2 else 1)]
        pairs.append({k: retained(projects[k], sources, controls[k]) for k in order})
    builds = [fresh(projects["candidate"], args.aot) for _ in range(11)]
    print(json.dumps(dict(controls=controls, sessions=pairs, fresh=builds), indent=2))


if __name__ == "__main__":
    main()
