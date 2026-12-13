"""Summarize paired guest CPU times. Positive savings favor strict mode."""
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np


root = Path(__file__).parent
rows = [json.loads(line) for line in (root / "results.jsonl").read_text().splitlines()]
rng = np.random.default_rng(20261213)
fig, axes = plt.subplots(2, 1, figsize=(9, 5), sharex=True)
fig.subplots_adjust(left=.085, right=.95, top=.7, bottom=.17, hspace=1)
ink, muted, green = "#152C40", "#516581", "#007667"
fig.text(.065, .89, "Proving complete rows", weight="bold", fontsize=20, color=ink)
fig.text(.065, .81, "Guest CPU saved in Node / V8     ·     32 alternating pairs per loop",
         fontsize=12, color=muted)
for ax, name in zip(axes, ["Twelve-column loop", "Reduced Wchair prop decoder"]):
    info, engine, *rows = rows
    timings, rows = rows[:64], rows[64:]
    by_pair = {(t["pair"], t["tag"]): t["cpu_us"] for t in timings}
    before, after = [np.array([by_pair[i, tag] for i in range(32)]) / 1000
                     for tag in ("runtime", "strict")]
    savings = (before - after) / before * 100
    center = np.median(savings)
    lo, hi = np.percentile(np.median(rng.choice(savings, (20000, 32)), axis=1), [2.5, 97.5])
    print(info["case"], engine)
    print(f"{np.median(before):.3f} → {np.median(after):.3f} ms   {center:+.2f}% "
          f"[{lo:+.2f}, {hi:+.2f}]   {(savings > 0).sum()}/32")
    ax.spines[:].set_visible(False)
    ax.set_yticks([])
    ax.tick_params(axis="x", colors=muted, length=0, pad=5, labelsize=10)
    ax.axhline(-.5, color="#DCE5ED", zorder=0)
    ax.axvline(0, color=muted, linewidth=1)
    ax.scatter(savings, range(-16, 16), color=muted, alpha=.68, s=35)
    ax.axvline(center, color=green, linewidth=2)
    ax.set_title(name, loc="left", fontsize=12, color=ink, weight="bold")
    ax.set_title(f"Median  {center:+.1f}%", loc="right", fontsize=12, color=green, weight="bold")
assert not rows
fig.text(.065, .04, "Each dot is one pair. Positive percentages favor the proven loop. "
         "The green line marks the median.", color=muted, fontsize=10)
fig.savefig(root / "rows.png", dpi=180)
