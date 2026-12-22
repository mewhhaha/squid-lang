"""Check the per-round comparisons produced by run.sh."""
import csv
from pathlib import Path
from statistics import median
import sys


def rows(name):
    with (Path(sys.argv[1]) / (name + ".csv")).open() as f:
        return list(csv.DictReader(f))


def compare(samples):
    for name, times in samples.items():
        ratios = [a / b for a, b in zip(times, samples["before"], strict=True)]
        print(name, f"{median(times):.4f} ms, {1 - median(ratios):.2%} saved")
    ratios = [a / b for a, b in zip(samples["four"], samples["nested"], strict=True)]
    print("four vs nested", f"{median(ratios) - 1:+.2%}")


for order in ("ascending", "shuffled"):
    records = rows(order)
    print(order, "thread CPU")
    samples = {}
    for entry in rows("trace"):
        selected = [r for r in records if r["module"] == entry["module"]]
        assert [(int(r["process"]), int(r["round"])) for r in selected] == [
            (p, r) for p in (1, 2, 3) for r in range(48)]
        instructions = median(int(r["instructions"]) / int(r["items"]) for r in selected)
        print(entry["module"], f"{instructions:.2f} instructions/item")
        samples[Path(entry["module"]).stem] = [int(r["cpu_ns"]) / 1e6 for r in selected]
    compare(samples)

node = rows("node")
assert len(node) == 108
print("Node, wall time including transfer")
compare({name: [float(r[name]) for r in node] for name in node[0]})
