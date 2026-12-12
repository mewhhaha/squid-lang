#!/usr/bin/env python3
"""Generate the README, Gdev, parallel and idiomatic Wasm release charts."""

from __future__ import annotations

import html
import json
import math
import random
import statistics
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

RELEASE = "0.11.1"
EVIDENCE = ROOT / "benchmarks/evidence/measurements/2026-12-12-squid-0.11"
SUITE1_JSON = EVIDENCE / "suite1/results.json"
PAR_MACRO_JSON = EVIDENCE / "parallel/results.json"
IDIOMATIC_JSON = EVIDENCE / "idiomatic/results.json"

FONT = "'DejaVu Sans', system-ui, -apple-system, 'Segoe UI', Helvetica, Arial, sans-serif"

BG_CANVAS = "#fafaf8"
BG_CARD = "#ffffff"
BORDER = "#e2e8f0"
TEXT_MAIN = "#0f172a"
TEXT_SUB = "#475569"
TEXT_MUTED = "#64748b"
GRID = "#f1f5f9"

C_SQUID = "#0f766e"
C_SQUID_PEAK = "#14b8a6"
C_RUST = "#c2592b"
C_CPP = "#334155"

PILL_WIN_BG = "#dcfce7"
PILL_WIN_FG = "#166534"


def esc(s: str) -> str:
    return html.escape(s, quote=True)


def geomean(vals: list[float]) -> float:
    return statistics.geometric_mean(vals)


def text(
    x: float,
    y: float,
    s: str,
    size: float = 12.0,
    weight: str = "400",
    fill: str = TEXT_MAIN,
    anchor: str = "start",
) -> str:
    return (
        f'  <text x="{x:.1f}" y="{y:.1f}" font-family="{FONT}" '
        f'font-size="{size}" font-weight="{weight}" fill="{fill}" text-anchor="{anchor}">{esc(s)}</text>'
    )


def pill(x: float, y: float, label: str, bg: str, fg: str, anchor: str = "start") -> str:
    pad_x = 8.0
    w = len(label) * 6.0 + pad_x * 2
    h = 20.0
    rx = x if anchor == "start" else x - w
    return (
        f'  <rect x="{rx:.1f}" y="{y - 14:.1f}" width="{w:.1f}" height="{h:.1f}" rx="10" fill="{bg}"/>\n'
        f'  <text x="{rx + w / 2:.1f}" y="{y:.1f}" font-family="{FONT}" font-size="10.0" font-weight="600" '
        f'fill="{fg}" text-anchor="middle">{esc(label)}</text>'
    )


def fmt_ms(v: float) -> str:
    if v >= 100:
        return f"{v:.1f} ms"
    if v >= 10:
        return f"{v:.2f} ms"
    return f"{v:.2f} ms"


def load_suite1_ratios() -> dict:
    d = json.loads(SUITE1_JSON.read_text(encoding="utf-8"))
    if len(d["benchmarks"]) != 16 or d["meta"]["runtime_statistic"] != "median":
        raise ValueError("Expected 16 median Suite 1 results")
    r_goose, r_cpp, m_cpp, c_sq, c_cpp, c_rust = [], [], [], [], [], []
    for b in d["benchmarks"].values():
        rows = b["sizes"]["medium"]["rows"]
        if not all(row["ok"] and len(row["all_ms"]) == d["meta"]["reps"] for row in rows.values()):
            raise ValueError("Suite 1 output mismatch")
        sq = next(v for v in rows.values() if v["kind"] == "squid")
        gs = min((v for v in rows.values() if v["kind"] == "goose"), key=lambda v: v["ms"])
        cp = next(v for v in rows.values() if v["kind"] == "cpp" and v.get("tier") == "expert")
        r_goose.append(sq["ms"] / gs["ms"])
        r_cpp.append(sq["ms"] / cp["ms"])
        m_cpp.append(sq["peak_mb"] / cp["peak_mb"])
        c_sq.append(sq["compile_ms"])
        c_cpp.append(cp["compile_ms"])
        # Use the same expert Rust row as the Suite 1 overview.
        c_rust.append([v["compile_ms"] for v in rows.values() if v["kind"] == "rust"][-1])
    return {
        "hashes": d["meta"]["binary_sha256"],
        "vs_goose": geomean(r_goose),
        "vs_cpp": geomean(r_cpp),
        "rss_vs_cpp": geomean(m_cpp),
        "compile_squid_ms": geomean(c_sq),
        "compile_cpp_ms": geomean(c_cpp),
        "compile_rust_ms": geomean(c_rust),
        "compile_vs_cpp": geomean(c_sq) / geomean(c_cpp),
    }


