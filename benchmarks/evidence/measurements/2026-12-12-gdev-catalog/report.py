"""Summarize paired cold and group measurements, in milliseconds."""

import json
from pathlib import Path
import random
import re
from statistics import median
import sys

HERE = Path(__file__).resolve().parent


def report(label, before, after):
    savings = [x - y for x, y in zip(before, after, strict=True)]
    rng = random.Random(20261212)
    samples = sorted(median(rng.choices(savings, k=len(savings))) for _ in range(10_000))
    wins = sum(d > 0 for d in savings)
    print(f"{label:24} {median(before):8.2f} {median(after):8.2f} "
          f"{median(savings):8.2f} [{samples[250]:7.2f}, {samples[9749]:7.2f}] "
          f"{wins:2}/{len(savings)}")


def compare(rows, before, after, metric):
    def series(tag):
        values = {row["pair"]: metric(row) for row in rows if row["mode"] == tag}
        return [values[i] for i in range(len(values))]

    return series(before), series(after)


def cold(rows):
    for row in rows:
        row["mode"] = row["tag"]
    plain = [row for row in rows if "check" not in row]
    profiled = [row for row in rows if "check" in row]
    if plain:
        report("cold wall", *compare(plain, "baseline", "candidate", lambda row: row["ms"]))
    keys = ["check", "cpu", "backend"]
    if "mainCpu" in profiled[0]:
        keys.extend(["mainCpu", "mainQueued"])
    for key in keys:
        report(key, *compare(profiled, "baseline", "candidate", lambda row: row[key] / 1000))
    for key in ("requests", "bodies", "imports", "nodes"):
        print(key, *(sorted({row[key] for row in profiled if row["mode"] == mode})
                      for mode in ("baseline", "candidate")))


def branches(rows):
    def total(row, *fields):
        return sum(part[key] for part in row["parts"].values() for key in fields) / 1e6

    def cpu(row):
        # The worker counter excludes the separately forked process.
        child = total(row, "rightCpu", "publishCpu") if row["mode"] == "split" else 0
        return row["cpu"] / 1000 + child

    report("worker CPU + child", *compare(rows, "standard", "split", cpu))
    report("check", *compare(rows, "standard", "split", lambda row: row["check"] / 1000))
    report("sum of branch times", *compare(
        rows, "serial", "split",
        lambda row: total(row, "serialWall" if row["mode"] == "serial" else "joinedWall")))
    plans = dict(re.findall(r'if unit==(\d+) \{return "(\d+)"', (HERE / "groups.patch").read_text()))
    split = [r for r in rows if r["mode"] == "split"]
    for field in ("replayCpu", "publishCpu"):
        print(field, round(median(total(r, field) for r in split), 2))
    for unit, layout in plans.items():
        def hits(row, group):
            return sum(layout[binding - 1] == group for _, binding in row["parts"][unit].get("hits", []))

        print(unit, "reads (common, child)", sorted({(hits(r, "0"), hits(r, "2")) for r in split}))


if __name__ == "__main__":
    for path in map(Path, sys.argv[1:]):
        header, *rows, footer = map(json.loads, path.read_text().splitlines())
        assert header["inputs"] == footer["inputs"]
        print(path.name, "before, after, paired saving, 95% bootstrap interval, wins")
        (cold if "binaries" in header else branches)(rows)
