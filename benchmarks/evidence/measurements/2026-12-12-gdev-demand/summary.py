"""Summarize same-input paired builds and job demand observations."""
from collections import Counter
import json
from pathlib import Path
from statistics import median
import sys

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-12-gdev-catalog")
from report import compare, report


def observations(rows):
    for pct in rows[0]["timeline"]:
        print(pct, {k: median(r["timeline"][pct][k] for r in rows) for k in rows[0]["timeline"][pct]})
    for k in ("final", "contextFree", "scanned", "concrete", "scanUs", "replies", "replyUs",
              "retries", "serialUs"):
        print(k, median(r[k] for r in rows))
    for label in rows[0]["failures"]:
        counts = [r["failures"][label] for r in rows]
        print(label, median(c["jobs"] for c in counts),
              *(round(median(c[k] for c in counts) / 1e6, 2) for k in ("failedNs", "serialNs")))


def summary(path):
    header, *rows = map(json.loads, Path(path).read_text().splitlines())
    print(path, header["inputs"])
    if "timeline" in rows[0]:
        observations(rows)
        return
    assert header["inputs"] == rows.pop()["inputs"]
    assert len({(r["modules"], r["sourceBytes"]) for r in rows}) == 1
    for row in rows:
        row["mode"] = row["tag"]
    for mode in ("baseline", "candidate"):
        hashes = Counter(r["wasm"] for r in rows if r["mode"] == mode)
        print(mode, {key[:10]: count for key, count in hashes.items()})
    print("                           before    after    saved   95% interval     wins")
    for profile in (False, True):
        group = [r for r in rows if ("check" in r) == profile]
        assert Counter((r["pair"], r["mode"]) for r in group) == Counter(
            (i, mode) for i in range(len(rows) // 4) for mode in ("baseline", "candidate"))
        for key in (["check", "backend", "cpu"] if profile else ["ms", "process"]):
            divisor = 1 if key == "ms" else 1000
            report(key, *compare(group, "baseline", "candidate", lambda r: r[key] / divisor))
        if profile:
            for i, unit in enumerate(("wall", "cpu")):
                report(f"direct.emit_all {unit}", *compare(
                    group, "baseline", "candidate", lambda r: r["direct.emit_all"][i] / 1000))


if __name__ == "__main__":
    for path in sys.argv[1:]:
        summary(path)