def load_idiomatic_summary() -> dict:
    d = json.loads(IDIOMATIC_JSON.read_text(encoding="utf-8"))
    if not d["complete"] or d["verify_only"] or len(d["witnesses"]) != 18:
        raise ValueError("Expected all 18 verified Wasm workloads")
    rt_by_name: dict[str, dict[str, float]] = {}
    for entry in d["runtime"]:
        med_us = statistics.median(entry["samples_ms"]) * 1000.0
        rt_by_name.setdefault(entry["name"], {})[entry["language"]] = med_us

    cmp_ms: dict[str, dict[str, list[float]]] = {}
    wasm_bytes: dict[str, dict[str, int]] = {}
    for entry in d["compilation"]:
        cmp_ms.setdefault(entry["name"], {}).setdefault(entry["language"], []).append(entry["wall_ms"])
        wasm_bytes.setdefault(entry["name"], {})[entry["language"]] = entry["wasm_bytes"]

    rows = []
    for name in d["selected_workloads"]:
        sq_us = rt_by_name[name]["squid"]
        ru_us = rt_by_name[name]["rust"]
        sq_cmp = statistics.median(cmp_ms[name]["squid"])
        ru_cmp = statistics.median(cmp_ms[name]["rust"])
        rows.append(
            {
                "name": name,
                "squid_us": sq_us,
                "rust_us": ru_us,
                "ratio": sq_us / ru_us,
                "squid_cmp_ms": sq_cmp,
                "rust_cmp_ms": ru_cmp,
                "squid_kib": wasm_bytes[name]["squid"] / 1024.0,
                "rust_kib": wasm_bytes[name]["rust"] / 1024.0,
            }
        )
    return {
        "pins": d["pins"],
        "rows": rows,
        "wins": sum(r["ratio"] < 1 for r in rows),
        "rounds": d["rounds"],
        "samples": d["samples"],
        "seeds": len(d["seeds"]),
        "deno": d["versions"]["deno"]["deno"],
        "geomean_ratio": geomean([r["ratio"] for r in rows]),
        "geomean_squid_cmp_ms": geomean([r["squid_cmp_ms"] for r in rows]),
        "geomean_rust_cmp_ms": geomean([r["rust_cmp_ms"] for r in rows]),
        "min_squid_kib": min(r["squid_kib"] for r in rows),
        "max_squid_kib": max(r["squid_kib"] for r in rows),
        "min_rust_kib": min(r["rust_kib"] for r in rows),
        "max_rust_kib": max(r["rust_kib"] for r in rows),
    }


def load_par_macro_summary() -> dict:
    d = json.loads(PAR_MACRO_JSON.read_text(encoding="utf-8"))
    if not d["checksums_match"] or d["mode"] != "benchmark" or len(d["workloads"]) != 4 or d["threads"] != [1, 4, 8]:
        raise ValueError("Expected verified parallel benchmarks at 1, 4 and 8 threads")
    wins = 0
    r_rust_best, r_cpp_best, r_rust_fast, r_cpp_fast = [], [], [], []
    for wd in d["workloads"].values():
        for t in ["1", "4", "8"]:
            f = wd["arms"]["squid_fast"][t]["median_ms"]
            p = wd["arms"]["squid_peak"][t]["median_ms"]
            ru = wd["arms"]["rust"][t]["median_ms"]
            cp = wd["arms"]["cpp"][t]["median_ms"]
            best = min(f, p)
            wins += best < min(ru, cp)
            r_rust_best.append(best / ru)
            r_cpp_best.append(best / cp)
            r_rust_fast.append(f / ru)
            r_cpp_fast.append(f / cp)
    return {
        "raw": d,
        "wins": wins,
        "vs_rust_best": geomean(r_rust_best),
        "vs_cpp_best": geomean(r_cpp_best),
        "vs_rust_fast": geomean(r_rust_fast),
        "vs_cpp_fast": geomean(r_cpp_fast),
        "cold_compile_ms": d["cold_compile_ms"],
    }


