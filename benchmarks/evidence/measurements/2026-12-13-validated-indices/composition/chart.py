"""Report paired reductions and draw CPU cost per vertex."""
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

root = Path(__file__).resolve().parent
data = json.loads((root / "results.json").read_text())
rows = data["samples"]


def savings(a, b):
    delta = 100 * (np.array(a) - b) / a
    draws = np.random.default_rng(20261213).choice(delta, (20000, len(delta)))
    lo, hi = np.percentile(np.median(draws, axis=1), [2.5, 97.5])
    return f"{np.median(delta):+.2f}% [{lo:+.2f}, {hi:+.2f}] {sum(delta > 0)}/{len(delta)}"


fig, ax = plt.subplots(figsize=(9, 4.65))
fig.subplots_adjust(left=.10, right=.97, top=.73, bottom=.185)
ink = "#172E44"
fig.text(.065, .875, "Ordering mesh vertices by x, y and z", color=ink, fontsize=20, weight="bold")
fig.text(.065, .80, "Wasm CPU per vertex in Node / V8    ·    36 paired rounds    ·    Lower is faster",
         color="#526781", fontsize=11)
x = np.arange(len(rows))
for offset, (tag, label, color) in enumerate([
    ("ink", "Ink with runtime checks", "#546B86"),
    ("dynamic", "Typed with runtime checks", "#C5652F"),
    ("strict", "Typed in strict mode", "#007669"),
]):
    medians = []
    for n, row in rows.items():
        values = row[tag]
        assert len(values) == 36
        ns = np.median(values) * 1000 / (row["calls"] * int(n))
        print(n, tag, f"{ns:.2f} ns", savings(values, row["strict"]))
        medians.append(ns)
    bars = ax.bar(x + (offset - 1) * .265, medians, width=.237, color=color, label=label)
    ax.bar_label(bars, fmt="%.1f", fontsize=9, padding=3, color=ink)
ax.set_xticks(x, [f"{int(n):,} vertices" for n in rows])
ax.set_ylabel("CPU per vertex (ns)", color=ink)
ax.tick_params(colors=ink, length=0, pad=6)
ax.set_ylim(0, ax.get_ylim()[1] * 1.22)
ax.set_axisbelow(True)
ax.grid(axis="y", color="#DFE7EE")
for spine in ax.spines.values():
    spine.set_visible(False)
ax.legend(ncols=3, loc="upper center", frameon=False, labelcolor=ink, fontsize=9.5)
fig.text(.065, .045, "Stable ordering, including point generation, index conversion, checksum and cleanup",
         color="#526781", fontsize=10)
fig.savefig(root / "mesh.png", dpi=180)

counts = data.get("instructions", {})
for tag, values in counts.items():
    ref = "ink" if tag in {"ink", "dynamic", "strict", "broad"} else "guarded"
    if tag.startswith("checked"):
        ref = "checked"
    print(tag, data["programs"][tag]["bytes"], np.median(values), savings(counts[ref], values))

fig, ax = plt.subplots(figsize=(9, 3.75))
fig.subplots_adjust(left=.31, right=.865, top=.69, bottom=.185)
fig.text(.065, .855, "Cold build cost of the same mesh sort", color=ink, fontsize=20, weight="bold")
fig.text(.065, .755, "Median user instructions    ·    16 fresh builds per version    ·    Lower is better",
         color="#526781", fontsize=11)
labels = ["Typed via std/sort", "Original Ink", "Typed via std/index"]
values = [np.median(counts[k]) / 1e6 for k in ["broad", "ink", "strict"]]
bars = ax.barh(labels, values, height=.54, color=["#C5652F", "#546B86", "#007669"])
ax.invert_yaxis()
ax.set_xticks([0, 100, 200, 300], ["0", "100M", "200M", "300M"])
ax.bar_label(bars, fmt="%.1fM", padding=5, fontsize=11, color=ink)
ax.tick_params(colors=ink, length=0, pad=8)
ax.set_axisbelow(True)
ax.grid(axis="x", color="#DFE7EE")
for spine in ax.spines.values():
    spine.set_visible(False)
fig.text(.065, .047, "The two typed versions emit identical Wasm. Importing std/index alone avoids two modules.",
         color="#526781", fontsize=10)
fig.savefig(root / "cold.png", dpi=180)
