"""Summarize paired release and early-emission samples in milliseconds."""
from collections import Counter
import json
from pathlib import Path
from statistics import median
import sys

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-12-gdev-catalog")
from report import compare, report


def summary(path):
    header, *rows, tail = map(json.loads, Path(path).read_text().splitlines())
    assert header["inputs"] == tail["inputs"]
    assert len({(r["modules"], r["sourceBytes"]) for r in rows}) == 1
    print(path, header["inputs"])
    for row in rows:
        row["mode"] = row["tag"]
    control = {r["wasm"] for r in rows if r["mode"] == "baseline"}
    for mode in ("baseline", "candidate"):
        hashes = Counter(r["wasm"] for r in rows if r["mode"] == mode)
        print(mode, {key[:10]: count for key, count in hashes.items()})
        assert hashes.keys() <= control
    print("                           before    after    saved   95% interval     wins")
    for profile in (False, True):
        group = [r for r in rows if ("check" in r) == profile]
        assert Counter((r["pair"], r["mode"]) for r in group) == Counter(
            (i, mode) for i in range(len(rows) // 4) for mode in ("baseline", "candidate"))
        for key in (["check", "backend", "cpu"] if profile else ["ms", "process"]):
            divisor = 1 if key == "ms" else 1000
            report(key, *compare(group, "baseline", "candidate", lambda r: r[key] / divisor))
        if "direct.lambda_sets" in group[0]:
            for key in ("direct.lambda_sets", "direct.emit_all"):
                for i, unit in enumerate(("wall", "cpu")):
                    report(f"{key} {unit}", *compare(
                        group, "baseline", "candidate", lambda r: r[key][i] / 1000))
    waves = [r["overlap"] for r in rows if "overlap" in r]
    if waves:
        print("seeds", median(v["launch"][0][0] for v in waves))
        print("matches, reused, bytes, rejections by category",
              list(map(median, zip(*(v["consumed"][0] for v in waves)))))
        print("setup ms", median((v["launch"][0][2] - v["launch"][0][1]) / 1e6 for v in waves))
        print("worker CPU ms", median(sum(t[2] for t in v["finished"]) / 1e6 for v in waves))
        gaps = [(v["joined"][0][0] - max(t[1] for t in v["finished"])) / 1e6 for v in waves]
        print("finished early", sum(i >= 0 for i in gaps), "median lead ms", median(gaps))


if __name__ == "__main__":
    for path in sys.argv[1:]:
        summary(path)