def build_readme_overview(s1: dict, idio: dict, par: dict, game: dict) -> str:
    previous, current = game["coldMs"]["medians"]
    bars = [
        (
            "Cold Gdev build",
            f"{game['modules']} modules · {current:,.0f} ms",
            current / previous,
            f"{current / previous:.2f}×",
            f"Squid {game['versions'][0]} ({previous:,.0f} ms)",
        ),
        (
            "Suite 1 runtime",
            "16 medium workloads",
            s1["vs_goose"],
            f"{s1['vs_goose']:.2f}×",
            f"Goose CPU ({s1['vs_cpp']:.2f}× C++)",
        ),
        (
            "Idiomatic Wasm",
            f"{idio['wins']}/18 wins · Deno/V8",
            idio["geomean_ratio"],
            f"{idio['geomean_ratio']:.2f}×",
            "Rust Wasm -O3 runtime",
        ),
        (
            "Multi-core par_spark",
            f"{par['wins']}/12 wins · best Squid tier",
            par["vs_rust_best"],
            f"{par['vs_rust_best']:.2f}×",
            f"Native Rust -O3 ({par['vs_cpp_best']:.2f}× C++20)",
        ),
        (
            "Peak memory",
            "16 medium workloads",
            s1["rss_vs_cpp"],
            f"{s1['rss_vs_cpp']:.2f}×",
            "expert C++ peak RSS",
        ),
        (
            "Cold native build",
            f"{s1['compile_squid_ms']:.0f} ms · Suite 1 CPU time",
            s1["compile_vs_cpp"],
            f"{s1['compile_vs_cpp']:.2f}×",
            "expert C++ build CPU time",
        ),
    ]

    w = 960
    row_step = 56
    top_y = 131
    h = top_y + (len(bars) - 1) * row_step + 45
    grid_bottom = h - 24
    x0 = 264.0
    scale_w = 400.0  # 0% = 264, 50% = 464, 100% = 664

    desc = (
        f"Squid {RELEASE} benchmark overview. Gdev cold builds took {current:.0f} ms versus {previous:.0f} ms on Squid {game['versions'][0]}. "
        f"Geometric means on AMD Ryzen 7 7800X3D include "
        f"{s1['vs_goose']:.2f}x Goose and {s1['vs_cpp']:.2f}x expert C++ on 16 Suite 1 workloads, "
        f"{idio['geomean_ratio']:.2f}x Rust Wasm -O3 across 18 idiomatic Wasm workloads, "
        f"{par['vs_rust_best']:.2f}x native Rust -O3 and {par['vs_cpp_best']:.2f}x C++20 -O3 across 12 multi-core par_spark cases, "
        f"{s1['rss_vs_cpp']:.2f}x expert C++ peak RSS, and {s1['compile_squid_ms']:.0f} ms Suite 1 cold native build."
    )

    els = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}" role="img" aria-labelledby="title desc">',
        f"  <title id=\"title\">Squid {RELEASE} benchmark results</title>",
        f"  <desc id=\"desc\">{esc(desc)}</desc>",
        "  <style>",
        "    text { font-family: system-ui, sans-serif; fill: #192924; }",
        "    .heading { font-size: 25px; font-weight: 700; }",
        "    .label { font-size: 17px; font-weight: 650; }",
        "    .detail, .tick { font-size: 13.5px; fill: #435b52; }",
        "    .tick { text-anchor: middle; }",
        "    .value { font-size: 20px; font-weight: 700; }",
        "    .bar { fill: #e35424; }",
        "  </style>",
        f'  <rect width="{w}" height="{h}" rx="14" fill="#f4f8f5"/>',
        f'  <text x="24" y="39" class="heading">Squid {RELEASE} benchmark results</text>',
        '  <text x="24" y="65" class="detail">Median elapsed time for Gdev · Geometric means for the suites · Lower is better</text>',
        f'  <path d="M264 106V{grid_bottom} M464 106V{grid_bottom}" stroke="#c4d2cb"/>',
        f'  <path d="M664 106V{grid_bottom}" stroke="#426958" stroke-width="2" stroke-dasharray="4 4"/>',
        '  <g class="tick">',
        '    <text x="264" y="98">0%</text>',
        '    <text x="464" y="98">50%</text>',
        '    <text x="664" y="98">100% baseline</text>',
        "  </g>",
    ]

    for i, (label, sub, ratio, val_str, detail) in enumerate(bars):
        y = top_y + i * row_step
        bw = max(6.0, ratio * scale_w)
        els.extend(
            [
                f'  <g transform="translate(0 {y})">',
                f'    <text x="24" class="label">{esc(label)}</text>',
                f'    <text x="24" y="20" class="detail">{esc(sub)}</text>',
                f'    <rect x="{x0:.0f}" y="-7" width="{bw:.2f}" height="16" rx="3" class="bar"/>',
                f'    <text x="692" class="value">{esc(val_str)}</text>',
                f'    <text x="692" y="20" class="detail">{esc(detail)}</text>',
                "  </g>",
            ]
        )

    els.append("</svg>\n")
    return "\n".join(els)


