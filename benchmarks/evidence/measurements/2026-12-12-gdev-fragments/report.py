"""Summarize paired times. Input profile times are microseconds and fragment times nanoseconds."""

from collections import Counter
import json
from pathlib import Path
import random
from statistics import median
import sys


def overlap(part):
    child = sum(part[key] for key in ("childCpu", "finishCpu", "lowerCpu", "writeCpu"))
    return min(part["leftCpu"], child)


def modeled(row, modules):
    # Two available cores per split. Serialize all work outside the timed branches.
    work = sum(row["units"][m]["workerCpu"] for m in modules)
    return (work - sum(overlap(p) for p in row["parts"].values())) / 1e6


def compare(rows, field, measure=None):
    if measure is None:
        measure = lambda row: row[field] / (1 if field == "ms" else 1000)
    values = {tag: {r["pair"]: measure(r) for r in rows if r["tag"] == tag}
              for tag in ("baseline", "candidate")}
    before, after = values.values()
    assert before.keys() == after.keys() and len(before) * 2 == len(rows)
    deltas = [before[i] - after[i] for i in before]
    rng = random.Random(20261212)
    samples = sorted(median(rng.choices(deltas, k=len(deltas))) for _ in range(10_000))
    print(field, *(round(v, 2) for v in (median(before.values()), median(after.values()),
          median(deltas), samples[250], samples[9749])), sum(d > 0 for d in deltas), len(deltas))


def report(path):
    header, *rows, footer = map(json.loads, path.read_text().splitlines())
    assert header["inputs"] == footer["inputs"]
    catalog = Path(__file__).resolve().parent.parent / "2026-12-12-gdev-catalog"
    for reference in ("current.jsonl", "frozen.jsonl"):
        previous, *history, _ = map(json.loads, (catalog / reference).read_text().splitlines())
        if previous["inputs"] == header["inputs"]:
            known = {row["wasm"] for row in history}
            assert all(row["wasm"] in known for row in rows), "unexpected Wasm"
    print(path, header["inputs"][:12])
    print("metric, before ms, after ms, paired saving ms, 95% low, high, wins, pairs")
    for key in ("bodies", "lowerings", "modules", "sourceBytes"):
        assert len({r[key] for r in rows}) == 1, key
    profile = [r for r in rows if "check" in r]
    plain = [r for r in rows if "check" not in r]
    if plain:
        compare(plain, "ms")
    for field in ("check", "cpu", "backend"):
        compare(profile, field)
    for tag in ("baseline", "candidate"):
        group = [r for r in rows if r["tag"] == tag]
        print(tag, Counter(r["wasm"][:12] for r in group))
        print({key: sorted({r[key] for r in group if key in r})
               for key in ("bodies", "lowerings", "imports", "modules", "sourceBytes")})
    joined = [r["parts"] for r in profile if r.get("parts")]
    assert len(joined) * 2 == len(profile)
    modules = sorted(joined[0])
    assert all(sorted(parts) == modules for parts in joined)
    for module in modules:
        parts = [r[module] for r in joined]
        print(module, {key: round(median(p[key] for p in parts) /
              (1e6 if key.endswith(("Cpu", "Wall")) else 1), 2) for key in parts[0]})
        for field in ("checked", "published", "workerCpu"):
            compare(plain, f"{module} {field}", lambda r: r["units"][module][field] / 1e6)
        if len(modules) < 2:
            continue
        # A local publication saving may overlap other work. Hold the other
        # completion times fixed to estimate the direct effect on the last one.
        for tag in ("baseline", "candidate"):
            margins = [r["units"][module]["end"] -
                       max(r["units"][m]["end"] for m in modules if m != module)
                       for r in plain if r["tag"] == tag]
            print(module, tag, "last among splits", sum(d > 0 for d in margins),
                  "of", len(margins), "median positive part ms",
                  round(median(max(d, 0) for d in margins) / 1e6, 2))
    for field in ("published", "workerCpu"):
        compare(plain, f"sum {field}",
                lambda r: sum(r["units"][m][field] for m in modules) / 1e6)
    compare(profile, "modeled sum", lambda row: modeled(row, modules))
    for label, keys in (("transfer and restore", ("writeCpu", "readCpu", "adoptCpu")),
                        ("packet bytes", ("packetBytes",))):
        scale = 1 if label == "packet bytes" else 1e6
        print(label, round(median(sum(p[k] for p in r.values() for k in keys)
                                  for r in joined) / scale, 2))
    for key in ("planCpu", "finishCpu", "lowerCpu", "readCpu", "writeCpu", "adoptCpu", "mergeCpu"):
        print(key, round(median(sum(p[key] for p in r.values()) for r in joined) / 1e6, 2))


if __name__ == "__main__":
    for filename in sys.argv[1:]:
        report(Path(filename))
