"""Reproduce the Squid 0.13.0 Gdev charts and paired bootstrap confidence intervals."""
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np


ROOT = Path(__file__).parent
INK, MUTED, GREEN, TEAL, LIGHT = "#102f45", "#496576", "#047568", "#06586a", "#5d9aa0"
TRACK, BG, RULE = "#e2eceb", "#f6faf9", "#c8d8d9"
plt.rcParams.update({"svg.hashsalt": "squid-20261214", "font.family": "DejaVu Sans"})


def report(pairs, old, new, field, seed=20261214):
    before, after = np.array([(row[old][field], row[new][field]) for row in pairs.values()]).T
    reduction = 100.0 * (before - after) / before
    diff = before - after
    rng = np.random.default_rng(seed)
    lo, hi = np.percentile(np.median(rng.choice(reduction, (20000, len(pairs))), axis=1), [2.5, 97.5])
    dlo, dhi = np.percentile(np.median(rng.choice(diff, (20000, len(pairs))), axis=1), [2.5, 97.5])
    mid = np.median(reduction)
    print(
        f"{old:9s} -> {new:9s} {field:12s}: {np.median(before):10.2f} -> {np.median(after):10.2f}"
        f"  {mid:+6.2f}% [{lo:+6.2f}, {hi:+6.2f}]  diff={np.median(diff):+8.2f} [{dlo:+8.2f}, {dhi:+8.2f}]"
        f"  {int(np.sum(reduction > 0))}/{len(pairs)}"
    )
    return mid, lo, hi


def read():
    rows = [json.loads(line) for line in (ROOT / "results.jsonl").read_text().splitlines()]
    assert rows[0]["inputs"] == rows[-1]["inputs"]
    pairs, e2e, serial, profiles, sprof = {}, {}, {}, {}, {}
    for row in rows[1:-1]:
        if "pair" in row:
            pairs.setdefault(row["pair"], {})[row["tag"]] = row
        elif "e2e_pair" in row:
            e2e.setdefault(row["e2e_pair"], {})[row["tag"]] = row
        elif "serial_pair" in row:
            serial.setdefault(row["serial_pair"], {})[row["tag"]] = row
        elif "sample" in row:
            profiles.setdefault(row["tag"], []).append(row)
        elif "serial_profile" in row:
            sprof[row["tag"]] = row

    adj_rows = [json.loads(line) for line in (ROOT / "adjacent.jsonl").read_text().splitlines()]
    assert adj_rows[0]["inputs"] == adj_rows[-1]["inputs"] == rows[0]["inputs"]
    adj = {}
    for row in adj_rows[1:-1]:
        if "pair" in row:
            adj.setdefault(row["pair"], {})[row["tag"]] = row

    print("=== 5-way 20-pair matrix (results.jsonl) ===")
    for old, new in (("v0111", "cand"), ("v0121", "cand"), ("v0121_lib", "cand_lib"), ("cand", "cand_lib")):
        for field in ("ms", "cpu_ms", "instructions", "wasm_bytes"):
            report(pairs, old, new, field)
    print("\n=== Adjacent 24-pair source comparison (adjacent.jsonl) ===")
    for field in ("ms", "cpu_ms", "instructions", "wasm_bytes"):
        report(adj, "v0121", "cand", field)
    print("\n=== End-to-end squidc + wtime-aot (10 pairs) ===")
    for field in ("squid_ms", "aot_ms", "total_ms", "wasm_bytes", "so_bytes"):
        report(e2e, "v0121", "cand", field)
    print("\n=== 1-worker serial (5 pairs) ===")
    for field in ("ms", "cpu_ms", "instructions", "wasm_bytes"):
        report(serial, "v0121", "cand", field)
    return pairs, adj, e2e, serial, profiles, sprof


def panel(title, subtitle, height=4.2):
    fig = plt.figure(figsize=(11.2, height), facecolor=BG)
    fig.text(.04, 1 - .66 / height, title, size=19.5, weight="bold", color=INK)
    fig.text(.04, 1 - 1.05 / height, subtitle, size=10.8, color=MUTED)
    return fig