def build_par_macro_svg(par: dict) -> str:
    d = par["raw"]
    cpu_label = "AMD Ryzen 7 7800X3D (8C / 16T, Linux x86_64)"
    w, h = 960, 760
    els = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}" role="img" aria-label="Squid {RELEASE} multi-core par_spark and par_reduce vs Native Rust and C++20">',
        f"  <title>Squid {RELEASE} Multi-Core par_spark &amp; par_reduce vs Native Rust -O3 &amp; C++20 -O3</title>",
        f'  <rect x="0.5" y="0.5" width="{w - 1}" height="{h - 1}" rx="12" fill="{BG_CANVAS}" stroke="{BORDER}"/>',
        text(28, 36, f"Squid {RELEASE} Multi-Core par_spark / par_reduce vs Native Rust & C++20", size=19, weight="700"),
        text(
            28,
            56,
            f"{par['wins']}/12 wins with the best Squid tier · all 48 checksums matched · median of {d['rounds']} rounds · {cpu_label}",
            size=11.3,
            fill=TEXT_SUB,
        ),
    ]

    # Legend
    lx = 28.0
    ly = 82.0
    for col, lbl in [
        (C_SQUID, "Squid --opt=fast (x64)"),
        (C_SQUID_PEAK, "Squid --opt=peak (C -O3)"),
        (C_RUST, "Native Rust (-O3 -C target-cpu=native)"),
        (C_CPP, "Native C++20 (-O3 -march=native)"),
    ]:
        els.append(f'  <rect x="{lx:.1f}" y="{ly - 9.5:.1f}" width="12" height="12" rx="3" fill="{col}"/>')
        els.append(text(lx + 17, ly + 0.5, lbl, size=10.6, weight="500", fill=TEXT_SUB))
        lx += 17 + len(lbl) * 6.0 + 18

    workloads = [
        ("mandelbrot_par", "mandelbrot_par", "2048×2048 escape-time (2× F64x2 + 2D par_spark)"),
        ("ecs_tick_par", "ecs_tick_par", "500k entities × 8 ticks (par_spark %[...] SoA SIMD)"),
        ("thumbnail_par", "thumbnail_par", "2048×2048 RGB8 resize (64B i8x16 + 3D par_spark)"),
        ("ripgrep_par", "ripgrep_par", "33 MiB &[U8] log scan (32B AVX2 literal fast-skip)"),
    ]

    card_w, card_h = 442, 268
    gap_x, gap_y = 20, 16
    start_x, start_y = 28, 102

    for idx, (wkey, title, desc) in enumerate(workloads):
        col = idx % 2
        row = idx // 2
        cx = start_x + col * (card_w + gap_x)
        cy = start_y + row * (card_h + gap_y)
        wd = d["workloads"][wkey]["arms"]

        els.append(f'  <rect x="{cx}" y="{cy}" width="{card_w}" height="{card_h}" rx="8" fill="{BG_CARD}" stroke="{BORDER}"/>')
        els.append(text(cx + 14, cy + 22, title, size=13.2, weight="700"))
        els.append(text(cx + 14, cy + 37, desc, size=9.8, fill=TEXT_MUTED))

        f8 = wd["squid_fast"]["8"]["median_ms"]
        p8 = wd["squid_peak"]["8"]["median_ms"]
        ru8 = wd["rust"]["8"]["median_ms"]
        cp8 = wd["cpp"]["8"]["median_ms"]
        best8 = min(f8, p8)
        els.append(
            pill(
                cx + card_w - 10,
                cy + 21,
                f"8 threads · {best8 / ru8:.2f}× Rust time · {best8 / cp8:.2f}× C++ time",
                PILL_WIN_BG,
                PILL_WIN_FG,
                anchor="end",
            )
        )

        vmax = max(
            wd[arm][t]["median_ms"]
            for arm in ("squid_fast", "squid_peak", "rust", "cpp")
            for t in ("1", "4", "8")
        )
        bx = cx + 82
        bmax_w = 278.0
        for gi, t in enumerate(["1", "4", "8"]):
            gy = cy + 50 + gi * 70
            els.append(text(cx + 14, gy + 30, f"{t} thread" if t == "1" else f"{t} threads", size=10.5, weight="700", fill=TEXT_SUB))
            for ai, (arm, col_hex) in enumerate(
                [
                    ("squid_fast", C_SQUID),
                    ("squid_peak", C_SQUID_PEAK),
                    ("rust", C_RUST),
                    ("cpp", C_CPP),
                ]
            ):
                val = wd[arm][t]["median_ms"]
                by = gy + ai * 15.0
                bw = (val / vmax) * bmax_w
                els.append(f'  <rect x="{bx:.1f}" y="{by:.1f}" width="{bmax_w:.1f}" height="11.5" rx="2.5" fill="{GRID}"/>')
                els.append(f'  <rect x="{bx:.1f}" y="{by:.1f}" width="{bw:.1f}" height="11.5" rx="2.5" fill="{col_hex}"/>')
                is_sq = arm.startswith("squid")
                els.append(
                    text(
                        bx + bw + 5,
                        by + 9.2,
                        fmt_ms(val),
                        size=9.2,
                        weight="700" if is_sq else "500",
                        fill=C_SQUID if is_sq else TEXT_SUB,
                    )
                )

    # Bottom compile-time strip
    by = start_y + 2 * card_h + gap_y + 12
    bh = 62
    cmp_d = d["cold_compile_ms"]
    els.append(f'  <rect x="28" y="{by}" width="904" height="{bh}" rx="8" fill="{BG_CARD}" stroke="{BORDER}"/>')
    els.append(text(42, by + 20, "Cold build of all four kernels · wall time, one sample", size=11.8, weight="700"))
    els.append(
        pill(
            918,
            by + 20,
            f"Squid fast · {cmp_d['rust'] / cmp_d['squid_fast']:.1f}× faster than Rust · {cmp_d['cpp'] / cmp_d['squid_fast']:.1f}× faster than C++20",
            PILL_WIN_BG,
            PILL_WIN_FG,
            anchor="end",
        )
    )
    items = [
        ("Squid fast", cmp_d["squid_fast"], C_SQUID),
        ("Squid peak", cmp_d["squid_peak"], C_SQUID_PEAK),
        ("C++20 -O3", cmp_d["cpp"], C_CPP),
        ("Rust -O3", cmp_d["rust"], C_RUST),
    ]
    cmax = max(v for _, v, _ in items)
    col_step = 222.0
    for i, (lbl, val, col_hex) in enumerate(items):
        ix = 42.0 + i * col_step
        els.append(text(ix, by + 44, lbl, size=10.2, weight="700" if i == 0 else "500", fill=C_SQUID if i == 0 else TEXT_MAIN))
        bar_x = ix + 70
        bar_max = 86.0
        bw = (val / cmax) * bar_max
        els.append(f'  <rect x="{bar_x:.1f}" y="{by + 33:.1f}" width="{bar_max:.1f}" height="13" rx="3" fill="{GRID}"/>')
        els.append(f'  <rect x="{bar_x:.1f}" y="{by + 33:.1f}" width="{bw:.1f}" height="13" rx="3" fill="{col_hex}"/>')
        els.append(text(bar_x + bar_max + 6, by + 43.5, f"{val:.0f} ms", size=10.0, weight="700" if i == 0 else "600", fill=C_SQUID if i == 0 else TEXT_MAIN))

    els.append(
        text(
            28,
            h - 11,
            f"Best Squid tier per case · geometric mean runtime across 12 cases · {par['vs_rust_best']:.2f}× Rust and {par['vs_cpp_best']:.2f}× C++20 · lower is better",
            size=10.0,
            fill=TEXT_MUTED,
        )
    )
    els.append("</svg>\n")
    return "\n".join(els)


