"""Reproduce the Squid 0.15.0 Gdev charts and paired bootstrap confidence intervals."""
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np


ROOT = Path(__file__).parent
INK, MUTED, GREEN, TEAL, LIGHT = "#102f45", "#496576", "#047568", "#06586a", "#5d9aa0"
TRACK, BG, RULE = "#e2eceb", "#f6faf9", "#c8d8d9"
plt.rcParams.update({"svg.hashsalt": "squid-20261214-015", "font.family": "DejaVu Sans"})


def report(pairs, old, new, field, seed=20261214):
    before, after = np.array([(row[old][field], row[new][field]) for row in pairs.values()]).T
    reduction = 100.0 * (before - after) / before
    diff = before - after
    rng = np.random.default_rng(seed)
    lo, hi = np.percentile(np.median(rng.choice(reduction, (20000, len(pairs))), axis=1), [2.5, 97.5])
    dlo, dhi = np.percentile(np.median(rng.choice(diff, (20000, len(pairs))), axis=1), [2.5, 97.5])
    mid = np.median(reduction)
    print(
        f"{old:6s} -> {new:6s} {field:14s}: {np.median(before):10.2f} -> {np.median(after):10.2f}"
        f"  {mid:+6.2f}% [{lo:+6.2f}, {hi:+6.2f}]  diff={np.median(diff):+8.2f} [{dlo:+8.2f}, {dhi:+8.2f}]"
        f"  {int(np.sum(reduction > 0))}/{len(pairs)}"
    )
    return mid, lo, hi


def read():
    rows = [json.loads(line) for line in (ROOT / "results.jsonl").read_text().splitlines()]
    assert rows[0]["inputs"] == rows[-1]["inputs"]
    e2e, wasm, scale = {}, {}, {}
    for row in rows[1:-1]:
        kind = row["kind"]
        if kind == "e2e":
            e2e.setdefault(row["pair"], {})[row["tag"]] = row
        elif kind == "wasm":
            wasm.setdefault(row["mode"], {}).setdefault(row["pair"], {})[row["tag"]] = row
        elif kind == "scale":
            scale.setdefault(row["mode"], {}).setdefault(row["pair"], {})[row["tag"]] = row

    print("=== End-to-end auto: squidc + wtime-aot x64 (10 pairs) ===")
    for field in ("squid_ms", "aot_ms", "total_ms", "wasm_bytes", "so_bytes"):
        report(e2e, "v0140", "v0150", field)
    for mode in ("auto", "w12", "w8"):
        print(f"\n=== Standalone Wasm {mode} ({len(wasm[mode])} pairs) ===")
        for field in ("ms", "cpu_ms", "instructions", "wasm_bytes"):
            report(wasm[mode], "v0140", "v0150", field)
    return e2e, wasm, scale


def panel(title, subtitle, height=5.5):
    fig = plt.figure(figsize=(11.2, height), facecolor=BG)
    fig.text(.04, 1 - .66 / height, title, size=19.5, weight="bold", color=INK)
    fig.text(.04, 1 - 1.05 / height, subtitle, size=10.8, color=MUTED)
    return fig


def save(fig, name, note):
    fig.text(.04, .055, note, size=9.4, color=MUTED)
    path = ROOT / name
    fig.savefig(path, metadata={"Date": None})
    path.write_text("".join(line.rstrip() + "\n" for line in path.read_text().splitlines()))
    plt.close(fig)