def bars(fig, left, width, title, rows, labels=True, bottom=.20, height=.42, offset=.30, end=.76):
    ax = fig.add_axes([left, bottom, width, height])
    ax.set_title(title, fontsize=11.5, weight="bold", color=INK, loc="left", pad=10)
    ax.set_xlim(0, 1)
    ax.set_ylim(len(rows) - .5, -.5)
    bar_left = offset if labels else 0.0
    length = end - bar_left
    scale = max(value for _, value, _, _ in rows)
    for y, (label, value, text, color) in enumerate(rows):
        if labels:
            ax.text(0, y, label, size=10.2, va="center", color=color, weight="bold")
        ax.barh(y, length, left=bar_left, height=.52, color=TRACK)
        ax.barh(y, length * value / scale, left=bar_left, height=.52, color=color)
        ax.text(.99, y, text, size=10.5, va="center", ha="right", color=INK)
    ax.axis("off")


def save(fig, name, note):
    fig.text(.04, .065, note, size=9.6, color=MUTED)
    path = ROOT / name
    fig.savefig(path, metadata={"Date": None})
    path.write_text("".join(line.rstrip() + "\n" for line in path.read_text().splitlines()))
    plt.close(fig)


def draw(pairs, adj, e2e, serial, profiles, sprof):
    # Chart 1: overview.svg (latest Squid 0.13.0 only: single stacked bar split into Squid -> Wasm and wtime-aot -> native)
    e2e_sq = np.median([p["cand"]["squid_ms"] for p in e2e.values()])
    e2e_ao = np.median([p["cand"]["aot_ms"] for p in e2e.values()])
    e2e_tot = np.median([p["cand"]["total_ms"] for p in e2e.values()])
    wasm_mb = np.median([p["cand"]["wasm_bytes"] for p in e2e.values()]) / 1e6
    so_mb = np.median([p["cand"]["so_bytes"] for p in e2e.values()]) / 1e6

    fig = plt.figure(figsize=(11.2, 3.45), facecolor=BG)
    fig.text(.04, .82, "Compiling Gdev with Squid 0.13.0", size=19.5, weight="bold", color=INK)
    fig.text(
        .04, .705,
        f"341 modules   /   4.28 MB source   /   8 workers   /   fresh cold build   /   {len(e2e)} runs",
        size=10.8, color=MUTED,
    )

    ax = fig.add_axes([.04, .30, .92, .30])
    scale = 1000.0
    ax.set_xlim(0, scale)
    ax.set_ylim(-0.62, 0.72)

    # Full 1.0 s background track
    ax.barh(0, scale, left=0, height=0.66, color=TRACK, zorder=1)
    # Segment 1: Squid -> WebAssembly
    ax.barh(0, e2e_sq, left=0, height=0.66, color=TEAL, zorder=2)
    # Segment 2: wtime-aot -> native x64
    ax.barh(0, e2e_ao, left=e2e_sq, height=0.66, color=GREEN, zorder=2)
    # Thin white separator between segments
    ax.plot([e2e_sq, e2e_sq], [-0.33, 0.33], color=BG, lw=2.0, zorder=3)

    # Labels inside segments
    ax.text(
        e2e_sq / 2, 0.08, "Squid \u2192 Wasm",
        color="#ffffff", size=11.0, weight="bold", ha="center", va="center", zorder=4,
    )
    ax.text(
        e2e_sq / 2, -0.15, f"{e2e_sq:.0f} ms   ({wasm_mb:.2f} MB)",
        color="#d7eceb", size=9.6, ha="center", va="center", zorder=4,
    )
    ax.text(
        e2e_sq + e2e_ao / 2, 0.08, "wtime-aot \u2192 native x64",
        color="#ffffff", size=11.0, weight="bold", ha="center", va="center", zorder=4,
    )
    ax.text(
        e2e_sq + e2e_ao / 2, -0.15, f"{e2e_ao:.0f} ms   ({so_mb:.2f} MB)",
        color="#d7f0ea", size=9.6, ha="center", va="center", zorder=4,
    )

    # End-of-bar total callout right above the bar end
    bar_end = e2e_sq + e2e_ao
    ax.text(
        bar_end, 0.45, f"Total median: {e2e_tot:.0f} ms",
        color=INK, size=11.2, weight="bold", ha="right", va="bottom",
    )

    # Subtle 1.0 s right boundary line + ticks below
    ax.plot([scale, scale], [-0.42, 0.42], color="#b85c38", lw=1.3, ls="--", zorder=3)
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
        f"Stage medians across {len(e2e)} cold source builds on a shared Ryzen 7 7800X3D (no cache). Standalone Wasm median (24 runs): 491 ms.",
    )

    # Chart 2: pipeline.svg (head-to-head 0.12.1 vs 0.13.0 across modes)
    fig = panel(
        "Squid 0.13.0 vs 0.12.1 on Gdev",
        "341 modules   /   fresh process per build   /   same local toolchain   /   lower is better",
        height=5.5,
    )

    # Top-left: 8-worker Wasm (24 adjacent source pairs + 20 verified-library pairs)
    ax1 = fig.add_axes([.04, .47, .43, .235])
    ax1.set_title("8-worker time to Wasm", fontsize=11.5, weight="bold", color=INK, loc="left", pad=10)
    adj_b = np.median([p["v0121"]["ms"] for p in adj.values()])
    adj_c = np.median([p["cand"]["ms"] for p in adj.values()])
    lib_b = np.median([p["v0121_lib"]["ms"] for p in pairs.values()])
    lib_c = np.median([p["cand_lib"]["ms"] for p in pairs.values()])
    rows1 = [
        (0.0, "0.12.1 source (24p)", adj_b, f"{adj_b:.0f} ms", MUTED),
        (1.0, "0.13.0 source (24p)", adj_c, f"{adj_c:.0f} ms", TEAL),
        (2.3, "0.12.1 + lib (20p)", lib_b, f"{lib_b:.0f} ms", MUTED),
        (3.3, "0.13.0 + lib (20p)", lib_c, f"{lib_c:.0f} ms", GREEN),
    ]
    ax1.set_xlim(0, 1)
    ax1.set_ylim(3.9, -.55)
    scale1 = max(v for _, _, v, _, _ in rows1)
    bar_l, bar_len = .37, .45
    ax1.axhline(1.65, color=RULE, lw=0.8)
    for y, label, val, text, color in rows1:
        ax1.text(0, y, label, size=9.6, va="center", color=color, weight="bold")
        ax1.barh(y, bar_len, left=bar_l, height=.58, color=TRACK)
        ax1.barh(y, bar_len * val / scale1, left=bar_l, height=.58, color=color)
        ax1.text(.99, y, text, size=10.0, va="center", ha="right", color=INK)
    ax1.axis("off")

    # Top-right: End-to-end Wasm + x64 AOT (10 alternating pairs, stacked)
    ax2 = fig.add_axes([.52, .47, .44, .235])
    ax2.set_title("End-to-end: squidc + wtime-aot x64 (10 pairs)", fontsize=11.5, weight="bold", color=INK, loc="left", pad=10)
    e2e_b_sq = np.median([p["v0121"]["squid_ms"] for p in e2e.values()])
    e2e_b_ao = np.median([p["v0121"]["aot_ms"] for p in e2e.values()])
    e2e_b_tot = np.median([p["v0121"]["total_ms"] for p in e2e.values()])
    e2e_c_sq = np.median([p["cand"]["squid_ms"] for p in e2e.values()])
    e2e_c_ao = np.median([p["cand"]["aot_ms"] for p in e2e.values()])
    e2e_c_tot = np.median([p["cand"]["total_ms"] for p in e2e.values()])
    ax2.set_xlim(0, 1)
    ax2.set_ylim(1.95, -.85)
    scale2 = max(e2e_b_tot, e2e_c_tot, 1050.0)
    bl2, len2 = .24, .56
    # 1.0 s reference line with label cleanly above top bar
    x_1s = bl2 + len2 * (1000.0 / scale2)
    ax2.plot([x_1s, x_1s], [-0.42, 1.32], color="#b85c38", lw=1.2, ls="--")
    ax2.text(x_1s, -0.52, "1.0 s", size=8.8, color="#b85c38", ha="center", va="bottom", weight="bold")
    e2e_rows = [
        ("0.12.1", e2e_b_sq, e2e_b_ao, e2e_b_tot, MUTED, "#8ea4b0"),
        ("0.13.0", e2e_c_sq, e2e_c_ao, e2e_c_tot, TEAL, LIGHT),
    ]
    for y, (label, sq, ao, tot, c1, c2) in enumerate(e2e_rows):
        ax2.text(0, y, label, size=10.0, va="center", color=c1, weight="bold")
        ax2.barh(y, len2, left=bl2, height=.48, color=TRACK)
        w1 = len2 * (sq / (sq + ao)) * (tot / scale2)
        w2 = len2 * (ao / (sq + ao)) * (tot / scale2)
        ax2.barh(y, w1, left=bl2, height=.48, color=c1)
        ax2.barh(y, w2, left=bl2 + w1, height=.48, color=c2)
        ax2.text(.99, y, f"{tot:.0f} ms", size=10.2, va="center", ha="right", color=INK, weight="bold")
    ax2.text(
        bl2, 1.65,
        f"Dark: squidc ({e2e_c_sq:.0f} ms)   /   Light: wtime-aot ({e2e_c_ao:.0f} ms)",
        size=8.6, color=MUTED, va="center",
    )
    ax2.axis("off")

    # Bottom-left: 1-worker serial build (5 pairs) & import requests
    ax3 = fig.add_axes([.04, .14, .43, .235])
    ax3.set_title("1-worker cold build (5 pairs) & import requests", fontsize=11.5, weight="bold", color=INK, loc="left", pad=10)
    s_b = np.median([p["v0121"]["ms"] for p in serial.values()])
    s_c = np.median([p["cand"]["ms"] for p in serial.values()])
    req_b = sprof["v0121"]["requests"]
    req_c = sprof["cand"]["requests"]
    ax3.set_xlim(0, 1)
    ax3.set_ylim(3.9, -.55)
    ax3.axhline(1.65, color=RULE, lw=0.8)
    rows3 = [
        (0.0, "0.12.1 time", s_b, s_b, f"{s_b/1000:.2f} s", MUTED),
        (1.0, "0.13.0 time", s_c, s_b, f"{s_c/1000:.2f} s", TEAL),
        (2.3, "0.12.1 imports", req_b, req_b, f"{req_b:,.0f}", MUTED),
        (3.3, "0.13.0 imports", req_c, req_b, f"{req_c:,.0f}", GREEN),
    ]
    for y, label, val, sc, text, color in rows3:
        ax3.text(0, y, label, size=9.6, va="center", color=color, weight="bold")
        ax3.barh(y, bar_len, left=bar_l, height=.58, color=TRACK)
        ax3.barh(y, max(bar_len * val / sc, .012), left=bar_l, height=.58, color=color)
        ax3.text(.99, y, text, size=10.0, va="center", ha="right", color=INK)
    ax3.axis("off")

    # Bottom-right: Wasm size & user instructions (24 adjacent pairs)
    ax4 = fig.add_axes([.52, .14, .44, .235])
    ax4.set_title("User instructions & output Wasm size (24 pairs)", fontsize=11.5, weight="bold", color=INK, loc="left", pad=10)
    i8_b = np.median([p["v0121"]["instructions"] for p in adj.values()]) / 1e9
    i8_c = np.median([p["cand"]["instructions"] for p in adj.values()]) / 1e9
    w_b = np.median([p["v0121"]["wasm_bytes"] for p in adj.values()]) / 1e6
    w_c = np.median([p["cand"]["wasm_bytes"] for p in adj.values()]) / 1e6
    ax4.set_xlim(0, 1)
    ax4.set_ylim(3.9, -.55)
    ax4.axhline(1.65, color=RULE, lw=0.8)
    bl4, len4 = .35, .45
    rows4 = [
        (0.0, "0.12.1 insns (8w)", i8_b, i8_b, f"{i8_b:.2f}B", MUTED),
        (1.0, "0.13.0 insns (8w)", i8_c, i8_b, f"{i8_c:.2f}B", TEAL),
        (2.3, "0.12.1 Wasm", w_b, w_b, f"{w_b:.2f} MB", MUTED),
        (3.3, "0.13.0 Wasm", w_c, w_b, f"{w_c:.2f} MB", GREEN),
    ]
    for y, label, val, sc, text, color in rows4:
        ax4.text(0, y, label, size=9.6, va="center", color=color, weight="bold")
        ax4.barh(y, len4, left=bl4, height=.58, color=TRACK)
        ax4.barh(y, len4 * val / sc, left=bl4, height=.58, color=color)
        ax4.text(.99, y, text, size=10.0, va="center", ha="right", color=INK)
    ax4.axis("off")

    save(
        fig,
        "pipeline.svg",
        "Medians on a shared Ryzen 7 7800X3D. Adjacent 24-pair run saved 4.0% wall, 3.8% CPU and 8.4% insns; 15/16 Suite 1 Wasm sizes unchanged.",
    )


if __name__ == "__main__":
    draw(*read())
