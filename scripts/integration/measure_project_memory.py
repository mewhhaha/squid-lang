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


def nested_type_sources():
    """Close inferred callback effects, then reopen them at many call sites."""
    value = "inc"
    for _ in range(15):
        value = f"{{ x: ({value}, i), y: i }}"
    code = ["func inc (i: U32): U32 => i + 1",
            f"func pair (i: U32) => return {{ apply: inc, value: ({value}, i) }}",
            "io run (n: U32): U32 =>"]
    code.extend(f"  let p{j} = pair n" for j in range(160))
    common = "\n".join(code) + "\n  return p0.apply n"
    return common + "\n", common + " + 1\n"


def json_asset_sources():
    """Keep generated Squid small while exercising the JSON reader with metadata."""
    data = {"meshes": ["first.mesh.json", "second.mesh.json"], "metadata": [{"label": "test"}] * 4096}
    original = json_text(data)
    data["meshes"].reverse()
    return original, json_text(data)


def prepare_json_asset(folder):
    entry, leaf = folder / "main.sq", folder / "catalog.json"
    entry.write_text('import * as catalog from "./catalog.json"\nio run (n: U32): U32 => n + (catalog.meshes).second\n')
    assets = dict(imports=[dict(path=leaf.name, module=leaf.name + ".sq", kind="catalog")], roots=[])
    return entry, leaf, assets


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
    native_assets = None
    if args.drive:
        game = ROOT / "website/src/games/drive"
        entry, leaf = game / "main.sq", game / "escort_grille.sq"
        source = leaf.read_text()
        before, after = {
            "literal": ("U32.to_f32 i * 0.063", "U32.to_f32 i * 0.062"),
            "operator": ("0.052 + 0.042 * c", "0.052 - 0.042 * c"),
            "helper": ("U32.to_f32 i * 0.063", "U32.to_f32 i * (0.063 + t_adjust i)"),
        }[args.drive]
        if source.count(before) != 1:
            raise RuntimeError(f"Cannot identify the Drive {args.drive} edit")
        changed = source.replace(before, after)
        if args.drive == "helper":
            changed += "\nfunc t_adjust (i: U32): F32 => U32.to_f32 i * 0.00001\n"
    elif args.json_asset:
        entry, leaf, native_assets = prepare_json_asset(folder)
        source, changed = json_asset_sources()
        leaf.write_text(source)
    else:
        entry = leaf = folder / "main.sq"
        source, changed = nested_type_sources() if args.nested_types else scan_sources()
        entry.write_text(source)
    opts = dict(executable=args.compiler, entry=entry, std_root=ROOT / "std",
                prelude=ROOT / "std/prelude.sq", frontend_workers=args.frontend_workers,
                runtime_index_checks=args.runtime_index_checks, native_assets=native_assets)
    change = {"asset_sources" if args.json_asset else "sources": {leaf: changed}}
    digests = {}

    def sample(client, step, edit=False):
        start = time.perf_counter_ns()
        result = client.build(timeout_ms=300_000, **(change if edit else {}))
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
                   nestedTypes=args.nested_types, jsonAsset=args.json_asset,
                   runtimeIndexChecks=args.runtime_index_checks,
                   medianMs={k: median(r["ms"] for r in rows if r["step"] == k)
                             for k in ("unchanged", "edit", "undo")})
    if "VmRSSKiB" in first:
        summary.update(initialKiB=first["VmRSSKiB"], finalKiB=rows[-1]["VmRSSKiB"],
                       peakKiB=rows[-1]["VmHWMKiB"],
                       growthAfterFirstUndoKiB=rows[-1]["VmRSSKiB"] - rows[2]["VmRSSKiB"])
    if "RssAnonKiB" in first:
        summary["anonGrowthAfterFirstUndoKiB"] = rows[-1]["RssAnonKiB"] - rows[2]["RssAnonKiB"]
    print(json_text(summary))


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--frontend-workers", type=int, default=1)
    parser.add_argument("--cycles", type=int, default=8)
    workload = parser.add_mutually_exclusive_group()
    workload.add_argument("--drive", choices=("literal", "operator", "helper"))
    workload.add_argument("--nested-types", action="store_true")
    workload.add_argument("--json-asset", action="store_true")
    parser.add_argument("--runtime-index-checks", action="store_true")
    args = parser.parse_args()
    if args.cycles < 1:
        parser.error("--cycles must be positive")
    with tempfile.TemporaryDirectory() as work:
        measure(args, Path(work))


if __name__ == "__main__":
    main()
