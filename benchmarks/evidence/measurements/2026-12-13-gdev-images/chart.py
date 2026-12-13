"""Summarize paired fresh processes and draw the end-to-end comparison."""
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

root = Path(__file__).parent.resolve()


def report(pairs, baseline, field, tag="mapped"):
    before, after = np.array([(row[baseline][field], row[tag][field])
                              for row in pairs.values()]).T
    reduction = 100 * (before - after) / before
    draws = np.random.default_rng(20261213).choice(reduction, (20000, len(pairs)))
    lo, hi = np.percentile(np.median(draws, axis=1), [2.5, 97.5])
    mid = np.median(reduction)
    print(f"{baseline} vs {tag} {field} {np.median(before):.3f} → {np.median(after):.3f}"
          f"  {mid:+.3f}% [{lo:+.3f}, {hi:+.3f}]  {sum(reduction > 0)}/{len(pairs)} improved")
    return mid, lo, hi


def series(path):
    data = [json.loads(row) for row in (root / path).read_text().splitlines()]
    assert data[0]["inputs"] == data[-1]["inputs"]
    pairs = {}
    print(path)
    for row in data:
        if "pair" in row:
            if "cached" in row:
                assert row["cached"] + row["fresh"] == 341
            pairs.setdefault(row["pair"], {})[row["tag"]] = row
        elif "prepare_ms" in row or "serial_wasm" in row or "image_bytes" in row:
            print(row)
    if path == "source.jsonl":
        for field in ("instructions", "ms"):
            report(pairs, "baseline", field, "candidate")
        return
    profile = pairs.pop(-1)
    print("bodies", profile["source"]["elaborated"], profile["mapped"]["elaborated"])
    results = {}
    for baseline in profile.keys() - {"mapped"}:
        results[baseline] = {field: report(pairs, baseline, field)
                             for field in ("open_ms", "ms", "cpu_ms", "instructions", "open_instructions")}
    for hit in (False, True):
        sample = [row for row in data if row.get("image") == hit]
        if sample:
            print("image", hit, {field: np.median([row[field] for row in sample]).item() / 1000
                                 for field in ("decode_us", "validation_us", "source_us")})
    return results


def draw():
    series("source.jsonl")
    std, ink, follow = [series(name) for name in ("std.jsonl", "ink.jsonl", "followup.jsonl")]
    navy, sea, amber, slate = "#102f45", "#037464", "#b56304", "#496576"
    fig = plt.figure(figsize=(11.5, 6.4))
    fig.text(.05, .90, "Cold Gdev builds with mapped library images",
             weight="bold", fontsize=18, color=navy)
    fig.text(.05, .84, "341 modules    /    8 workers    /    fresh process per build    /    no saved Wasm",
             fontsize=11, color=slate)
    rows = [std["previous"], ink["previous"], std["source"], ink["source"], follow["source"]]
    labels = ["Std", "Std + Ink", "Std", "Std + Ink", "Std + Ink, 32 more pairs"]
    for i, (metric, title) in enumerate([("instructions", "Fewer instructions"), ("ms", "Less time to Wasm")]):
        ax = fig.add_axes([.29 + .36*i, .215, .28, .51])
        ax.set_title(title, fontsize=12, color=navy, loc="left", weight="bold", pad=15)
        ax.axvline(0, color="#8998a3", lw=1.2)
        ax.axhline(2.6, color="#d4dfe3", lw=1)
        for pos, result, label in zip([4, 3.2, 1.8, 1, .2], rows, labels):
            mid, lo, hi = result[metric]
            color = sea if lo > 0 else amber
            ax.plot([lo, hi], [pos, pos], lw=3, color=color, solid_capstyle="round")
            ax.plot(mid, pos, "o", markersize=8, color=color)
            ax.text(1.035, pos, f"{mid:+.1f}%", transform=ax.get_yaxis_transform(),
                    va="center", color=color, weight="bold", fontsize=10)
            if not i:
                fig.text(.05, .215 + .51*(pos+.2)/5.05, label, fontsize=11, color=navy, va="center")
        ax.set_ylim(-.2, 4.85)
        ax.set_yticks([])
        ax.spines[:].set_visible(False)
        ax.xaxis.set_major_formatter("{x:g}%")
        ax.tick_params(length=0, labelcolor=slate, labelsize=9)
    for y, title in [(.695, "VS PREVIOUS BUNDLE"), (.47, "VS SOURCE")]:
        fig.text(.05, y, title, size=9.5, weight="bold", color=slate)
    fig.text(.05, .099, "Dots show median paired reductions. Lines show 95% bootstrap intervals. Higher is better.",
             size=10.5, color=slate)
    fig.text(.05, .055, "Each comparison uses 12 pairs unless indicated. Library preparation is separate.",
             size=10.5, color=slate)
    fig.savefig(root / "images.png", dpi=150)


if __name__ == "__main__":
    draw()
