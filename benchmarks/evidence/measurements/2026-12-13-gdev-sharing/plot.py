"""Summarize paired timings, instruction counts and separate memory probes."""
import json
from pathlib import Path
import sys

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-13-gdev-images")
from chart import report


def plot(path):
    data = [json.loads(row) for row in path.read_text().splitlines()]
    assert data[0]["inputs"] == data[-1]["inputs"]
    pairs = {}
    memory = {}
    for row in data:
        if row.get("pair", -1) >= 0:
            pairs.setdefault(row["pair"], {})[row["tag"]] = row
        if "sample" in row:
            memory.setdefault((row["tag"], row["iteration"]), []).append(row["peak_kib"] / 1024)
    for tag in ("previous", "source"):
        for metric in ("instructions", "cpu_ms", "ms", "open_ms"):
            report(pairs, tag, metric, "shared")
    for metric in ("instructions", "cpu_ms", "ms"):
        report(pairs, "previous_source", metric, "source")
    print("Peak MiB", {key: np.median(value).item() for key, value in memory.items()})
    navy, teal, slate = "#102f45", "#037464", "#496576"
    fig = plt.figure(figsize=(10.2, 5))
    fig.text(.055, .88, "Sharing verified library tables in Gdev", fontsize=18,
             weight="bold", color=navy)
    fig.text(.055, .8, "115 library modules    /    226 fresh modules    /    8 workers",
             color=slate, fontsize=11)
    for i, label in enumerate(["First build", "Second build"]):
        ax = fig.add_axes([.055 + i * .47, .28, .41, .37])
        ax.set_title(label, fontsize=12, weight="bold", color=navy, loc="left")
        for j, (tag, text, color) in enumerate([("previous", "Copied", slate),
                                                ("shared", "Shared", teal)]):
            values = memory[tag, i]
            peak = np.median(values)
            ax.barh(1 - j, peak, color=color, height=.76)
            ax.text(12, 1 - j, text, color="white", va="center", weight="bold")
            ax.text(peak + 7, 1 - j, f"{peak:.0f} MiB", va="center", color=navy, weight="bold")
        ax.set_xlim(0, max(max(v) for v in memory.values()) * 1.26)
        ax.axis("off")
    n = len(memory["shared", 0])
    fig.text(.055, .145, f"Median peak resident memory of the compiler process in {n} fresh sessions per version.",
             color=slate, fontsize=10)
    fig.text(.055, .09, "Each session built twice with the same library. Both builds checked all 226 application modules.",
             color=slate, fontsize=10)
    fig.savefig(path.with_suffix(".png"), dpi=160)


if __name__ == "__main__":
    root = Path(__file__).parent
    plot(root / "sharing.jsonl")
    for filename, before, after in (("source.jsonl", "previous_source", "source"),
                                    ("library.jsonl", "previous", "shared")):
        rows = [json.loads(line) for line in (root / filename).read_text().splitlines()]
        assert rows[0]["inputs"] == rows[-1]["inputs"]
        pairs = {}
        for row in rows:
            if "pair" in row:
                pairs.setdefault(row["pair"], {})[row["tag"]] = row
        for metric in ("instructions", "cpu_ms", "ms", "user_ms", "system_ms", "faults"):
            report(pairs, before, metric, after)
