"""Summarize within-round differences. Negative times favor the current policy."""
import csv
from math import comb
from pathlib import Path
from statistics import median

ROOT = Path(__file__).resolve().parent


def interval(values):
    # Distribution-free confidence interval for a median, from the two
    # binomial tails for the number of observations below that median.
    ordered = sorted(values)
    n = len(ordered)
    tail = 0
    for k in range(n):
        tail += comb(n, k)
        if 40 * tail > 2**n:
            return ordered[k], ordered[-1 - k]


def read(path):
    groups = {}
    with path.open() as stream:
        for row in csv.DictReader(stream):
            entry = row.get("entry", "d2_lighting")
            arm = groups.setdefault(entry, {}).setdefault(row["variant"], [])
            assert len(arm) == int(row["round"])
            arm.append({k: int(v) for k, v in row.items() if k.endswith("_us")})
    return groups


def measurements(previous, current, metric):
    assert len(previous) == len(current)
    a = [r[metric] for r in previous]
    b = [r[metric] for r in current]
    deltas = [y - x for x, y in zip(a, b)]
    low, high = interval(deltas)
    times = [median(a), median(b), median(deltas), low, high]
    return [t / 1000 for t in times] + [sum(d < 0 for d in deltas)]


def report(title, groups, old, new, metrics):
    print(f"\n{title}   {old} -> {new}   {len(groups[old])} pairs")
    print("                      old      new     delta    lower    upper    faster")
    for metric in metrics:
        *times, wins = measurements(groups[old], groups[new], metric)
        print(f"{metric[:-3]:16}", *(f"{value:8.2f}" for value in times), f"{wins:6}")


def lighting():
    first = read(ROOT / "paired.csv")["d2_lighting"]
    repeat = read(ROOT / "repeat.csv")["d2_lighting"]
    return {key: first[key] + repeat[key] for key in first}


def compare(title, groups):
    for old, new in (("previous", "current"), ("early", "late")):
        report(title, groups, old, new, ("wall_us", "emit_us", "load_us", "check_us", "cpu_us"))


if __name__ == "__main__":
    first = read(ROOT / "paired.csv")
    compare("d2_lighting first", first["d2_lighting"])
    compare("d2_lighting repeat", read(ROOT / "repeat.csv")["d2_lighting"])
    compare("d2_lighting combined", lighting())
    compare("cinematic", first["cinematic"])
    for name in ("split.csv", "split-repeat.csv"):
        split = read(ROOT / name)["d2_lighting"]
        report(name, split, "early", "late", ("pre_pool_us", "from_pool_us", "emit_us"))
