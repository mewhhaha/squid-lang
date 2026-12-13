"""Summarize paired fresh builds. Positive reductions favor the candidate."""
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

root = Path(__file__).resolve().parent


def report(filename, metric, case=None):
    rows = [json.loads(line) for line in (root / filename).read_text().splitlines()]
    pairs = {}
    for row in rows:
        if metric in row and row.get("case") == case:
            pairs.setdefault(row["pair"], {})[row["tag"]] = row[metric]
    assert len(pairs) == (12 if case else 24)
    a, b = np.array([(row["baseline"], row["candidate"]) for row in pairs.values()]).T
    delta = (a - b) * 100 / a
    draws = np.random.default_rng(20261213).choice(delta, (20000, len(delta)))
    lo, hi = np.percentile(np.median(draws, axis=1), [2.5, 97.5])
    change = np.median(delta)
    print(case or metric, np.median(a), np.median(b),
          f"{change:+.3f}% [{lo:+.3f}, {hi:+.3f}] {sum(delta > 0)}/{len(delta)}")
    return delta, change, lo, hi


def chart():
    data = json.loads((root / "observations.json").read_text())
    d, median, lo, hi = report("instructions.jsonl", "instructions")
    for metric in ("cpu_ms", "ms"):
        report("timing.jsonl", metric)
    for case in ("lookup", "helpers"):
        report("focused.jsonl", "instructions", case)

    ink, green, slate = "#142F48", "#007669", "#516D85"
    fig, (counts, pairs) = plt.subplots(1, 2, figsize=(10, 4.3), width_ratios=[1, 1.4])
    fig.subplots_adjust(left=.12, right=.96, top=.67, bottom=.23, wspace=.44)
    fig.text(.055, .866, "Checking which arguments a function keeps", color=ink,
             weight="bold", fontsize=19)
    fig.text(.055, .78, "Cold Gdev builds   /   341 modules   /   8 frontend workers   /   No cached modules",
             fontsize=11, color=slate)
    scans = [data[k]["scans"] for k in ("before", "after")]
    bars = counts.barh(["Before", "After"], scans, height=.54, color=[slate, green])
    counts.invert_yaxis()
    counts.bar_label(bars, labels=[f"{n:,}" for n in scans], padding=4, color=ink)
    counts.set_xlim(0, max(scans)*1.24)
    counts.set_xticks([0, 2500, 5000, 7500])
    counts.set_title("Body scans for this analysis", loc="left", fontsize=11, color=ink)
    pairs.axhspan(lo, hi, color="#C8EBE4", zorder=0)
    pairs.axhline(median, color=green, lw=1.5)
    pairs.axhline(0, color=slate, lw=1)
    pairs.scatter(np.arange(1, len(d)+1), d, color=green, s=22, zorder=3)
    pairs.set_xticks([1, 6, 12, 18, 24])
    pairs.set_xlabel("Paired builds", color=slate)
    pairs.set_title("Whole compiler instruction saving (%)", loc="left", fontsize=11, color=ink)
    for ax in (counts, pairs):
        for spine in ax.spines.values():
            spine.set_visible(False)
        ax.tick_params(length=0, pad=5, colors=slate)
    fig.text(.055, .045, "Scans counted in a separate single-worker build. Shading shows the median’s 95% bootstrap interval.",
             fontsize=9.5, color=slate)
    fig.savefig(root / "cold.png", dpi=180)


if __name__ == "__main__":
    chart()
