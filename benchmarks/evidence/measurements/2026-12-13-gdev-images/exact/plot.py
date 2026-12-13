"""Compare verified image formats, portable bundles and source on the same inputs."""
import json
from pathlib import Path
import sys

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

root = Path(__file__).parent.resolve()
sys.path.insert(0, str(root.parent))
from chart import report


def read(name):
    data = [json.loads(row) for row in (root / f"{name}.jsonl").read_text().splitlines()]
    assert data[0]["inputs"] == data[-1]["inputs"]
    pairs = {}
    print(name)
    for row in data:
        if "pair" in row:
            assert row["cached"] + row["fresh"] == 341
            pairs.setdefault(row["pair"], {})[row["tag"]] = row
        elif "image" not in row:
            print(row)
    profile = pairs.pop(-1)
    assert len(pairs) == 20
    print("bodies", profile["source"]["elaborated"], profile["mapped"]["elaborated"])
    for baseline in ("previous", "digest", "portable", "source"):
        for field in ("open_ms", "ms", "cpu_ms", "instructions", "open_instructions"):
            report(pairs, baseline, field)
    for hit in (False, True):
        sample = [row for row in data if row.get("image") == hit]
        assert len(sample) == 5
        print("image", hit, {field: np.median([row[field] for row in sample]).item() / 1000
                             for field in ("decode_us", "validation_us", "source_us")})
    return list(pairs.values())


def draw():
    navy, sea, amber, slate = "#102f45", "#037464", "#bf6517", "#496576"
    fig = plt.figure(figsize=(13.3, 7.6))
    fig.text(.05, .91, "Cold Gdev builds with verified library images", size=18, weight="bold", color=navy)
    fig.text(.05, .85, "341 modules    /    8 workers    /    20 sets per comparison    /    fresh process, no saved Wasm",
             size=11, color=slate)
    tags = ["previous", "portable", "digest", "mapped", "source"]
    labels = ["Previous bundle", "Current bundle", "Image + digest", "Image + byte check", "Source"]
    rows = [read("ink"), read("std")]
    busy = [read("ink-concurrent"), read("std-concurrent")]
    columns = [("open_ms", "Open project", rows), ("ms", "Total time to Wasm", rows),
               ("ms", "Total during tests", busy)]
    for col, (metric, title, runs) in enumerate(columns):
        x = .213 + col * .265
        fig.text(x, .77, title, size=12, weight="bold", color=navy)
        values = np.array([[np.median([p[t][metric] for p in pairs]) for t in tags] for pairs in runs])
        scale = max(values.max(), max(np.median([p[t]["ms"] for p in batch])
                                      for batch in rows + busy for t in tags)) if metric == "ms" else values.max()
        for i, group in enumerate(values):
            y = .477 - i * .333
            ax = fig.add_axes([x, y, .177, .265])
            if not col:
                fig.text(.05, y + .269, ["STD + INK", "STD"][i], fontsize=10, color=slate, weight="bold")
            for j, (label, val) in enumerate(zip(labels, group)):
                color = sea if tags[j] == "mapped" else amber if tags[j] == "source" else slate
                pos = 4 - j
                ax.barh(pos, val, height=.56, color=color)
                ax.text(val + values.max() * .028, pos, f"{val:,.1f}" if val < 100 else f"{val:,.0f}",
                        va="center", color=color, weight="bold", fontsize=10)
                if not col:
                    fig.text(.05, y + .265 * (pos + .5)/5, label, size=10.5, color=navy, va="center")
            ax.set_xlim(0, scale)
            ax.set_ylim(-.5, 4.5)
            ax.axis("off")
    fig.text(.05, .063, "Median milliseconds. Total time includes opening the project. The rightmost column was measured during the Rust tests.",
             size=10.5, color=slate)
    fig.savefig(root / "exact.png", dpi=150)


if __name__ == "__main__":
    draw()
