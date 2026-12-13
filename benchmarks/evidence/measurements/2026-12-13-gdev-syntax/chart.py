"""Render the PR figure and print paired summaries from the adjacent records."""
from pathlib import Path
import json

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np


root = Path(__file__).parent
records = [json.loads(line) for line in (root / "release.jsonl").read_text().splitlines()]
assert records[0]["inputs"] == records[-1]["inputs"]
runs = records[1:-1]
assert len({(row["modules"], row["sourceBytes"]) for row in runs}) == 1
scale = [json.loads(line) for line in (root / "scale.jsonl").read_text().splitlines()]
count = json.loads((root / "count.json").read_text())
assert count["modules"] == runs[0]["modules"]
tags = ["baseline", "candidate"]
colors = ["#516581", "#007667"]
ink, muted, grid = "#152C40", "#455C71", "#DAE3EB"
rng = np.random.default_rng(20261213)
intervals = {}


def summarize(name, pairs):
    a, b = np.array(pairs).T
    savings = a - b
    samples = rng.choice(savings, (20000, len(savings)))
    lo, hi = np.percentile(np.median(samples, axis=1), [2.5, 97.5])
    intervals[name] = (np.median(savings), lo, hi, (savings > 0).sum())
    print(f"{name:<12} {np.median(a):7.2f} {np.median(b):7.2f}  "
          f"{np.median(savings):+7.2f} [{lo:+.2f}, {hi:+.2f}]  "
          f"{(savings > 0).sum()}/{len(savings)}")
    return np.median(a), np.median(b)


data = {}
pairs = len(runs) // 4
for key, unit in [("ms", 1), ("load_us", 1000), ("load_kib", 1024),
                  ("check_us", 1000), ("worker_us", 1000), ("backend_us", 1000)]:
    values = {(r["pair"], r["tag"]): r[key] / unit for r in runs
              if ("load_us" in r) == (key != "ms")}
    assert len(values) == 2 * pairs
    data[key] = summarize(key, [[values[i, tag] for tag in tags] for i in range(pairs)])
for row in scale:
    summarize(f'{row["case"]} helpers', np.array([row["worker_us"][t] for t in tags]).T / 1000)

cpu = [json.loads(line) for line in (root / "cpu.jsonl").read_text().splitlines()]
assert cpu[0] == records[0] and cpu[-1] == records[-1]
for key in ("ms", "cpu_ms"):
    values = {(r["pair"], r["tag"]): r[key] for r in cpu[1:-1]}
    assert len(values) == 2 * pairs
    data["plain_" + key] = summarize("plain_" + key, [
        [values[i, tag] for tag in tags] for i in range(pairs)
    ])

fig = plt.figure(figsize=(11, 8.6), facecolor="white")


def label(x, y, text, size, color=ink, weight="normal"):
    fig.text(x, y, text, color=color, size=size, weight=weight, va="center")


label(.047, .944, "Squid   /   Cold compilation", 21, weight="bold")
for x, color, name in zip([.678, .837], colors, ["Before", "After"]):
    label(x, .946, "■", 17, color)
    label(x + .03, .944, name, 12, color, "bold")
label(.048, .886, f'Gdev   ·   {runs[0]["modules"]} modules   ·   8 workers   ·   '
      f'{pairs} fresh pairs per measure   ·   medians, lower is better', 11, muted)

for x, (key, title, unit) in zip([.048, .357, .666], [
    ("load_kib", "RSS growth during load", "MiB"), ("load_us", "Loading", "ms"),
    ("worker_us", "Checker worker CPU", "ms")
]):
    label(x, .825, title, 12, weight="bold")
    ax = fig.add_axes([x, .679, .283, .12])
    a, b = data[key]
    ax.barh([1, 0], [a, b], color=colors, height=.54)
    for y, value in enumerate([b, a]):
        ax.text(value + max(a, b) * .045, y, f"{value:.1f} {unit}",
                va="center", color=colors[1-y], fontsize=11, weight="bold")
    ax.set_xlim(0, max(a, b) * 1.63)
    ax.set_axis_off()

for y in (.653, .41):
    fig.add_artist(plt.Line2D([.048, .952], [y, y], color=grid))
label(.048, .606, "Gdev   /   End to end", 13, weight="bold")
label(.38, .606, "Paired savings in ms with 95% bootstrap intervals", 11, muted)
for x, header in zip([.048, .34, .48, .62, .854], ["Run", "Before", "After", "Paired saving", "Faster"]):
    label(x, .552, header, 11, muted, "bold")
for y, name, key in [(.505, "First window", "ms"), (.456, "Second window", "plain_ms")]:
    a, b = data[key]
    delta, lo, hi, wins = intervals[key]
    label(.048, y, name, 12)
    label(.34, y, f"{a:,.1f} ms", 11, colors[0], "bold")
    label(.48, y, f"{b:,.1f} ms", 11, colors[1], "bold")
    label(.62, y, f"{delta:+.1f}   [{lo:+.1f}, {hi:+.1f}]", 11)
    label(.854, y, f"{wins} / {pairs}", 11)

label(.048, .36, "Generated helpers   /   Checker CPU", 13, weight="bold")
label(.048, .32, "Sum across 4 workers in ms, 17 modules", 10.5, muted)
ax = fig.add_axes([.09, .083, .43, .197])
sizes = [r["case"] for r in scale]
for tag, color in zip(tags, colors):
    cpu = [r["median_us"][tag] / 1000 for r in scale]
    ax.plot(sizes, cpu, color=color, marker="o", lw=2.7, markersize=6)
    ax.text(sizes[-1] + 130, cpu[-1], f"{cpu[-1]:.1f}", va="center", color=color, weight="bold")
ax.set_xticks(sizes, [f"{s:,}" for s in sizes])
ax.set_xlim(230, 3850)
ax.set_ylim(bottom=0, top=ax.get_ylim()[1] * 1.05)
ax.spines[:].set_visible(False)
ax.tick_params(length=0, colors=muted, pad=6)
ax.grid(axis="y", color=grid)
ax.set_xlabel("Functions in one module", color=muted, labelpad=6)
label(.61, .36, "Gdev   /   Self-reference checks", 13, weight="bold")
label(.61, .275, f'{1-count["after"]/count["before"]:.0%} fewer', 23, colors[1], "bold")
label(.61, .222, "name comparisons", 13, weight="bold")
label(.61, .163, f'{count["before"]:,}   →   {count["after"]:,}', 13, muted)
label(.61, .10, f'Across {count["calls"]:,} checks during return', 11, muted)
label(.61, .064, "type refinement on the full project.", 11, muted)
fig.savefig(root / "cold.png", dpi=155)
