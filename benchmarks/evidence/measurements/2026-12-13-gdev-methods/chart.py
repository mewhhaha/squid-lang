"""Plot the release comparison and print paired summaries from the raw records."""
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np


root = Path(__file__).parent
tags = ("baseline", "candidate")
rng = np.random.default_rng(20261213)


def read(name):
    return [json.loads(line) for line in (root / name).read_text().splitlines()]


def summarize(label, before, after):
    savings = np.array(before) - np.array(after)
    samples = rng.choice(savings, (20000, len(savings)))
    lo, hi = np.percentile(np.median(samples, axis=1), [2.5, 97.5])
    medians = np.median(before), np.median(after)
    mid = np.median(savings)
    print(f"{label:<14} {medians[0]:7.2f} {medians[1]:7.2f}   {mid:+7.2f} "
          f"[{lo:+.2f}, {hi:+.2f}]  {(savings > 0).sum()}/{len(savings)}")
    return (*medians, mid, lo, hi)


counts = json.loads((root / "count.json").read_text())
first = read("release.jsonl")
second = read("repeat.jsonl")
assert first[0] == second[0] and first[-1] == second[-1]
assert first[0]["inputs"] == first[-1]["inputs"]
assert len(first) == len(second)
pairs = (len(first) - 2) // 4
stats = {}
for window, records in enumerate((first, second)):
    runs = records[1:-1]
    assert {r["modules"] for r in runs} == {counts["modules"]}
    assert len({r["sourceBytes"] for r in runs}) == 1
    assert {r["wasm"] for r in runs if r["tag"] == tags[0]} == {
        r["wasm"] for r in runs if r["tag"] == tags[1]
    }
    for key in ("worker_us", "check_us", "ms", "load_us", "backend_us"):
        values = {(r["pair"], r["tag"]): r[key] / (1 if key == "ms" else 1000)
                  for r in runs if ("worker_us" in r) == (key != "ms")}
        assert len(values) == 2 * pairs
        rows = [[values[i, t] for i in range(pairs)] for t in tags]
        stats[window, key] = summarize(f"{window + 1} {key}", *rows)

scales = {}
for name in ("shared", "chain"):
    scales[name] = {}
    for row in read(name + ".jsonl"):
        times = [np.array(row["worker_us"][t]) / 1000 for t in tags]
        scales[name][row["case"]] = summarize(f'{name} {row["case"]}', *times)

hardware = read("instructions.jsonl")
assert hardware[0] == first[0] and hardware[-1] == first[-1]
tree = hardware[1:-1]
assert {r["modules"] for r in tree} == {counts["modules"]}
assert {r["wasm"] for r in tree} == {r["wasm"] for r in runs}
by_pair = {(r["pair"], r["tag"]): r for r in tree}
n = len(tree) // 2
assert len(by_pair) == 2 * n


def counter_rows(field):
    return [np.array([by_pair[i, t][field] for i in range(n)]) for t in tags]


before, after = counter_rows("instructions")
summarize("millions", before / 1e6, after / 1e6)
summarize("counter ms", *counter_rows("ms"))
reduction = np.median((before - after) / before)
wins = (before > after).sum()

ink, muted, grid = "#132E44", "#4A6073", "#D7E1EA"
colors = ["#516581", "#007667"]
fig = plt.figure(figsize=(11, 8), facecolor="white")


def label(x, y, text, size, color=ink, weight="normal"):
    fig.text(x, y, text, size=size, color=color, weight=weight, va="center")


label(.052, .944, "Cold Gdev compilation", 22, weight="bold")
label(.637, .949, f"{reduction:.2%} fewer instructions", 15, colors[1], "bold")
label(.637, .908, f"Median change  ·  {wins}/{n} pairs improved", 10.5, muted)
label(.052, .891, f'{counts["modules"]} fresh modules   /   8 workers   /   {pairs} timing pairs per window', 12, muted)
label(.052, .812, "Time saved per build", 15, weight="bold")
label(.64, .812, "Median and 95% interval  ·  ms", 12, muted)
ax = fig.add_axes([.285, .566, .324, .207])
ax.spines[:].set_visible(False)
ax.axvline(0, color=muted, linewidth=1.2)
ax.set_yticks([])
ax.set_ylim(-.5, 3.5)
ax.tick_params(axis="x", colors=muted, length=0, pad=5, labelsize=10)
ax.xaxis.set_major_locator(plt.MaxNLocator(5))
ax.grid(axis="x", color=grid, linewidth=.8)
for y, (name, key) in enumerate([("End to end", "ms"), ("End to end", "ms"),
                                 ("Checker CPU", "worker_us"), ("Checker CPU", "worker_us")]):
    window = 1 - y % 2
    _, _, mid, lo, hi = stats[window, key]
    color = colors[1] if lo > 0 else colors[0]
    ax.plot([lo, hi], [y, y], color=color, linewidth=3, solid_capstyle="round")
    ax.scatter([mid], [y], s=104, color=color, edgecolor="white", zorder=4)
    center = .566 + (y + .5) * .207 / 4
    label(.052, center, name, 11, ink)
    label(.20, center, ["During", "After"][window], 10.5, muted)
    label(.64, center, f"{mid:+.1f}", 14, color, "bold")
    label(.755, center, f"{lo:+.1f} to {hi:+.1f}", 12, muted)
label(.052, .489, "During and after the test suite. Positive values favor the patch. "
      "End-to-end runs omit profiling.", 10.5, muted)

label(.052, .412, "Where the checker saves work", 15, weight="bold")
label(.052, .36, "Method imports in Gdev", 12, weight="bold")
frac = counts["prefix"] / counts["incoming"]
ax = fig.add_axes([.052, .275, .36, .053])
ax.barh(0, 1, color=grid)
ax.barh(0, frac, color=colors[1])
ax.set_xlim(0, 1)
ax.set_axis_off()
label(.065, .302, f"{frac:.1%} match the prefix", 11.5, "white", "bold")
label(.052, .221, f'{counts["prefix"]:,} of {counts["incoming"]:,} methods', 12, ink)
label(.052, .18, "can skip a hash lookup.", 12, ink)
label(.052, .118, f'{counts["whole_matches"]:,} catalogs matched in full.', 11, muted)

label(.506, .36, "Shared imports in a 130-module test", 12, weight="bold")
ax = fig.add_axes([.552, .129, .387, .184])
ax.spines[:].set_visible(False)
ax.tick_params(colors=muted, length=0, pad=5, labelsize=10)
ax.grid(axis="y", color=grid, linewidth=.8)
ax.set_axisbelow(True)
series = scales["shared"]
for i, color in enumerate(colors):
    values = [r[i] for r in series.values()]
    ax.plot(list(series), values, color=color, marker="o", linewidth=2.3)
    ax.annotate(f"{values[-1]:.1f}", (max(series), values[-1]), (7, 0), textcoords="offset points",
                va="center", color=color, fontsize=11, weight="bold")
ax.set_xticks(list(series))
ax.yaxis.set_major_locator(plt.MaxNLocator(4, integer=True))
ax.set_xlim(-2, max(series) + 10)
ax.margins(y=.15)
label(.505, .062, "Median checker CPU (ms) by imports per consumer", 10.5, muted)
label(.052, .062, "● Before", 11, colors[0], "bold")
label(.17, .062, "● After", 11, colors[1], "bold")
fig.savefig(root / "cold.png", dpi=180)
