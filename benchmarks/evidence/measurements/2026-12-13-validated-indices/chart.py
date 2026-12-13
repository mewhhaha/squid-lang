"""Recompute paired CPU savings and plot the three Wasm builds."""
import json
from pathlib import Path
import sys

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np


variant = sys.argv[1] if len(sys.argv) > 1 else "."
root = Path(__file__).parent / variant
metrics, engine, *rows = map(json.loads, (root / "results.jsonl").read_text().splitlines())
print(engine)
samples = {(row["round"], row["tag"]): row["cpu_us"] / 1000 for row in rows}
assert len(samples) == len(rows) == 108
times = {tag: np.array([samples[i, tag] for i in range(36)]) for tag in metrics}
for tag, baseline in times.items():
    saved = 100 * (baseline - times["proven"]) / baseline
    rng = np.random.default_rng(20261213)
    draws = rng.choice(saved, (20000, len(saved)))
    lo, hi = np.percentile(np.median(draws, axis=1), [2.5, 97.5])
    print(f"{tag:8} {np.median(baseline):.3f} ms  {np.median(saved):+.2f}%  "
          f"[{lo:+.2f}, {hi:+.2f}]  {(saved > 0).sum()}/36")

ink, muted, green = "#152C40", "#516581", "#007667"
fig, ax = plt.subplots(figsize=(9, 4))
fig.subplots_adjust(left=.30, right=.86, top=.7, bottom=.2)
title = {
    ".": "Validate the vertex IDs once",
    "callers": "Validate IDs before calling the helper",
    "generated": "Prove the bounds while generating vertex IDs",
    "returned": "Keep index bounds across function returns",
    "insertion": "Prove index bounds through insertion sort",
    "merging": "Prove index bounds through the full short sort",
    "radix": "Prove bucket writes in radix sorting",
    "radix/stdlib": "Prove bucket writes in std/sort.order_u32",
}[variant]
fig.text(.065, .855, title, fontsize=20, weight="bold", color=ink)
fig.text(.065, .76, "Wasm CPU per sample in Node / V8    ·    36 rounds    ·    Lower is faster",
         fontsize=12, color=muted)
labels = ["Runtime bounds checks", "Strict, repeated guard", "Strict, validated IDs"]
caption = "Each sample includes validation and eight calls. Vertical marks show medians."
if variant in {"generated", "returned"}:
    labels = ["Runtime bounds checks", "Strict, one validation scan", "Strict, inferred bounds"]
    caption = "Each sample includes eight calls with generation and swaps. Vertical marks show medians."
if variant == "returned":
    caption = "Each sample includes 32 calls that build and use the IDs. Vertical marks show medians."
if variant in {"insertion", "merging", "radix"}:
    labels = ["Runtime bounds checks", "Strict, explicit guards", "Strict, inferred bounds"]
    caption = "Eight calls per sample  ·  65,537 IDs per call  ·  Runs of 16  ·  Vertical lines mark medians"
if variant == "merging":
    caption = "4,096 calls per sample  ·  127 IDs per call  ·  Three merge passes  ·  Vertical lines mark medians"
if variant in {"radix", "radix/stdlib"}:
    caption = "Eight calls per sample  ·  65,537 IDs per call  ·  Four byte passes  ·  Vertical lines mark medians"
if variant == "radix/stdlib":
    labels = ["Runtime bounds checks", "Previous library", "Proven bucket writes"]
for y, tag in enumerate(["runtime", "guarded", "proven"]):
    values = times[tag]
    median = np.median(values)
    color = green if tag == "proven" else muted
    ax.scatter(values, y + np.linspace(-.24, .24, len(values)), color=color, alpha=.5, s=22)
    ax.vlines(median, y - .35, y + .35, color=color, linewidth=3)
    ax.text(1.02, y, f"{median:.2f} ms", transform=ax.get_yaxis_transform(),
            va="center", color=color, weight="bold")
ax.set_ylim(2.55, -.55)
ax.set_yticks(range(3), labels)
ax.spines[:].set_visible(False)
ax.tick_params(length=0, pad=6, colors=ink)
ax.set_axisbelow(True)
ax.grid(axis="x", color="#DCE5ED")
fig.text(.065, .045, caption,
         fontsize=10, color=muted)
fig.savefig(root / "vertices.png", dpi=180)
