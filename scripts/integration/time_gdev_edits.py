#!/usr/bin/env python3
"""Compare fresh and retained Gdev lighting edits and rejected revisions."""

import argparse
from hashlib import sha256
from pathlib import Path
import re
import sys
import time

if __package__:
    from .gdev_project import LIGHTING_PRESET, bounded_int, elapsed_ms, gdev_project, lighting_source
    from .project_client import MAX_REVISION, ProjectClient, json_text
else:
    from gdev_project import LIGHTING_PRESET, bounded_int, elapsed_ms, gdev_project, lighting_source
    from project_client import MAX_REVISION, ProjectClient, json_text


def session(project, steps, sources, fresh, references):
    start = time.perf_counter()
    with ProjectClient(**project) as compiler:
        open_ms = elapsed_ms(start)
        revision = 0
        for step in steps:
            start = time.perf_counter()
            result = compiler.build(sources=sources.get(step), timeout_ms=20_000)
            row = {"step": step, "fresh": fresh, "openMs": open_ms,
                   "buildMs": elapsed_ms(start), "revision": result.revision}
            if sys.platform.startswith("linux"):
                try:
                    status = Path(f"/proc/{compiler.pid}/status").read_text(encoding="utf-8")
                except FileNotFoundError:
                    pass
                else:
                    if match := re.search(r"^VmRSS:\s+(\d+) kB$", status, re.MULTILINE):
                        row["residentKiB"] = int(match[1])
            if result.success != (step != "reject"):
                raise RuntimeError(f"Unexpected {step} result: {json_text(result.diagnostics)}")
            if result.success:
                revision += 1
                fingerprint = sha256(result.wasm).hexdigest()
                frontend = result.stats["frontend"]
                row.update(sha256=fingerprint, wasmBytes=len(result.wasm),
                           freshModules=result.stats["freshModules"],
                           cachedModules=result.stats["cachedModules"],
                           bodyElaborations=frontend["body_elaborations"],
                           bodyLowerings=frontend["body_lowerings"])
            else:
                fingerprint = json_text(result.diagnostics)
                row["diagnostics"] = result.diagnostics
            key = {"recover": "edit", "revert": "open"}.get(step, step)
            if references.setdefault(key, fingerprint) != fingerprint:
                raise RuntimeError(f"{step} differs from its reference")
            if result.revision != revision:
                raise RuntimeError(f"{step} resolved to revision {result.revision}, expected {revision}")
            print(json_text(row), flush=True)
            open_ms = 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--compiler")
    parser.add_argument("--gdev-root", default="../gdev")
    parser.add_argument("--frontend-workers", type=bounded_int("--frontend-workers", 1, 16))
    parser.add_argument("--repetitions", type=bounded_int("--repetitions", 1, MAX_REVISION), default=3)
    parser.add_argument("--cycles", type=bounded_int("--cycles", 1, MAX_REVISION), default=1)
    args = parser.parse_args(argv)
    root = Path(args.gdev_root).absolute()
    project = gdev_project(root, "std", "src/main.sq", args.compiler)
    project["frontend_workers"] = args.frontend_workers
    leaf, original = lighting_source(root)
    edit = {leaf: original.replace(LIGHTING_PRESET, "const proposed = $Look { sun: false,")}
    invalid = {leaf: original.replace(LIGHTING_PRESET, "const proposed = $Look { sun: missing_light,")}
    sources = {"edit": edit, "recover": edit, "reject": invalid}
    retained = ["open", *(["edit", "reject", "recover", "revert"] * args.cycles)]
    references = {}

    def controls():
        for step in ("open", "edit", "reject"):
            session(project, [step], sources, True, references)

    for run in range(args.repetitions):
        if run % 2 == 0:
            controls()
        session(project, retained, sources, False, references)
        if run % 2:
            controls()
    if references["edit"] == references["open"]:
        raise RuntimeError("Lighting edit must change Wasm")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError) as error:
        sys.exit(str(error))
