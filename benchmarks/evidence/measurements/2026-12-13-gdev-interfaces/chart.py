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
    assert len(pairs) == 24
    a, b = np.array([(row["baseline"], row["candidate"]) for row in pairs.values()]).T
    delta = (a - b) * 100 / a
    draws = np.random.default_rng(20261213).choice(delta, (20000, len(delta)))
    lo, hi = np.percentile(np.median(draws, axis=1), [2.5, 97.5])
    change = np.median(delta)
    print(case or "gdev", metric, np.median(a), np.median(b),
          f"{change:+.3f}% [{lo:+.3f}, {hi:+.3f}] {sum(delta > 0)}/{len(delta)}")
    return delta, change, lo, hi


def chart():
    profiles = json.loads((root / "profiles.json").read_text())
    before, after = [r for r in profiles if r["project"] == "gdev" and r["tag"] != "edited"]
    avoided = before["body_elaborations"] - after["body_elaborations"]
    gdev = report("instructions.jsonl", "instructions")
    for metric in ("cpu_ms", "ms"):
        report("timing.jsonl", metric)
    small = report("focused.jsonl", "instructions", "original")
    report("focused.jsonl", "instructions", "edited")
    for case in ("original", "edited"):
        report("focused.jsonl", "ms", case)

    ink, green, slate = "#142F48", "#007669", "#516D85"
    fig, axes = plt.subplots(1, 2, figsize=(10, 4.65))
    fig.subplots_adjust(left=.085, right=.965, top=.665, bottom=.242, wspace=.32)
    fig.text(.05, .875, "Checking the standard prelude once per compiler build",
             color=ink, fontsize=18, weight="bold")
    fig.text(.05, .79, f"Gdev skips {avoided:,} body checks. Each dot is a fresh pair of builds.",
             color=slate, fontsize=11)
    for ax, data, label in zip(axes, (small, gdev), ("18 modules  /  4 workers", "Gdev  /  341 modules  /  8 workers")):
        points, center, lo, hi = data
        ax.set_title(label, fontsize=11, loc="left", color=ink, pad=10)
        ax.axhspan(lo, hi, color="#C8EBE4", zorder=0)
        ax.axhline(center, color=green, linewidth=1.5)
        ax.scatter(np.arange(1, 25), points, s=22, color=ink, zorder=3)
        ax.set_xticks([1, 6, 12, 18, 24])
        ax.yaxis.set_major_formatter("{x:g}%")
        ax.locator_params(axis="y", nbins=5)
        ax.tick_params(colors=slate, length=0, labelsize=9, pad=6)
        ax.grid(axis="y", color=slate, alpha=.12)
        ax.spines[:].set_visible(False)
        ax.text(0, -.32, f"{center:.2f}% fewer instructions", color=green,
                transform=ax.transAxes, fontsize=11, weight="bold")
    fig.text(.05, .03, "Paired reductions in user instructions   /   Separate scales   /   Line shows median, shading shows 95% interval",
             fontsize=9, color=slate)
    fig.savefig(root / "cold.png", dpi=150)


if __name__ == "__main__":
    chart()
