"""Report medians and within-round time changes for the paired runs."""
import csv
from pathlib import Path
from statistics import median


def rows(name):
    with open(name + ".csv") as f:
        return list(csv.DictReader(f))


def compare(samples):
    for shape in ("four", "nested"):
        old = samples["old-" + shape]
        new = samples["all-" + shape]
        ratios = [a / b for a, b in zip(new, old, strict=True)]
        print(shape, f"{median(old):.4f} to {median(new):.4f} ms, {median(ratios) - 1:+.2%}")
    ratios = [a / b for a, b in zip(samples["all-nested"], samples["all-four"], strict=True)]
    print("nested vs flat", f"{median(ratios) - 1:+.2%}")


for order in ("ascending", "shuffled"):
    records = rows(order)
    print(order, "x64 thread CPU")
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
