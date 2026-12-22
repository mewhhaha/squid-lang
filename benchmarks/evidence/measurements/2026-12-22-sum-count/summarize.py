"""Summarize paired rounds in a directory populated by run.sh."""
import csv
from pathlib import Path
from statistics import median
import sys

folder = Path(sys.argv[1])
suffix = sys.argv[2] if len(sys.argv) > 2 else ""
with (folder / f"trace{suffix}.csv").open() as f:
    trace = list(csv.DictReader(f))

for order in ("ascending", "shuffled"):
    with (folder / f"{order}{suffix}.csv").open() as f:
        rows = list(csv.DictReader(f))
    rounds = [(p, r) for p in (1, 2, 3) for r in range(48)]
    samples = {}
    print(order, "median CPU ms, paired CPU and wall savings vs base")
    for entry in trace:
        module = entry["module"]
        selected = [r for r in rows if r["module"] == module]
        assert [(int(r["process"]), int(r["round"])) for r in selected] == rounds
        instructions = median(int(r["instructions"]) / int(r["items"]) for r in selected)
        assert abs(instructions - int(entry["instructions"])) < 0.1
        samples[module] = selected
        ms = median(int(r["cpu_ns"]) for r in selected) / 1e6
        savings = []
        for metric in ("cpu_ns", "wall_ns"):
            ratio = median(int(a[metric]) / int(b[metric])
                           for a, b in zip(selected, samples["./base.so"], strict=True))
            savings.append(f"{1-ratio:.2%}")
        print(module, f"{ms:.4f}", *savings)
    for candidate, reference in [("both", "literal"), ("both", "loop"), ("length", "both")]:
        ratios = [int(a["cpu_ns"]) / int(b["cpu_ns"]) for a, b in
                  zip(samples[f"./{candidate}.so"], samples[f"./{reference}.so"], strict=True)]
        print(candidate, "vs", reference, f"{1-median(ratios):.2%}")