def build_idiomatic_svg(idio: dict) -> str:
    rows = sorted(idio["rows"], key=lambda r: r["ratio"])
    w, h = 960, 560
    gm_ratio = idio["geomean_ratio"]

    els = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}" role="img" aria-label="Squid {RELEASE} and Rust Wasm -O3 on 18 workloads">',
        f"  <title>Squid {RELEASE} vs Rust on 18 Wasm workloads</title>",
        f'  <rect x="0.5" y="0.5" width="{w - 1}" height="{h - 1}" rx="12" fill="{BG_CANVAS}" stroke="{BORDER}"/>',
        text(28, 36, f"Idiomatic Wasm · Squid {RELEASE} vs Rust -O3", size=19.5, weight="700"),
        text(
            28,
            56,
            f"Deno {idio['deno']} / V8 · {idio['rounds']} fresh builds · {idio['samples']} interleaved runtime samples · all {18 * idio['seeds']} outputs matched",
            size=11.4,
            fill=TEXT_SUB,
        ),
        pill(
            932,
            35,
            f"Geometric mean {gm_ratio:.2f}× · {idio['wins']}/18 wins",
            PILL_WIN_BG,
            PILL_WIN_FG,
            anchor="end",
        ),
    ]

    # Left card: all 18 runtime ratios (Squid / Rust Wasm -O3)
    lx, ly, lw, lh = 28, 74, 624, 452
    els.append(f'  <rect x="{lx}" y="{ly}" width="{lw}" height="{lh}" rx="8" fill="{BG_CARD}" stroke="{BORDER}"/>')
    els.append(text(lx + 14, ly + 22, "Runtime ratio vs Rust Wasm -O3 (1.00× = Rust Wasm -O3, lower is faster)", size=11.8, weight="700"))

    track_x = lx + 142
    track_w = 393.0 / max(1.0, max(r["ratio"] for r in rows))
    for tick_v, tick_lbl in [(0.0, "0"), (0.25, "0.25×"), (0.5, "0.50×"), (0.75, "0.75×"), (1.0, "1.00× Rust")]:
        tx = track_x + tick_v * track_w
        stroke = "#475569" if tick_v == 1.0 else "#e2e8f0"
        sw = "1.5" if tick_v == 1.0 else "1"
        dash = "" if tick_v in (0.0, 1.0) else ' stroke-dasharray="2,2"'
        els.append(f'  <line x1="{tx:.1f}" y1="{ly + 32}" x2="{tx:.1f}" y2="{ly + 424}" stroke="{stroke}" stroke-width="{sw}"{dash}/>')
        els.append(text(tx, ly + 439, tick_lbl, size=9.5, weight="600" if tick_v == 1.0 else "400", fill=TEXT_MUTED, anchor="middle"))

    for i, r in enumerate(rows):
        ry = ly + 36 + i * 21.4
        bw = r["ratio"] * track_w
        color = C_SQUID if r["ratio"] < 1 else C_RUST
        els.append(text(lx + 14, ry + 11.5, r["name"], size=10.3, weight="500", fill=TEXT_MAIN))
        els.append(f'  <rect x="{track_x:.1f}" y="{ry + 1.5:.1f}" width="{bw:.1f}" height="13.5" rx="3" fill="{color}"/>')
        val_lbl = f"{r['ratio']:.2f}×"
        els.append(
            f'  <text x="{track_x + bw + 6:.1f}" y="{ry + 11.5:.1f}" font-family="{FONT}" '
            f'font-size="9.4" font-weight="600" fill="{color}" stroke="{BG_CARD}" stroke-width="3.5" paint-order="stroke">'
            f"{esc(val_lbl)}</text>"
        )

    # Right top card: Geomean compile time
    rx, ry1, rw, rh1 = 668, 74, 264, 218
    els.append(f'  <rect x="{rx}" y="{ry1}" width="{rw}" height="{rh1}" rx="8" fill="{BG_CARD}" stroke="{BORDER}"/>')
    els.append(text(rx + 14, ry1 + 24, "Cold compile time", size=13.0, weight="700"))
    els.append(text(rx + 14, ry1 + 40, "Geomean across 18 modules", size=10.2, fill=TEXT_MUTED))
    sq_c = idio["geomean_squid_cmp_ms"]
    ru_c = idio["geomean_rust_cmp_ms"]
    els.append(pill(rx + rw - 12, ry1 + 23, f"{sq_c / ru_c:.2f}× Rust", PILL_WIN_BG, PILL_WIN_FG, anchor="end"))
    for i, (lbl, val, col) in enumerate([("Squid", sq_c, C_SQUID), ("Rust Wasm", ru_c, C_RUST)]):
        by = ry1 + 74 + i * 56
        bw = (val / max(sq_c, ru_c)) * 145.0
        els.append(text(rx + 14, by + 16, lbl, size=11.0, weight="700" if i == 0 else "500", fill=C_SQUID if i == 0 else TEXT_MAIN))
        els.append(f'  <rect x="{rx + 84:.1f}" y="{by:.1f}" width="145.0" height="22" rx="4" fill="{GRID}"/>')
        els.append(f'  <rect x="{rx + 84:.1f}" y="{by:.1f}" width="{bw:.1f}" height="22" rx="4" fill="{col}"/>')
        els.append(text(rx + 84, by + 37, f"{val:.1f} ms", size=11.0, weight="700" if i == 0 else "600", fill=C_SQUID if i == 0 else TEXT_SUB))

    # Right bottom card: Wasm output size
    ry2, rh2 = 308, 218
    els.append(f'  <rect x="{rx}" y="{ry2}" width="{rw}" height="{rh2}" rx="8" fill="{BG_CARD}" stroke="{BORDER}"/>')
    els.append(text(rx + 14, ry2 + 24, "Wasm output size", size=13.0, weight="700"))
    els.append(text(rx + 14, ry2 + 40, "Uncompressed .wasm modules", size=10.2, fill=TEXT_MUTED))
    avg_sq = sum(r["squid_kib"] for r in rows) / len(rows)
    avg_ru = sum(r["rust_kib"] for r in rows) / len(rows)
    els.append(pill(rx + rw - 12, ry2 + 23, f"{avg_sq / avg_ru:.2%} of Rust", PILL_WIN_BG, PILL_WIN_FG, anchor="end"))
    for i, (lbl, val, rng_lbl, col) in enumerate(
        [
            ("Squid", avg_sq, f"{idio['min_squid_kib']:.1f}–{idio['max_squid_kib']:.1f} KiB", C_SQUID),
            ("Rust Wasm", avg_ru, f"{idio['min_rust_kib'] / 1024:.2f}–{idio['max_rust_kib'] / 1024:.2f} MiB", C_RUST),
        ]
    ):
        by = ry2 + 74 + i * 56
        bw = (val / max(avg_sq, avg_ru)) * 145.0
        els.append(text(rx + 14, by + 16, lbl, size=11.0, weight="700" if i == 0 else "500", fill=C_SQUID if i == 0 else TEXT_MAIN))
        els.append(f'  <rect x="{rx + 84:.1f}" y="{by:.1f}" width="145.0" height="22" rx="4" fill="{GRID}"/>')
        els.append(f'  <rect x="{rx + 84:.1f}" y="{by:.1f}" width="{bw:.1f}" height="22" rx="4" fill="{col}"/>')
        els.append(text(rx + 84, by + 37, rng_lbl, size=11.0, weight="700" if i == 0 else "600", fill=C_SQUID if i == 0 else TEXT_SUB))

    els.append(
        text(
            28,
            h - 12,
            "Teal marks a lower runtime than Rust, orange a higher one. Bars show median elapsed time per call relative to Rust.",
            size=10.0,
            fill=TEXT_MUTED,
        )
    )
    els.append("</svg>\n")
    return "\n".join(els)


