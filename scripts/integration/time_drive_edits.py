#!/usr/bin/env python3
"""Measure a retained Drive grille edit and its undo against fresh sessions."""

import argparse
from hashlib import sha256
from pathlib import Path
from statistics import median
import sys
import time

if __package__:
    from .project_client import ProjectClient, json_text
else:
    from project_client import ProjectClient, json_text


ROOT = Path(__file__).resolve().parents[2]
GAME = ROOT / "website/src/games/drive"


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--frontend-workers", type=int, default=1)
    parser.add_argument("--cycles", type=int, default=3)
    parser.add_argument("--runtime-index-checks", action="store_true")
    parser.add_argument("--require-restored", action="store_true",
                        help="fail if an edit or undo re-runs strict index proofs")
    args = parser.parse_args()
    if args.require_restored and args.runtime_index_checks:
        parser.error("--require-restored measures strict proofs")
    if args.cycles < 1:
        parser.error("--cycles must be positive")

    path = GAME / "escort_grille.sq"
    source = path.read_text()
    old = "U32.to_f32 i * 0.058"
    if source.count(old) != 1:
        raise RuntimeError("Cannot identify the grille edit")
    changed = {path: source.replace(old, "U32.to_f32 i * 0.057")}
    project = dict(executable=args.compiler, entry=GAME / "main.sq", std_root=ROOT / "std",
                   prelude=ROOT / "std/prelude.sq", frontend_workers=args.frontend_workers,
                   runtime_index_checks=args.runtime_index_checks, profile_backend=True)
    references = {}
    validation = []
    restored = []

    def record(session, step, sources):
        start = time.perf_counter_ns()
        result = session.build(sources=sources, timeout_ms=300_000)
        elapsed = (time.perf_counter_ns() - start) / 1e6
        if not result.success:
            raise RuntimeError(json_text(result.diagnostics))
        digest = sha256(result.wasm).hexdigest()
        if references.setdefault(bool(sources), digest) != digest:
            raise RuntimeError(f"{step} differs from the reference for that source")
        stats = result.stats
        analysis = stats["analysis"]
        print(json_text(dict(step=step, buildMs=elapsed, path=analysis["path"],
                             cachedModules=stats["cachedModules"], freshModules=stats["freshModules"],
                             backendUs=stats["phaseProfile"]["phases"]["backend"]["us"],
                             validationUs=analysis["validationUs"], inputs=analysis["inputs"],
                             proofSites=analysis["proofSites"], proofsRestored=analysis["proofsRestored"],
                             summaryBytes=analysis["summaryBytes"],
                             relocatedOperands=stats.get("relocatedOperands"), sha256=digest)), flush=True)
        if step in ("edit", "undo"):
            if analysis["inputs"] != "literals":
                raise RuntimeError("The frontend did not supply a retained literal edit")
            validation.append(analysis["validationUs"])
            restored.append(analysis["proofsRestored"])
            if args.require_restored and not restored[-1]:
                raise RuntimeError(f"{step} did not restore strict proofs")
        return elapsed

    edits, undos = [], []
    with ProjectClient(**project) as retained:
        record(retained, "initial", {})
        for _ in range(args.cycles):
            edits.append(record(retained, "edit", changed))
            undos.append(record(retained, "undo", {}))
    with ProjectClient(**project) as fresh:
        record(fresh, "fresh-edit", changed)
    if references[False] == references[True]:
        raise RuntimeError("The grille edit must change the generated module")
    print(json_text(dict(cycles=args.cycles, medianEditMs=median(edits), medianUndoMs=median(undos),
                         medianValidationUs=median(validation), restoredBuilds=sum(restored))))


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError) as error:
        sys.exit(str(error))
