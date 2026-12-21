"""Replay the December survey with the missing project inputs restored."""
from collections import Counter
import csv
from pathlib import Path
import subprocess
import sys
import tempfile

SURVEY = Path(__file__).resolve().parents[1] / "2026-12-21-survey"
sys.path.insert(0, str(SURVEY))
import pen_sessions
import survey

CONTEXT = {"case-studies/gdev-seeds.sq", "language/spark_routes.sq",
           "http-server/catalog.sq", "http-server/trie.sq"}


def main():
    cc = survey.ROOT / "compiler-goose/build/squidc-goose"
    with (SURVEY / "survey.csv").open() as source:
        previous = {row["entry"]: row for row in csv.DictReader(source)}
    counts = Counter()
    seen = set()
    for path, mode in survey.targets():
        if path.is_relative_to(survey.PEN):
            pen_sessions.measure(cc, path)
            counts["Pen sessions"] += 1
            continue
        name = str(path.relative_to(survey.WORK))
        if name.removeprefix("squid-lang/benchmarks/") in CONTEXT:
            seen.add(name)
            continue
        reference = previous[name]
        with tempfile.TemporaryDirectory() as work:
            cmd = survey.command(cc, path, mode, Path(work))
            if int(reference["runtime_checks"]) or path.name == "ink_ecs_bench.sq":
                if "--runtime-index-checks" not in cmd:
                    cmd.append("--runtime-index-checks")
            result, _, _ = survey.run(cmd)
        if path.parent.name == "rejected" and path.is_relative_to(survey.INK):
            if not result["code"] or result["code"] != reference["code"]:
                raise RuntimeError((name, result))
            counts["expected rejections"] += 1
        elif result["wasm"]:
            counts["direct builds"] += 1
        else:
            raise RuntimeError((name, result))
    if len(seen) != len(CONTEXT):
        raise RuntimeError(seen)
    subprocess.run([sys.executable, survey.ROOT / "benchmarks/project_entries.py"], check=True)
    counts["contextual builds"] += len(seen)
    print(dict(counts), "total", counts.total())


if __name__ == "__main__":
    main()