def load_gdev() -> dict:
    header, *rows, footer = map(json.loads, (EVIDENCE / "gdev.jsonl").read_text().splitlines())
    previous, current = header["versions"]
    if current != RELEASE or not footer["complete"] or header["inputs"] != footer["inputs"]:
        raise ValueError("Incomplete or mismatched Gdev run")
    for row in rows:
        for label in ("edit", "revert"):
            if row[label] not in footer["controls"][row["version"] + "/" + label]:
                raise ValueError(f"{label} output differs from fresh compiles")
    if len({(r["modules"], r["sourceBytes"]) for r in rows}) != 1:
        raise ValueError("Gdev inputs changed")
    pairs = header["pairs"]
    by_pair = {(r["pair"], r["version"]): r for r in rows}
    if len(rows) != len(by_pair) or len(rows) != 2 * pairs:
        raise ValueError("Gdev comparison is missing pairs")
    result = dict(versions=(previous, current), modules=rows[0]["modules"],
                  pairs=pairs, compiler=header["versions"][current]["compiler"])
    for key in ("coldMs", "editMs", "revertMs"):
        values = [[by_pair[i, v][key] for i in range(pairs)] for v in (previous, current)]
        diffs = [a - b for a, b in zip(*values)]
        rng = random.Random(20261212)
        samples = sorted(statistics.median(rng.choices(diffs, k=pairs)) for _ in range(10_000))
        result[key] = dict(values=values, medians=list(map(statistics.median, values)),
                           wins=sum(d > 0 for d in diffs), saving=statistics.median(diffs),
                           interval=[samples[250], samples[9749]])
    return result


