"""Measure fresh Gdev compilers with and without an explicitly prepared library."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
from time import monotonic_ns

from scripts.integration.gdev_project import gdev_project
from scripts.integration.project_client import ProjectClient
from closures import MODULES

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-13-gdev-methods")
from instructions import compiler_counter, digest
from cold import total_cpu


def record(**values):
    print(json.dumps(values), flush=True)


def config(root, compiler):
    cfg = gdev_project(root / "gdev", "std", "src/main.sq", compiler)
    # The frozen input set leaves out Gdev's unused tests directory.
    if not Path(cfg["imports"]["test/"]).is_dir():
        del cfg["imports"]["test/"]
    return cfg


def prepare(cfg, directory, ink=False):
    imports = ["std/" + name for name in MODULES]
    if ink:
        imports.extend(Path(__file__).with_name("ink-imports.txt").read_text().splitlines())
    entry = directory / "stdlib.sq"
    entry.write_text("".join(f'import * as lib{i} from "{m}"\n'
                             for i, m in enumerate(imports)) + "io run (): U32 => return 0\n")
    bundle = entry.with_suffix(".sqdep")
    cmd = [cfg["executable"], "dependencies", entry, bundle, "--prelude", cfg["prelude"],
           "--std-root", cfg["std_root"], "--inference-budget", str(cfg["inference_budget"])]
    if cfg["runtime_index_checks"]:
        cmd.append("--runtime-index-checks")
    for key, path in cfg["imports"].items():
        cmd.extend(["--alias", key + "=" + path])
    start = monotonic_ns()
    run = subprocess.run(cmd, capture_output=True, text=True)
    elapsed = (monotonic_ns() - start) / 1e6
    assert run.returncode == 0, (run.stdout, run.stderr)
    work = json.loads(run.stdout.splitlines()[-1])["work"]
    assert work["modules"] >= len(imports) + 1
    record(prepare_ms=round(elapsed, 3), bundle_bytes=bundle.stat().st_size,
           modules=work["modules"], elaborated=work["body_elaborations"],
           lowered=work["body_lowerings"])
    return bundle, work["modules"]


def measure(cfg, bundle, profile, wasm):
    with compiler_counter() as counter:
        cpu = total_cpu()
        start = monotonic_ns()
        with ProjectClient(**cfg, frontend_workers=8, profile_backend=profile,
                           dependencies=str(bundle[0]) if bundle else None,
                           startup_timeout_ms=180000) as client:
            opened = monotonic_ns()
            startup, = struct.unpack("Q", counter.read(8))
            result = client.build(timeout_ms=180000)
            end = monotonic_ns()
        elapsed_cpu = total_cpu() - cpu
        instructions, = struct.unpack("Q", counter.read(8))
    assert result.success and result.wasm, result.diagnostics
    stats = result.stats
    assert not stats.get("artifactHit") and not stats["sourceLoad"]["reusedSyntaxModules"]
    assert stats["cachedModules"] == (bundle[1] if bundle else 0), stats["cachedModules"]
    row = dict(ms=round((end - start) / 1e6, 3), open_ms=round((opened - start) / 1e6, 3),
               cpu_ms=round(elapsed_cpu * 1000, 3), instructions=instructions,
               open_instructions=startup, wasm=sha256(result.wasm).hexdigest(),
               fresh=stats["freshModules"], cached=stats["cachedModules"],
               source_bytes=stats["sourceBytes"])
    if profile:
        checking = stats["phaseProfile"]["checking"]
        assert checking["parallel_worker_jobs"] == row["fresh"]
        assert checking["parallel_retries"] == 0
        row.update(checked=checking["modules"], worker_us=checking["parallel_worker_cpu_us"],
                   elaborated=stats["frontend"]["body_elaborations"],
                   lowered=stats["frontend"]["body_lowerings"])
    if wasm:
        wasm.write_bytes(result.wasm)
        subprocess.run(["wasm-validate", "--enable-all", wasm], check=True)
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--root", type=Path, default=Path(".."))
    parser.add_argument("--pairs", type=int, default=12)
    parser.add_argument("--wasm", type=Path)
    parser.add_argument("--ink", action="store_true", help="Include Gdev’s Ink imports")
    args = parser.parse_args()
    inputs = digest(args.root)
    binaries = {"baseline": args.baseline, "candidate": args.candidate}
    hashes = {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    record(inputs=inputs, binaries=hashes)
    plain = config(args.root, args.candidate)
    with TemporaryDirectory() as tmp:
        bundle = prepare(plain, Path(tmp), args.ink)
        cases = dict(baseline=(config(args.root, args.baseline), None),
                     source=(plain, None), library=(plain, bundle))
        if args.ink:
            del cases["baseline"]
        for pair in range(-1, args.pairs):
            order = list(cases)
            offset = (pair // 2) % len(order) if len(order) == 3 else 0
            order = order[offset:] + order[:offset]
            for label in order[::(-1 if pair % 2 else 1)]:
                wasm = args.wasm if label == "library" and pair == -1 else None
                row = measure(*cases[label], pair == -1, wasm)
                record(pair=pair, tag=label, **row)
    assert inputs == digest(args.root)
    assert hashes == {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    record(inputs=inputs)


if __name__ == "__main__":
    main()
