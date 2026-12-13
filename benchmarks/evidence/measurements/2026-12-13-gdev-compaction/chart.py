"""Recompute paired medians and plot the full change against PR 60."""
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np


root = Path(__file__).parent
ink, muted, green = "#152C40", "#516581", "#007667"
fig, axes = plt.subplots(2, 1, figsize=(9, 5))
fig.subplots_adjust(left=.085, right=.95, top=.7, bottom=.17, hspace=1.5)
fig.text(.065, .89, "Cold Gdev after both changes", fontsize=20, weight="bold", color=ink)
fig.text(.065, .81, "Shared prelude and Wasm compaction    /    341 modules    /    32 pairs",
         fontsize=12, color=muted)
for name in ("instructions", "backend", "combined"):
    lines = (root / f"{name}.jsonl").read_text().splitlines()
    start, *rows, finish = map(json.loads, lines)
    assert start["inputs"] == finish["inputs"]
    tags = ("baseline", "candidate")
    left, right = [{r["wasm"] for r in rows if r["tag"] == t} for t in tags]
    assert left == right
    assert {r["modules"] for r in rows} == {341}
    counter = name == "instructions"
    for ax, field, title in zip(axes, ["instructions" if counter else "cpu_ms", "ms"],
                                ["Total compiler CPU saved", "Elapsed time saved"]):
        times = {(r["pair"], r["tag"]): r[field] for r in rows}
        before, after = np.array([[times[i, tag] for i in range(len(rows) // 2)]
                                  for tag in tags]) / (1e6 if field == "instructions" else 1)
        saving = before - after
        rng = np.random.default_rng(20261213)
        samples = rng.choice(saving, (20000, len(saving)))
        lo, hi = np.percentile(np.median(samples, axis=1), [2.5, 97.5])
        center = np.median(saving)
        print(name, field, f"{np.median(before):.2f} → {np.median(after):.2f}   "
              f"{center:+.2f} [{lo:+.2f}, {hi:+.2f}]   {np.median(saving/before):+.2%}   "
              f"{(saving > 0).sum()}/{len(saving)}")
        if name != "combined":
            continue
        ax.spines[:].set_visible(False)
        ax.set_yticks([])
        ax.tick_params(axis="x", colors=muted, length=0, pad=5, labelsize=10)
        ax.axvline(0, color=muted, linewidth=1)
        ax.scatter(saving, np.linspace(-1, 1, len(saving)), color=muted, alpha=.68, s=35)
        ax.plot([lo, hi], [0, 0], color=green, linewidth=4)
        ax.scatter(center, 0, color=green, edgecolor="white", s=100, zorder=4)
        ax.set_title(title, loc="left", fontsize=12, color=ink, weight="bold")
        ax.set_title(f"Median  {center:+.1f} ms", loc="right", fontsize=12, color=green, weight="bold")
fig.text(.065, .035, "Each gray dot is a pair. The green bar shows the 95% interval for the median saving.",
         color=muted, fontsize=10)
fig.savefig(root / "combined.png", dpi=180)