def build_gdev_svg(data: dict) -> str:
    """Compare the two releases separately for each operation and show every sample."""
    els = [
        '<svg xmlns="http://www.w3.org/2000/svg" width="960" height="330" viewBox="0 0 960 330" role="img" aria-labelledby="title desc">',
        '  <title id="title">Gdev compilation on two Squid releases</title>',
        '  <desc id="desc">Each dot is one elapsed time. The vertical strokes mark medians. Each panel starts at zero and has its own scale.</desc>',
        f'  <rect x="0.5" y="0.5" width="959" height="329" rx="12" fill="{BG_CANVAS}" stroke="{BORDER}"/>',
        text(24, 35, f"Gdev · {data['modules']} modules", 22, "700"),
        text(24, 59, f"{data['pairs']} alternating pairs · eight workers · Ryzen 7 7800X3D · Linux x64", 12, fill=TEXT_SUB),
        text(936, 35, "Elapsed milliseconds", 14, "700", TEXT_MAIN, "end"),
        text(936, 57, "Lower is faster", 12, fill=TEXT_SUB, anchor="end"),
    ]
    panels = [
        ("coldMs", "Cold compile", "New process through complete Wasm"),
        ("editMs", "Lighting edit", "First change in the open project"),
        ("revertMs", "Undo edit", "Restore the original lighting preset"),
    ]
    for i, (metric, title, caption) in enumerate(panels):
        panel = data[metric]
        x = 24 + i * 308
        maximum = max(map(max, panel["values"]))
        step = 10 ** math.floor(math.log10(maximum / 2))
        end = math.ceil(maximum / step) * step
        els.extend([
            f'  <rect x="{x}" y="80" width="296" height="204" rx="9" fill="{BG_CARD}" stroke="{BORDER}"/>',
            text(x + 16, 106, title, 15, "700"),
            text(x + 16, 124, caption, 11.1, fill=TEXT_SUB),
        ])
        for j, version in enumerate(data["versions"]):
            color = (C_CPP, C_SQUID)[j]
            y = 172 + 57 * j
            med = panel["medians"][j]
            mx = x + 16 + 264 * med / end
            els.extend([
                text(x + 16, y - 16, f"Squid {version}", 11.8, "600", color),
                text(x + 280, y - 16, f"{med:,.1f} ms", 13, "700", color, "end"),
                f'  <path d="M{x+16} {y}h264" stroke="{BORDER}"/>',
            ])
            for value in panel["values"][j]:
                px = x + 16 + 264 * value / end
                els.append(f'  <circle cx="{px:.2f}" cy="{y}" r="3.1" fill="{color}" opacity="0.52"/>')
            els.append(f'  <path d="M{mx:.2f} {y-8}v16" stroke="{color}" stroke-width="2.5"/>')
        for part, anchor in [(0, "start"), (0.5, "middle"), (1, "end")]:
            els.append(text(x + 16 + 264 * part, 264, f"{end * part:,.0f}", 10.5, fill=TEXT_SUB, anchor=anchor))
    els.append(text(24, 311, "Dots show individual builds. Lines mark medians. Each panel uses a separate scale. Cold compiles exclude compiler cache hits.", 11.5, fill=TEXT_SUB))
    els.append("</svg>\n")
    return "\n".join(els)


