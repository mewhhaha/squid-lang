#!/usr/bin/env python3
"""Check the direct backend's laws against the recorded bytes.

Each law in compiler-goose/tests/direct is NAME.goose, which prints bytes as
hex, beside NAME.expected. `writer.expected` preserves the recorded direct
backend bytes; `runtime.expected` was updated on
23 November 2026 for Phase 3 of Concurrency vNext (history-independent logical
stack/heap budgets, exact-cap active-only stack free lists, dedicated transport
pool with Page-0 offset 640 `arena_oom_flag`, `live_flag` / `static_pool_flag`,
inter-procedural `escape_min_slot`, and trap-safe `fork` / persistent staging),
and on 24 November 2026 for Unified Dynamic Arrays Phase 5 (removed
`Runtime.freeze` and the `GrowArray`/`ResizeArray` distinction;
`runtime.expected` shrinks to 7707 bytes), and on 25 November 2026 for Audit
Soundness + Trap Provenance (`r.create` `length > capacity_mask / stride`
overflow guard and Page-0 offset `772` `trap_site_offset` zeroing in `r.reset`;
`runtime.expected` is 7765 bytes), and on 27 November 2026 for Batch 1+2
(`stack_slow` best-fit large-chunk reuse within 4x and `r.reserve` for
`@storage.reserve`/`@storage.extend`; `runtime.expected` is 8371 bytes), and on
28 November 2026 for Batch 6 (extracted shared cold `push_grow` helper used by
`r.push`/`r.reserve` with gated `>= 8 MiB` in-place tail extension at
`arena_top`), and on 1 December 2026 for `r.allocate` clearing only the existing
pages when it grows linear memory, and for Batch 1A (2-bit `entry_capacity`
flags lifting single-array capacity to 1 GiB - 1 / 256M elements and
`r.open_array` automatic stack-to-heap spill), and on 23 December 2026 for
`r.check` testing only the generation and for 4,096 owner directory entries,
and on 24 December 2026 for `r.allocate` taking a free bank before it grows the
last one, and on 25 December 2026 for small functions that go into their
callers when the module is written, and on 26 December 2026 for opening the
owner of a new array in one step and for `r.create` checking its size without a
division (`runtime.expected` is 10626 bytes).
The output must equal the record, and Goose must not warn.

Usage: python3 compiler-goose/tools/test_direct.py [--goose EXE] [--stdlib DIR] [NAME ...]
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
REPOSITORY = ROOT.parent
LAWS = ROOT / "tests/direct"
GOOSEW_VERSION = os.environ.get("GOOSEW_VERSION", "v2026.6-25")


def default_goose() -> Path | None:
    exe = ".exe" if sys.platform == "win32" else ""
    candidates: list[Path] = []
    if env_bin := os.environ.get("GOOSEW_BIN"):
        candidates.append(Path(env_bin))
    candidates.append(REPOSITORY.parent / "goose-to-wasm/build/bin" / f"goosew{exe}")
    if on_path := shutil.which("goosew"):
        candidates.append(Path(on_path))
    candidates.append(ROOT / "build/goosew" / GOOSEW_VERSION / "bin" / f"goosew{exe}")
    for candidate in candidates:
        if candidate.is_file():
            return candidate
    return None


def default_stdlib(goose: Path) -> Path | None:
    if env_stdlib := os.environ.get("GOOSE_STDLIB"):
        path = Path(env_stdlib)
        if path.is_dir():
            return path
    resolved = goose.resolve()
    for candidate in (
        resolved.parent / "stdlib",
        resolved.parent.parent / "stdlib",
        REPOSITORY.parent / "goose-to-wasm/build/bin/stdlib",
        REPOSITORY.parent / "goose-to-wasm/stdlib",
    ):
        if candidate.is_dir():
            return candidate
    return None


def is_goosew(goose: Path) -> bool:
    return goose.stem.lower().startswith("goosew")


def run(command, cwd):
    result = subprocess.run(command, cwd=cwd, capture_output=True, text=True, stdin=subprocess.DEVNULL)
    if result.returncode != 0:
        raise SystemExit(f"{' '.join(map(str, command))} failed:\n{result.stderr}")
    return result.stdout.strip(), result.stderr


def check_law(name: str, goose_bin: Path, stdlib: Path):
    expected = (LAWS / f"{name}.expected").read_text().strip()
    with tempfile.TemporaryDirectory(prefix=f"squid-direct-{name}-") as scratch:
        # The law as main.goose beside the compiler's sources.
        work = Path(scratch)
        for part in ("direct", "support"):
            src = ROOT / "src" / part
            dst = work / part
            try:
                dst.symlink_to(src, target_is_directory=True)
            except OSError:
                shutil.copytree(src, dst)
        shutil.copy(LAWS / f"{name}.goose", work / "main.goose")
        if is_goosew(goose_bin):
            cmd = [
                str(goose_bin), "main.goose", "--stdlib", str(stdlib),
                "--target", "native", "-O2", "-o", str(work / "out.c"), "--run",
            ]
        else:
            cmd = [str(goose_bin), "main.goose", "--stdlib", str(stdlib)]
        actual, warnings = run(cmd, work)
    problems = []
    if actual != expected:
        problems.append("bytes differ")
    filtered_warnings = "\n".join(
        line for line in warnings.splitlines()
        if "[-Wunused-command-line-argument]" not in line
    )
    if "warning" in filtered_warnings:
        problems.append("Goose warnings")
    return name, problems, filtered_warnings, len(expected) // 2


def default_jobs(count: int) -> int:
    return max(1, min(count, os.cpu_count() or 4, 16))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("names", nargs="*")
    parser.add_argument("--goose", type=Path, default=None)
    parser.add_argument("--stdlib", type=Path, default=None)
    parser.add_argument("--jobs", type=int, default=None, help="parallel worker count")
    args = parser.parse_args()
    goose_bin = args.goose or default_goose()
    if goose_bin is None:
        parser.error("Goose compiler not found. Set GOOSEW_BIN or pass --goose.")
    stdlib = args.stdlib or default_stdlib(goose_bin)
    if stdlib is None:
        parser.error("Goose standard library not found. Set GOOSE_STDLIB or pass --stdlib.")
    names = args.names or sorted(path.stem for path in LAWS.glob("*.goose"))
    jobs = default_jobs(len(names)) if args.jobs is None else args.jobs
    if jobs < 1:
        raise SystemExit("--jobs must be positive")
    workers = min(jobs, max(1, len(names)))
    if workers == 1:
        results = [check_law(name, goose_bin, stdlib) for name in names]
    else:
        with ThreadPoolExecutor(max_workers=workers) as pool:
            results = list(pool.map(lambda n: check_law(n, goose_bin, stdlib), names))
    failed = False
    for name, problems, filtered_warnings, nbytes in results:
        if "Goose warnings" in problems:
            print(filtered_warnings, file=sys.stderr)
        print(f"{name}: {', '.join(problems) or 'ok'} ({nbytes} bytes)")
        failed = failed or bool(problems)
    if failed:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