def draw(e2e, wasm, scale):
    # Chart 1: overview.svg (latest Squid 0.15.0 only: single stacked bar split into Squid -> Wasm and wtime-aot -> native)
    e2e_sq = float(np.median([p["v0150"]["squid_ms"] for p in e2e.values()]))
    e2e_ao = float(np.median([p["v0150"]["aot_ms"] for p in e2e.values()]))
    e2e_tot = float(np.median([p["v0150"]["total_ms"] for p in e2e.values()]))
    wasm_mb = float(np.median([p["v0150"]["wasm_bytes"] for p in e2e.values()])) / 1e6
    so_mb = float(np.median([p["v0150"]["so_bytes"] for p in e2e.values()])) / 1e6
    modules = int(next(iter(e2e.values()))["v0150"]["fresh"])
    source_mb = float(next(iter(e2e.values()))["v0150"]["source_bytes"]) / 1e6
    auto_wasm = float(np.median([p["v0150"]["ms"] for p in wasm["auto"].values()]))
    w12_wasm = float(np.median([p["v0150"]["ms"] for p in wasm["w12"].values()]))

    fig = plt.figure(figsize=(11.2, 3.45), facecolor=BG)
    fig.text(.04, .82, "Compiling Gdev with Squid 0.15.0", size=19.5, weight="bold", color=INK)
    fig.text(
        .04, .705,
        f"{modules} modules   /   {source_mb:.2f} MB source   /   auto workers (12)   /   fresh cold build   /   {len(e2e)} runs",
        size=10.8, color=MUTED,
    )

    ax = fig.add_axes([.04, .30, .92, .30])
    scale_x = 1000.0
    ax.set_xlim(0, scale_x)
    ax.set_ylim(-0.62, 0.72)

    ax.barh(0, scale_x, left=0, height=0.66, color=TRACK, zorder=1)
    ax.barh(0, e2e_sq, left=0, height=0.66, color=TEAL, zorder=2)
    ax.barh(0, e2e_ao, left=e2e_sq, height=0.66, color=GREEN, zorder=2)
    ax.plot([e2e_sq, e2e_sq], [-0.33, 0.33], color=BG, lw=2.0, zorder=3)

    ax.text(
        e2e_sq / 2, 0.08, "Squid \u2192 Wasm",
        color="#ffffff", size=11.0, weight="bold", ha="center", va="center", zorder=4,
    )
    ax.text(
        e2e_sq / 2, -0.15, f"{e2e_sq:.0f} ms   ({wasm_mb:.2f} MB)",
        color="#d7eceb", size=9.6, ha="center", va="center", zorder=4,
    )
    ax.text(
        e2e_sq + e2e_ao / 2, 0.08, "wtime-aot \u2192 native",
        color="#ffffff", size=10.2, weight="bold", ha="center", va="center", zorder=4,
    )
    ax.text(
        e2e_sq + e2e_ao / 2, -0.15, f"{e2e_ao:.0f} ms   ({so_mb:.2f} MB)",
        color="#d7f0ea", size=9.2, ha="center", va="center", zorder=4,
    )

    bar_end = e2e_sq + e2e_ao
    ax.text(
        bar_end, 0.45, f"Total median: {e2e_tot:.0f} ms",
        color=INK, size=11.2, weight="bold", ha="right", va="bottom",
    )

    ax.plot([scale_x, scale_x], [-0.42, 0.42], color="#b85c38", lw=1.3, ls="--", zorder=3)
    for t in (0, 250, 500, 750, 1000):
        lbl = "1,000 ms (1.0 s)" if t == 1000 else f"{t} ms"
        ha = "left" if t == 0 else ("right" if t == 1000 else "center")
        col = "#b85c38" if t == 1000 else MUTED
        wt = "bold" if t == 1000 else "normal"
        ax.text(t, -0.47, lbl, size=9.2, color=col, weight=wt, ha=ha, va="top")

    ax.axis("off")

    save(
        fig,
        "overview.svg",
        f"Stage medians across {len(e2e)} cold builds on a Ryzen 7 7800X3D (no cache). Standalone Wasm median (10 pairs): {auto_wasm:.0f} ms auto / {w12_wasm:.0f} ms (12w).",
    )

    # Chart 2: scaling.svg (head-to-head 0.14.0 vs 0.15.0 + scaling & phases)
    fig = panel(
        "Squid 0.15.0 vs 0.14.0 on Gdev",
        f"{modules} modules   /   {source_mb:.2f} MB source   /   Ryzen 7 7800X3D (8C/16T)   /   lower is better",
        height=5.8,
    )

    # Top-left: Standalone Wasm (10 alternating pairs per worker mode)
    ax1 = fig.add_axes([.04, .49, .43, .24])
    ax1.set_title("Standalone time to Wasm (10 pairs each)", fontsize=11.2, weight="bold", color=INK, loc="left", pad=10)
    a14 = float(np.median([p["v0140"]["ms"] for p in wasm["auto"].values()]))
    a15 = float(np.median([p["v0150"]["ms"] for p in wasm["auto"].values()]))
    w12_14 = float(np.median([p["v0140"]["ms"] for p in wasm["w12"].values()]))
    w12_15 = float(np.median([p["v0150"]["ms"] for p in wasm["w12"].values()]))
    w8_14 = float(np.median([p["v0140"]["ms"] for p in wasm["w8"].values()]))
    w8_15 = float(np.median([p["v0150"]["ms"] for p in wasm["w8"].values()]))
    rows1 = [
        (0.0, "0.14.0 auto", a14, f"{a14:.0f} ms", MUTED),
        (0.9, "0.15.0 auto", a15, f"{a15:.0f} ms", TEAL),
        (2.1, "0.14.0 (12w)", w12_14, f"{w12_14:.0f} ms", MUTED),
        (3.0, "0.15.0 (12w)", w12_15, f"{w12_15:.0f} ms", GREEN),
        (4.2, "0.14.0 (8w)", w8_14, f"{w8_14:.0f} ms", MUTED),
        (5.1, "0.15.0 (8w)", w8_15, f"{w8_15:.0f} ms", TEAL),
    ]
    ax1.set_xlim(0, 1)
    ax1.set_ylim(5.65, -0.55)
    scale1 = max(v for _, _, v, _, _ in rows1)
    bar_l, bar_len = .30, .52
    ax1.axhline(1.5, color=RULE, lw=0.7)
    ax1.axhline(3.6, color=RULE, lw=0.7)
    for y, label, val, text, color in rows1:
        ax1.text(0, y, label, size=9.2, va="center", color=color, weight="bold")
        ax1.barh(y, bar_len, left=bar_l, height=.62, color=TRACK)
        ax1.barh(y, bar_len * val / scale1, left=bar_l, height=.62, color=color)
        ax1.text(.99, y, text, size=9.6, va="center", ha="right", color=INK)
    ax1.axis("off")

    # Top-right: End-to-end Wasm + x64 AOT (10 pairs, stacked)
    ax2 = fig.add_axes([.52, .49, .44, .24])
    ax2.set_title("End-to-end: squidc + wtime-aot x64 (10 pairs)", fontsize=11.2, weight="bold", color=INK, loc="left", pad=10)
    e14_sq = float(np.median([p["v0140"]["squid_ms"] for p in e2e.values()]))
    e14_ao = float(np.median([p["v0140"]["aot_ms"] for p in e2e.values()]))
    e14_tot = float(np.median([p["v0140"]["total_ms"] for p in e2e.values()]))
    ax2.set_xlim(0, 1)
    ax2.set_ylim(2.05, -0.85)
    scale2 = 1000.0
    bl2, len2 = .20, .62
    x_1s = bl2 + len2
    ax2.plot([x_1s, x_1s], [-0.42, 1.32], color="#b85c38", lw=1.2, ls="--")
    ax2.text(x_1s, -0.52, "1.0 s", size=8.8, color="#b85c38", ha="center", va="bottom", weight="bold")
    e2e_rows = [
        ("0.14.0", e14_sq, e14_ao, e14_tot, MUTED, "#8ea4b0"),
        ("0.15.0", e2e_sq, e2e_ao, e2e_tot, TEAL, LIGHT),
    ]
    for y, (label, sq, ao, tot, c1, c2) in enumerate(e2e_rows):
        ax2.text(0, y, label, size=9.8, va="center", color=c1, weight="bold")
        ax2.barh(y, len2, left=bl2, height=.48, color=TRACK)
        w1 = len2 * (sq / (sq + ao)) * (tot / scale2)
        w2 = len2 * (ao / (sq + ao)) * (tot / scale2)
        ax2.barh(y, w1, left=bl2, height=.48, color=c1)
        ax2.barh(y, w2, left=bl2 + w1, height=.48, color=c2)
        ax2.text(.99, y, f"{tot:.0f} ms", size=10.0, va="center", ha="right", color=INK, weight="bold")
    ax2.text(
        bl2, 1.72,
        f"Dark: squidc ({e2e_sq:.0f} ms)   /   Light: wtime-aot ({e2e_ao:.0f} ms)",
        size=8.6, color=MUTED, va="center",
    )
    ax2.axis("off")

    # Bottom-left: Phase breakdown at auto (profiled, 5 pairs)
    ax3 = fig.add_axes([.04, .14, .43, .24])
    ax3.set_title("Phase breakdown at auto (5 pairs)", fontsize=11.2, weight="bold", color=INK, loc="left", pad=10)
    lp14 = float(np.median([p["v0140"]["load_parse_ms"] for p in scale["auto"].values()]))
    lp15 = float(np.median([p["v0150"]["load_parse_ms"] for p in scale["auto"].values()]))
    ck14 = float(np.median([p["v0140"]["check_lower_ms"] for p in scale["auto"].values()]))
    ck15 = float(np.median([p["v0150"]["check_lower_ms"] for p in scale["auto"].values()]))
    bk14 = float(np.median([p["v0140"]["backend_ms"] for p in scale["auto"].values()]))
    bk15 = float(np.median([p["v0150"]["backend_ms"] for p in scale["auto"].values()]))
    rows3 = [
        (0.0, "load+parse 0.14", lp14, f"{lp14:.1f} ms", MUTED),
        (0.9, "load+parse 0.15", lp15, f"{lp15:.1f} ms", GREEN),
        (2.1, "check+low 0.14", ck14, f"{ck14:.0f} ms", MUTED),
        (3.0, "check+low 0.15", ck15, f"{ck15:.0f} ms", TEAL),
        (4.2, "backend 0.14", bk14, f"{bk14:.0f} ms", MUTED),
        (5.1, "backend 0.15", bk15, f"{bk15:.0f} ms", GREEN),
    ]
    ax3.set_xlim(0, 1)
    ax3.set_ylim(5.65, -0.55)
    scale3 = max(ck14, ck15)
    bl3, len3 = .34, .48
    ax3.axhline(1.5, color=RULE, lw=0.7)
    ax3.axhline(3.6, color=RULE, lw=0.7)
    for y, label, val, text, color in rows3:
        ax3.text(0, y, label, size=9.0, va="center", color=color, weight="bold")
        ax3.barh(y, len3, left=bl3, height=.62, color=TRACK)
        ax3.barh(y, len3 * val / scale3, left=bl3, height=.62, color=color)
        ax3.text(.99, y, text, size=9.4, va="center", ha="right", color=INK)
    ax3.axis("off")

    # Bottom-right: Worker scaling curve (w=1, 4, 8, 12, 16)
    ax4 = fig.add_axes([.55, .15, .41, .23])
    ax4.set_facecolor(BG)
    ax4.set_title("Cold Wasm build vs worker count (profiled)", fontsize=11.2, weight="bold", color=INK, loc="left", pad=10)
    ws = [1, 4, 8, 12, 16]
    xs = list(range(len(ws)))
    y14 = [float(np.median([p["v0140"]["ms"] for p in scale[f"w{w}"].values()])) for w in ws]
    y15 = [float(np.median([p["v0150"]["ms"] for p in scale[f"w{w}"].values()])) for w in ws]
    ypg = [float(np.median([p["v0150_pgo"]["ms"] for p in scale[f"w{w}"].values()])) for w in ws]
    ax4.plot(xs, y14, marker="o", lw=2.0, color=MUTED, label="0.14.0")
    ax4.plot(xs, y15, marker="o", lw=2.2, color=TEAL, label="0.15.0")
    ax4.plot(xs, ypg, marker="s", lw=1.8, ls="--", color=GREEN, label="0.15.0 PGO")
    ax4.set_xticks(xs)
    ax4.set_xticklabels([f"{w}w" for w in ws], fontsize=9.0, color=INK)
    ax4.set_ylim(0, max(y14) * 1.12)
    ax4.yaxis.grid(True, color=RULE, lw=0.7)
    ax4.set_axisbelow(True)
    ax4.tick_params(axis="y", labelsize=8.6, colors=MUTED)
    ax4.set_ylabel("ms", fontsize=8.8, color=MUTED)
    for sp in ("top", "right"):
        ax4.spines[sp].set_visible(False)
    for sp in ("left", "bottom"):
        ax4.spines[sp].set_color(RULE)
    ax4.legend(frameon=False, fontsize=8.6, loc="upper right")

    save(
        fig,
        "scaling.svg",
        "Medians on Ryzen 7 7800X3D (no cache). 0.15.0 won 10/10 pairs across auto (−14.1%), 12w (−18.2%), 8w (−12.1%) and e2e (−7.6%).",
    )


if __name__ == "__main__":
    draw(*read())