def main() -> None:
    s1 = load_suite1_ratios()
    idio = load_idiomatic_summary()
    par = load_par_macro_summary()

    game = load_gdev()
    compiler = game["compiler"]
    artifacts = par["raw"]["artifacts"]
    if (compiler not in s1["hashes"].values() or compiler not in idio["pins"].values()
            or artifacts["squidc"]["sha256"] != compiler
            or artifacts["wtime_aot"]["sha256"] not in s1["hashes"].values()):
        raise ValueError("Release toolchain mismatch across suites")
    outputs = [
        (EVIDENCE / "gdev.svg", build_gdev_svg(game)),
        (ROOT / "benchmarks/readme-overview.svg", build_readme_overview(s1, idio, par, game)),
        (
            EVIDENCE / "parallel/par_macro_overview.svg",
            build_par_macro_svg(par),
        ),
        (
            EVIDENCE / "idiomatic/idiomatic_overview.svg",
            build_idiomatic_svg(idio),
        ),
    ]
    website = {
        "modules": game["modules"],
        "coldMs": round(game["coldMs"]["medians"][1]),
        "editMs": round(game["editMs"]["medians"][1]),
        "vsCpp": round(s1["vs_cpp"], 2),
        "buildCpuMs": {name: round(s1[f"compile_{key}_ms"], 1)
                       for name, key in [("Squid", "squid"), ("Rust", "rust"), ("C++", "cpp")]},
    }
    (ROOT / "website/src/measurements.json").write_text(json.dumps(website, indent=2) + "\n")
    for path, svg in outputs:
        path.write_text(svg, encoding="utf-8")
        print(f"wrote {path} ({len(svg):,} bytes)")


if __name__ == "__main__":
    main()
