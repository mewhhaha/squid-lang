"""Benchmark partitioned Gdev with the same compiler and worker count."""
import argparse
from hashlib import sha256
from itertools import permutations
import json
from pathlib import Path
import random
import shutil
import statistics
import tempfile
import time

from partition import layouts
from scripts.integration.gdev_project import gdev_project
from scripts.integration.project_client import ProjectClient


def prepare(root, folder, changes):
    # Copy only compiler inputs. A benchmark never writes to the original project.
    for directory in ("gdev/devtools", "gdev/pen", "gdev/src", "ink/lib"):
        shutil.copytree(root / directory, folder / directory)
    shutil.copyfile(root / "gdev/pen.json", folder / "gdev/pen.json")
    for path, text in changes.items():
        (folder / path.relative_to(root)).write_text(text)


def run(compiler, root, profile, changes, tag, i):
    project = gdev_project(root / "gdev", "std", "src/main.sq", compiler)
    start = time.monotonic_ns()
    with ProjectClient(**project, frontend_workers=8, profile_backend=profile) as client:
        result = client.build(sources=changes, timeout_ms=60_000)
        elapsed = (time.monotonic_ns() - start) / 1e6
        if not result.success:
            raise RuntimeError(result.diagnostics)
        s = result.stats
        assert not s["cachedModules"] and not s["sourceLoad"]["reusedSyntaxModules"]
        row = dict(tag=tag, i=i, ms=round(elapsed, 2), fresh=s["freshModules"],
                   hash=sha256(result.wasm).hexdigest())
        if profile:
            p = s["phaseProfile"]
            c = p["checking"]
            assert not c["parallel_retries"]
            row.update(check=p["phases"]["check"]["us"] / 1000,
                       cpu=c["parallel_worker_cpu_us"] / 1000,
                       backend=p["phases"]["backend"]["us"] / 1000,
                       nodes=c["type_nodes"], reads=c["parallel_declaration_reads"],
                       waits=c["parallel_declaration_waits"], imports=c["imported_schemes"],
                       bodies=s["frontend"]["body_elaborations"])
        else:
            row.update(sourceBytes=s["sourceBytes"])
    return row


def compare(args):
    trial = layouts(args.root)
    with tempfile.TemporaryDirectory() as tmp:
        roots = {}
        for tag, changes in trial.items():
            if args.profile:
                roots[tag] = args.root
            else:
                roots[tag] = Path(tmp) / tag
                prepare(args.root, roots[tag], changes)
        orders = list(permutations(trial))
        rng = random.Random(31 if args.profile else 878)
        for i in range(args.rounds or (18 if args.profile else 24)):
            if i % len(orders) == 0:
                rng.shuffle(orders)
            for tag in orders[i % len(orders)]:
                changes = trial[tag] if args.profile else None
                row = run(args.compiler, roots[tag], args.profile, changes, tag, i)
                print(json.dumps(row), flush=True)


def summarize(path):
    rows = [json.loads(line) for line in path.read_text().splitlines()]
    by_tag = {tag: {r["i"]: r for r in rows if r["tag"] == tag}
              for tag in ("base", "join", "direct")}
    base = by_tag["base"]
    assert all(group.keys() == base.keys() for group in by_tag.values())
    assert len(rows) == 3 * len(base)
    median = statistics.median
    for field in ("ms", "check", "cpu", "backend"):
        if field not in rows[0]:
            continue
        for tag, group in by_tag.items():
            values = [group[i][field] for i in base]
            savings = [base[i][field] - group[i][field] for i in base]
            rng = random.Random(31)
            draws = sorted(median(rng.choices(savings, k=len(base))) for _ in range(10_000))
            print(field, tag, "median", round(median(values), 2),
                  "paired saving", round(median(savings), 2),
                  "95% interval", round(draws[250], 2), round(draws[9749], 2),
                  "wins", sum(x > 0 for x in savings), "of", len(base))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(".."))
    parser.add_argument("--compiler", type=Path, default=Path("compiler-goose/build/squidc-goose"))
    parser.add_argument("--rounds", type=int)
    parser.add_argument("--profile", action="store_true")
    parser.add_argument("--summarize", type=Path)
    options = parser.parse_args()
    if options.summarize:
        summarize(options.summarize)
    else:
        compare(options)
