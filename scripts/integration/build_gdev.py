#!/usr/bin/env python3
"""Build a Gdev project through serve-project and record first-frame evidence."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import tempfile
import time

if __package__:
    from .gdev_project import bounded_int, elapsed_ms, gdev_project
    from .project_client import ProjectClient, ProjectProtocolError, json_text
else:
    from gdev_project import bounded_int, elapsed_ms, gdev_project
    from project_client import ProjectClient, ProjectProtocolError, json_text


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--compiler")
    parser.add_argument("--entry", default="src/main.sq")
    parser.add_argument("--gdev-root", default="../gdev")
    parser.add_argument("--std-root", default="std")
    parser.add_argument("--timeout-ms", type=bounded_int("--timeout-ms", 100, 3_600_000), default=5000)
    parser.add_argument("--no-cache", action="store_true", help="force a full compilation")
    parser.add_argument("--profile", action="store_true")
    parser.add_argument("--trace", action="store_true")
    parser.add_argument("--frontend-workers", type=bounded_int("--frontend-workers", 1, 16))
    parser.add_argument("output_directory", nargs="?", default="build/gdev-first-frame")
    args = parser.parse_intermixed_args(argv)

    root = Path(os.path.abspath(args.gdev_root))
    std_root = os.path.abspath(args.std_root)
    project = gdev_project(root, std_root, args.entry, args.compiler)
    compiler_path, entry = project["executable"], project["entry"]
    compiler_hash = sha256(Path(compiler_path).read_bytes()).hexdigest()
    checkpoint = {
        "entrySha256": sha256(Path(entry).read_bytes()).hexdigest(),
        "preludeSha256": sha256(Path(project["prelude"]).read_bytes()).hexdigest(),
        "penJsonSha256": sha256((root / "pen.json").read_bytes()).hexdigest(),
    }
    parent = Path(args.output_directory).resolve()
    parent.mkdir(parents=True, exist_ok=True)
    evidence = Path(tempfile.mkdtemp(dir=parent, prefix="main-"))
    started = time.perf_counter()
    profile_backend = args.profile or args.trace
    cache = os.getenv("SQUID_CACHE_DIR")
    if cache is None:
        cache = os.getenv("XDG_CACHE_HOME") or os.path.expanduser("~/.cache")
    cache_dir = None if args.no_cache or not os.path.isabs(cache) else cache
    compiler = build_start = build_ms = session_open_ms = None
    try:
        compiler = ProjectClient(**project, startup_timeout_ms=min(args.timeout_ms, 5000),
                                 profile_backend=profile_backend, profile_trace=args.trace,
                                 frontend_workers=args.frontend_workers, cache_dir=cache_dir)
        with compiler:
            build_start = time.perf_counter()
            session_open_ms = (build_start - started) * 1000
            remaining = max(1, args.timeout_ms - session_open_ms)
            result = compiler.build(timeout_ms=remaining)
            build_ms = elapsed_ms(build_start)
            total_compile_ms = elapsed_ms(started)
            if result.success:
                report = {"success": True, "compiled": True, "wasmBytes": len(result.wasm),
                          "assetCount": len(result.assets), "stats": result.stats}
                (evidence / "main.wasm").write_bytes(result.wasm)
            else:
                report = {"success": False, "compiled": False, "status": "failed",
                          "diagnostics": result.diagnostics}
    except (OSError, ProjectProtocolError, ValueError) as error:
        total_compile_ms = elapsed_ms(started)
        timed_out = isinstance(error, TimeoutError)
        if timed_out and build_start is not None:
            build_ms = elapsed_ms(build_start)
        report = {"success": False, "compiled": False,
                  "status": "timeout_incomplete" if timed_out else "failed", "error": str(error)}

    output = {"evidence": str(evidence), "identity": compiler.compiler_identity if compiler else None,
              "compiler": compiler_path, "compilerSha256": compiler_hash,
              "entry": entry, "stdRoot": std_root, "sourceCheckpoint": checkpoint,
              "deadlineMs": args.timeout_ms}
    if args.frontend_workers is not None:
        output["frontendWorkers"] = args.frontend_workers
    output.update(buildMs=build_ms, sessionOpenMs=session_open_ms, totalCompileMs=total_compile_ms,
                  profileBackend=profile_backend, profileTrace=args.trace,
                  profileProgress=compiler.profile_progress if compiler else None, **report)
    (evidence / "result.json").write_text(json.dumps(output, indent=2, ensure_ascii=False) + "\n",
                                         encoding="utf-8")
    print(json_text(output))
    return 0 if report["success"] else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, KeyError, ValueError) as error:
        sys.exit(str(error))
