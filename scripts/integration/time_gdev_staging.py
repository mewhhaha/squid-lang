#!/usr/bin/env python3
"""Time a fresh project build with one of three Gdev lighting overlays."""

import argparse
from hashlib import sha256
from pathlib import Path
import sys
import time

if __package__:
    from .gdev_project import LIGHTING_PRESET, bounded_int, elapsed_ms, gdev_project, lighting_source
    from .project_client import ProjectClient, json_text
else:
    from gdev_project import LIGHTING_PRESET, bounded_int, elapsed_ms, gdev_project, lighting_source
    from project_client import ProjectClient, json_text


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--compiler")
    parser.add_argument("--gdev-root", default="../gdev")
    parser.add_argument("--frontend-workers", type=bounded_int("--frontend-workers", 1, 16), default=8)
    parser.add_argument("--mode", choices=("ordinary", "unused", "reachable"), default="ordinary")
    parser.add_argument("--profile", action="store_true")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args(argv)
    root = Path(args.gdev_root).absolute()
    project = gdev_project(root, "std", "src/main.sq", args.compiler)
    leaf, source = lighting_source(root)
    if args.mode == "unused":
        source += "\nprivate const throughput_probe: Bool = (#run true)\n"
    elif args.mode == "reachable":
        source = source.replace(LIGHTING_PRESET, "const proposed = $Look { sun: (#run true),")
    started = time.perf_counter()
    with ProjectClient(**project, frontend_workers=args.frontend_workers,
                       profile_backend=args.profile) as client:
        result = client.build(sources={leaf: source}, timeout_ms=15_000)
        row = {"root": str(root), "compiler": project["executable"],
               "workers": args.frontend_workers, "mode": args.mode, "profile": args.profile,
               "ms": elapsed_ms(started), "success": result.success}
        if result.success:
            row.update(sha256=sha256(result.wasm).hexdigest(), bytes=len(result.wasm),
                       fresh=result.stats["freshModules"])
            checking = result.stats["phaseProfile"].get("checking", {})
            for field, counter in (("jobs", "parallel_worker_jobs"), ("retries", "parallel_retries")):
                if counter in checking:
                    row[field] = checking[counter]
            print(json_text(row))
            if args.output:
                args.output.write_bytes(result.wasm)
            return 0
        row["diagnostics"] = result.diagnostics
        print(json_text(row))
        return 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, RuntimeError, ValueError) as error:
        sys.exit(str(error))
