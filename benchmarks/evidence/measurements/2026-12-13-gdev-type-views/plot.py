"""Reproduce the two Gdev charts and the paired confidence intervals."""
import json
from pathlib import Path
import sys

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-13-gdev-images")
from chart import report


ROOT = Path(__file__).parent
INK, MUTED, GREEN, TEAL = "#102f45", "#496576", "#047568", "#06586a"
plt.rcParams.update({"svg.hashsalt": "squid-012", "font.family": "DejaVu Sans"})


def read():
    rows = [json.loads(line) for line in (ROOT / "results.jsonl").read_text().splitlines()]
    assert rows[0]["inputs"] == rows[-1]["inputs"] and rows[-2]["serial_wasm"]
    pairs, profiles = {}, {}
    for row in rows:
        if "pair" in row:
            pairs.setdefault(row["pair"], {})[row["tag"]] = row
        elif "sample" in row:
            profiles.setdefault(row["tag"], []).append(row)
    for old, new in (("old", "new"), ("base", "new"), ("base_lib", "new_lib"),
                     ("new", "new_lib")):
        for field in ("instructions", "cpu_ms", "ms"):
            report(pairs, old, field, new)
    for tag, samples in profiles.items():
        print(tag, {key: np.median([s[key] for s in samples]).item()
                    for key in ("requests", "added", "visited", "types", "reply_bytes")})
    return pairs, profiles


def panel(title, subtitle):
    fig = plt.figure(figsize=(11, 4.1), facecolor="#f6faf9")
    fig.text(.04, .84, title, size=20, weight="bold", color=INK)
    fig.text(.04, .745, subtitle, size=11, color=MUTED)
    return fig


def bars(fig, left, width, title, rows, labels=True):
    ax = fig.add_axes([left, .19, width, .41])
    ax.set_title(title, fontsize=12, weight="bold", color=INK, loc="left", pad=10)
    ax.set_xlim(0, 1)
    ax.set_ylim(len(rows) - .5, -.5)
    offset = .29 if labels else 0
    length = .74 - offset
    scale = max(value for _, value, _, _ in rows)
    for y, (label, value, text, color) in enumerate(rows):
        if labels:
            ax.text(0, y, label, size=10.5, va="center", color=color, weight="bold")
        ax.barh(y, length, left=offset, height=.54, color="#e2eceb")
        ax.barh(y, length * value / scale, left=offset, height=.54, color=color)
        ax.text(.99, y, text, size=11, va="center", ha="right", color=INK)
    ax.axis("off")


def save(fig, name, note):
    fig.text(.04, .07, note, size=10, color=MUTED)
    path = ROOT / name
    fig.savefig(path, metadata={"Date": None})
    path.write_text("".join(line.rstrip() + "\n" for line in path.read_text().splitlines()))
    plt.close(fig)


def draw(pairs, profiles):
    fig = panel("Compiling Gdev to WebAssembly",
                f"341 modules   /   8 workers   /   {len(pairs)} fresh processes per build mode   /   lower is better")
    for x, width, field, title, unit, suffix in [
        (.04, .36, "ms", "Time to Wasm", 1000, " s"),
        (.44, .24, "cpu_ms", "Total CPU time", 1000, " s"),
        (.72, .24, "instructions", "User instructions", 1e9, "B"),
    ]:
        rows = []
        for tag, label, color in [("old", "0.11.1", MUTED), ("new", "0.12.1", TEAL),
                                  ("new_lib", "0.12.1 + lib", GREEN)]:
            v = np.median([p[tag][field] for p in pairs.values()]) / unit
            rows.append((label, v, f"{v:.2f}{suffix}", color))
        bars(fig, x, width, title, rows, labels=field == "ms")
    save(fig, "overview.svg", "Medians on a shared Ryzen 7 7800X3D. Only the last row reuses 115 modules from std and Ink. Preparation excluded.")

    fig = panel("Reading verified declarations on demand",
                "Gdev   /   226 freshly checked modules   /   115 verified library modules   /   lower is better")
    for x, field, title in [(.04, "requests", "Import requests"),
                            (.53, "added", "Type nodes created by imports")]:
        rows = []
        for tag, label, color in [("base_lib", "Before", MUTED), ("new_lib", "On demand", GREEN)]:
            v = np.median([s[field] for s in profiles[tag]])
            rows.append((label, v, f"{v:,.0f}", color))
        bars(fig, x, .43, title, rows)
    save(fig, "imports.svg", "Median checker counts for 78d9f183 and the Squid 0.12.1 candidate. Both use a prepared library and eight workers.")


if __name__ == "__main__":
    draw(*read())
