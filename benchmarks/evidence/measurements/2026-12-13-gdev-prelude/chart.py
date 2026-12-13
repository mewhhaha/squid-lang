"""Summarize paired release builds and draw the prelude comparison."""
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np


root = Path(__file__).parent
rng = np.random.default_rng(20261213)
counts = json.loads((root / "count.json").read_text())
tags = ("baseline", "candidate")


def read(name):
    return [json.loads(line) for line in (root / f"{name}.jsonl").read_text().splitlines()]


def summarize(label, before, after):
    savings = before - after
    samples = rng.choice(savings, (20000, len(savings)))
    lo, hi = np.percentile(np.median(samples, axis=1), [2.5, 97.5])
    print(f"{label:<14} {np.median(before):8.2f} {np.median(after):8.2f}  "
          f"{np.median(savings):+7.2f} [{lo:+.2f}, {hi:+.2f}]  "
          f"{(savings > 0).sum()}/{len(savings)}")
    return savings


def paired(rows, field, unit=1):
    values = {(r["pair"], r["tag"]): r[field] for r in rows}
    assert len(values) == len(rows)
    return np.array([[values[i, t] for i in range(len(rows) // 2)] for t in tags]) / unit


hardware, timing = read("instructions"), read("release")
assert hardware[0] == timing[0] and hardware[-1] == timing[-1]
assert hardware[0]["inputs"] == hardware[-1]["inputs"]
for rows in (hardware[1:-1], timing[1:-1]):
    assert {r["modules"] for r in rows} == {counts["modules"]}
    assert {r["wasm"] for r in rows if r["tag"] == tags[0]} == {
        r["wasm"] for r in rows if r["tag"] == tags[1]
    }
before, after = paired(hardware[1:-1], "instructions", 1e6)
saved = summarize("instructions M", before, after)
print("Median paired instruction reduction", f"{np.median(saved / before):.2%}")
summarize("counter ms", *paired(hardware[1:-1], "ms"))
plain = [r for r in timing[1:-1] if "worker_us" not in r]
profiled = [r for r in timing[1:-1] if "worker_us" in r]
elapsed = summarize("elapsed ms", *paired(plain, "ms"))
for key in ("worker_us", "check_us", "backend_us"):
    summarize(key, *paired(profiled, key, 1000))
for row in read("shared"):
    summarize(f'{row["case"]} imports', *(np.array(row["worker_us"][t]) / 1000 for t in tags))

ink, muted, green = "#152C40", "#516581", "#007667"
fig, axes = plt.subplots(2, 1, figsize=(10, 5.4))
fig.subplots_adjust(left=.075, right=.95, top=.7, bottom=.15, hspace=1.1)
fig.text(.06, .898, "Sharing the prelude index", fontsize=20, weight="bold", color=ink)
fig.text(.06, .825, f'Cold Gdev    /    {counts["modules"]} modules    /    '
         f'{counts["sharing"]} consumers reused {counts["shared_methods"]:,} method entries',
         fontsize=12, color=muted)
for ax, data, name, unit in zip(axes, [saved, elapsed],
                                ["User instructions saved", "Elapsed time saved"], ["M", "ms"]):
    center = np.median(data)
    ax.spines[:].set_visible(False)
    ax.set_yticks([])
    ax.tick_params(axis="x", colors=muted, length=0, pad=5, labelsize=10)
    ax.axhline(0, color="#DCE5ED", zorder=0)
    ax.axvline(0, color=muted, linewidth=1)
    ax.scatter(data, np.linspace(-.45, .45, len(data)), color=muted, alpha=.68, s=35)
    ax.axvline(center, color=green, linewidth=2)
    ax.set_title(f"{name}   /   {len(data)} pairs", loc="left", fontsize=12, color=ink, weight="bold")
    ax.set_title(f"Median  {center:+.1f} {unit}", loc="right", fontsize=12, color=green, weight="bold")
fig.text(.06, .04, "Each dot is one before-and-after pair. Positive values favor sharing. "
         "The green line marks the median.", color=muted, fontsize=10)
fig.savefig(root / "cold.png", dpi=180)
