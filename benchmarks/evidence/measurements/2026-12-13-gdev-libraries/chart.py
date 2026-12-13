"""Show body work separately from the cost of opening an explicit bundle."""
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

root = Path(__file__).resolve().parent


def report(rows, tag, base, field):
    keys = sorted(rows)
    before, after = np.array([(rows[k][base][field], rows[k][tag][field]) for k in keys]).T
    reduction = (before - after) / before * 100
    draws = np.random.default_rng(20261213).choice(reduction, (20000, len(keys)))
    lo, hi = np.percentile(np.median(draws, axis=1), [2.5, 97.5])
    print(f"{base} vs {tag} {field} {np.median(before):.3f} → {np.median(after):.3f}"
          f"  {np.median(reduction):+.3f}% [{lo:+.3f}, {hi:+.3f}]"
          f"  {sum(reduction > 0)}/{len(keys)} improved")


def read(filename):
    data = [json.loads(line) for line in (root / filename).read_text().splitlines()]
    assert data[0]["inputs"] == data[-1]["inputs"]
    by_pair = {}
    for row in data[2:-1]:
        row["after_open"] = row["instructions"] - row["open_instructions"]
        row["build_ms"] = row["ms"] - row["open_ms"]
        assert row["fresh"] + row["cached"] == 341
        by_pair.setdefault(row["pair"], {})[row["tag"]] = row
    profile = by_pair.pop(-1)
    assert len(by_pair) == 12
    print(filename)
    comparisons = [("source", "library")]
    if "baseline" in profile:
        comparisons.insert(0, ("baseline", "source"))
    for base, tag in comparisons:
        for metric in ("instructions", "after_open", "cpu_ms", "ms", "build_ms"):
            report(by_pair, tag, base, metric)

    return profile, by_pair


def chart():
    controls = [json.loads(line) for line in (root / "source.jsonl").read_text().splitlines()]
    assert controls[0]["inputs"] == controls[-1]["inputs"]
    by_pair = {}
    for row in controls[1:-1]:
        by_pair.setdefault(row["pair"], {})[row["tag"]] = row
    assert len(by_pair) == 24
    print("source.jsonl")
    for metric in ("instructions", "ms"):
        report(by_pair, "candidate", "baseline", metric)
    std_profile, std_runs = read("builds.jsonl")
    ink_profile, ink_runs = read("ink.jsonl")
    assert std_profile["source"]["elaborated"] == ink_profile["source"]["elaborated"]
    cases = [(std_profile, std_runs, "source"), (std_profile, std_runs, "library"),
             (ink_profile, ink_runs, "library")]
    ink, sea, amber, slate = "#132E45", "#037464", "#EFA846", "#52697C"
    fig = plt.figure(figsize=(11.5, 7.3))
    axes = [fig.add_axes((x, .525, .376, .25)) for x in (.07, .574)]
    fig.text(.05, .91, "Gdev checks fewer bodies, but opening the bundle costs time",
             fontsize=16, color=ink, weight="bold")
    fig.text(.05, .853, "341 modules   /   8 workers   /   12 paired builds per library   /   fresh process each time",
             fontsize=11, color=slate)
    y = [2, 1, 0]
    for i, ax in enumerate(axes):
        ax.set_title(("Function bodies checked", "User instructions, billions")[i],
                     fontsize=12, color=ink, loc="left", pad=10)
        values = np.array([profile[tag]["elaborated"] if not i else
                           np.median([r[tag]["instructions"] for r in by_pair.values()]) / 1e9
                           for profile, by_pair, tag in cases])
        startup = np.array([np.median([r[tag]["open_instructions"] for r in by_pair.values()])
                            / 1e9 for profile, by_pair, tag in cases]) * i
        ax.barh(y, values, height=.56, color=sea)
        ax.barh(y, startup, height=.56, color=amber)
        for pos, value, offset, label in zip(y, values, startup, ("Source", "Std", "Std + Ink")):
            ax.text(offset + max(values)*.04, pos, label, va="center", color="white", fontsize=11)
            ax.text(value + max(values)*.035, pos, f"{value:,.0f}" if not i else f"{value:.2f}",
                    va="center", color=ink, fontsize=11, weight="bold")
        ax.set_xlim(0, max(values)*1.25)
        ax.set_ylim(-.48, 2.48)
        ax.axis("off")
    fig.text(.07, .469, "One separate profiled build per mode", color=slate, fontsize=10)
    fig.text(.575, .469, "■", color=amber, fontsize=13)
    fig.text(.6, .469, "Open and validate", color=slate, fontsize=10)
    fig.text(.773, .469, "■", color=sea, fontsize=13)
    fig.text(.8, .469, "After open", color=slate, fontsize=10)
    fig.text(.07, .368, "Elapsed time compared with source", fontsize=12, color=ink)
    ax = fig.add_axes((.238, .122, .67, .20))
    ax.axvline(0, color=slate, lw=1, zorder=0)
    for i, runs in enumerate((std_runs, ink_runs)):
        for j, field in enumerate(("build_ms", "ms")):
            delta = np.array([100*(pair["library"][field]/pair["source"][field] - 1)
                              for pair in runs.values()])
            samples = np.random.default_rng(20261213).choice(delta, (20000, len(runs)))
            lo, hi = np.percentile(np.median(samples, axis=1), [2.5, 97.5])
            center = np.median(delta)
            pos = 3 - i*2 - j
            color = sea if j == 0 else "#BA5504"
            ax.plot([lo, hi], [pos, pos], color=color, lw=2.2)
            ax.scatter(center, pos, s=56, color=color, zorder=3)
            ax.text(max(hi, 0) + 1.2, pos, f"{center:+.2f}%", color=color, fontsize=11,
                    va="center", weight="bold")
    ax.set_yticks([3, 2, 1, 0], ["Std   ·   after open", "Std   ·   full build",
                                "Std + Ink   ·   after open", "Std + Ink   ·   full build"])
    ax.set_ylim(-.48, 3.48)
    ax.set_xlim(-16, 43)
    ax.set_xticks([-10, 0, 10, 20, 30, 40])
    ax.xaxis.set_major_formatter("{x:g}%")
    ax.tick_params(length=0, colors=slate, pad=6)
    ax.grid(axis="x", color=slate, alpha=.12)
    ax.spines[:].set_visible(False)
    fig.text(.07, .028, "Dots show paired medians. Lines show 95% bootstrap intervals. Positive values mean slower builds.",
             color=slate, fontsize=10)
    fig.savefig(root / "library.png", dpi=170)


if __name__ == "__main__":
    chart()
