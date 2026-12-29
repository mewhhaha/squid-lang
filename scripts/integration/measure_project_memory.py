#!/usr/bin/env python3
"""Measure a project compiler's resident set after complete edit and undo replies."""

import argparse
from hashlib import sha256
from pathlib import Path
from statistics import median
import sys
import tempfile
import time

if __package__:
    from .project_client import ProjectClient, json_text
else:
    from project_client import ProjectClient, json_text


ROOT = Path(__file__).resolve().parents[2]


def scan_sources():
    """Add and remove a callee to exercise fresh emission even with literal relocation."""
    code = []
    for j in range(32):
        code.extend(["@[noinline]", f"func scan{j} (xs: #[U32]) -> (seed: U32): U32 =>",
                     "  let sum = seed", "  for x in xs:"])
        for k in range(10):
            code.append(f"    sum := self * 31 + x + {j + k}")
        code.append(f"  return sum + {j}")
    code.extend(["io run (n: U32): U32 =>", "  let xs = #[n, 1, 2, 3]", "  let total = n"])
    code.extend(f"  total := scan{j} xs total" for j in range(32))
    common = "\n".join(code) + "\n"
    return (common + "  return total\n",
            common + "  return adjust total n\n@[noinline]\nfunc adjust (x: U32) -> (n: U32): U32 => x + n\n")


def resident(pid):
    """Linux coordinator only. VmHWM is cumulative. RssAnon excludes file-backed code."""
    values = {}
    if sys.platform.startswith("linux"):
        for line in Path(f"/proc/{pid}/status").read_text().splitlines():
            field, _, value = line.partition(":")
            if field in ("VmRSS", "VmHWM", "RssAnon"):
                values[field + "KiB"] = int(value.split()[0])
    return values


def measure(args, folder):
    if args.drive:
        game = ROOT / "website/src/games/drive"
        entry, leaf = game / "main.sq", game / "escort_grille.sq"
        source = leaf.read_text()
        # Also exercise a shape change when literal edits can relocate.
        if args.drive == "literal":
            before, after = "U32.to_f32 i * 0.058", "U32.to_f32 i * 0.057"
        else:
            before, after = "0.067 + 0.046", "0.067 - 0.046"
        if source.count(before) != 1:
            raise RuntimeError(f"Cannot identify the Drive {args.drive} edit")
        changed = source.replace(before, after)
    else:
        entry = leaf = folder / "main.sq"
        source, changed = scan_sources()
        entry.write_text(source)
    opts = dict(executable=args.compiler, entry=entry, std_root=ROOT / "std",
                prelude=ROOT / "std/prelude.sq", frontend_workers=args.frontend_workers,
                runtime_index_checks=args.runtime_index_checks)
    digests = {}

    def sample(client, step, edit=False):
        start = time.perf_counter_ns()
        result = client.build(sources={leaf: changed} if edit else {}, timeout_ms=300_000)
        elapsed = (time.perf_counter_ns() - start) / 1e6
        if not result.success:
            raise RuntimeError(json_text(result.diagnostics))
        usage = resident(client.pid)
        digest = sha256(result.wasm).hexdigest()
        if digests.setdefault(edit, digest) != digest:
            raise RuntimeError(f"{step} differs from a fresh build")
        row = dict(step=step, revision=result.revision, ms=elapsed, sha256=digest,
                   cachedModules=result.stats["cachedModules"], freshModules=result.stats["freshModules"],
                   path=result.stats["analysis"]["path"], **usage)
        print(json_text(row), flush=True)
        return row

    with ProjectClient(**opts) as clean:
        sample(clean, "clean-edit", True)
    with ProjectClient(**opts) as server:
        first = sample(server, "initial")
        if digests[True] == digests[False]:
            raise RuntimeError("The test edit did not change the module")
        rows = []
        for _ in range(args.cycles):
            rows.append(sample(server, "unchanged"))
            rows.append(sample(server, "edit", True))
            rows.append(sample(server, "undo"))
    summary = dict(cycles=args.cycles, workers=args.frontend_workers, drive=args.drive,
                   runtimeIndexChecks=args.runtime_index_checks,
                   medianMs={k: median(r["ms"] for r in rows if r["step"] == k)
                             for k in ("unchanged", "edit", "undo")})
    if "VmRSSKiB" in first:
        summary.update(initialKiB=first["VmRSSKiB"], finalKiB=rows[-1]["VmRSSKiB"],
                       peakKiB=rows[-1]["VmHWMKiB"],
                       growthAfterFirstUndoKiB=rows[-1]["VmRSSKiB"] - rows[2]["VmRSSKiB"])
    print(json_text(summary))


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--frontend-workers", type=int, default=1)
    parser.add_argument("--cycles", type=int, default=8)
    parser.add_argument("--drive", choices=("literal", "operator"))
    parser.add_argument("--runtime-index-checks", action="store_true")
    args = parser.parse_args()
    if args.cycles < 1:
        parser.error("--cycles must be positive")
    with tempfile.TemporaryDirectory() as work:
        measure(args, Path(work))


if __name__ == "__main__":
    main()
