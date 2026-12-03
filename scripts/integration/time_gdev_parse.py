#!/usr/bin/env python3
"""Compare alternating Gdev compiler builds and optional edited revisions."""

import argparse
from hashlib import sha256
from pathlib import Path
import sys
import time

if __package__:
    from .gdev_project import LIGHTING_PRESET, bounded_int, elapsed_ms, gdev_project, lighting_source
    from .project_client import MAX_REVISION, ProjectClient, json_text
else:
    from gdev_project import LIGHTING_PRESET, bounded_int, elapsed_ms, gdev_project, lighting_source
    from project_client import MAX_REVISION, ProjectClient, json_text


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--before", required=True)
    parser.add_argument("--after", required=True)
    parser.add_argument("--rounds", type=bounded_int("--rounds", 1, MAX_REVISION), default=12)
    parser.add_argument("--frontend-workers", type=bounded_int("--frontend-workers", 1, 16))
    parser.add_argument("--edits", action="store_true")
    parser.add_argument("--profile", action="store_true")
    parser.add_argument("--wasm", type=Path)
    parser.add_argument("--gdev-root", default="../gdev")
    args = parser.parse_args(argv)
    root = Path(args.gdev_root).absolute()
    leaf, original = lighting_source(root)

    def change(sun):
        return original.replace(LIGHTING_PRESET, f"const proposed = $Look {{ sun: {sun},")

    revisions = [("fresh", None, True)]
    if args.edits:
        revisions.extend([
            ("edit", change("false"), True),
            ("reject", change("unresolved_probe"), False),
            ("syntax", change(")"), False),
            ("lex", original + '\nprivate const bad_probe = "\\q"\n', False),
            ("recover", original, True),
        ])
    projects = {
        mode: gdev_project(root, "std", "src/main.sq", getattr(args, mode))
        for mode in ("before", "after")
    }
    references = {}
    for round_number in range(1, args.rounds + 1):
        order = ("before", "after") if round_number % 2 else ("after", "before")
        for mode in order:
            opened = time.perf_counter()
            with ProjectClient(**projects[mode], frontend_workers=args.frontend_workers,
                               profile_backend=args.profile) as compiler:
                for step, source, valid in revisions:
                    started = opened if source is None else time.perf_counter()
                    overlays = None if source is None else {leaf: source}
                    result = compiler.build(sources=overlays, timeout_ms=9000)
                    ms = elapsed_ms(started)
                    if result.success != valid:
                        raise RuntimeError(f"Unexpected {step} result: {json_text(result.diagnostics)}")
                    row = {"mode": mode, "round": round_number, "step": step,
                           "ms": ms, "success": result.success}
                    if result.success:
                        fingerprint = sha256(result.wasm).hexdigest()
                        if step == "recover" and fingerprint != references["fresh"]:
                            raise RuntimeError("Recovered Wasm differs from fresh Wasm")
                        if step == "edit" and fingerprint == references["fresh"]:
                            raise RuntimeError("Lighting edit must change Wasm")
                        if args.wasm and round_number == 1 and mode == "after" and step == "fresh":
                            args.wasm.write_bytes(result.wasm)
                        row.update(hash=fingerprint, bytes=len(result.wasm),
                                   fresh=result.stats["freshModules"], cached=result.stats["cachedModules"])
                        if args.profile:
                            row["profile"] = result.stats["phaseProfile"]
                    else:
                        fingerprint = json_text(result.diagnostics)
                        row["diagnostics"] = result.diagnostics
                    if references.setdefault(step, fingerprint) != fingerprint:
                        raise RuntimeError(f"{step} differs from its reference")
                    print(json_text(row), flush=True)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError) as error:
        sys.exit(str(error))
