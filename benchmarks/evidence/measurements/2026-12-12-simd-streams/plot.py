"""Rebuild the development comparison from the two sets of recorded medians."""
import html
import json
from pathlib import Path
from statistics import median

HERE = Path(__file__).resolve().parent


def results(folder):
    def read(suite):
        return json.loads((folder / suite / "results.json").read_text())

    native, wasm, parallel = map(read, ("suite1", "idiomatic", "parallel"))
    artifacts = parallel["artifacts"]
    hashes = native["meta"]["binary_sha256"].values()
    compiler = artifacts["squidc"]["sha256"]
    assert compiler in hashes and compiler in wasm["pins"].values()
    assert artifacts["wtime_aot"]["sha256"] in hashes
    assert wasm["complete"] and len(wasm["witnesses"]) == 18 and not wasm["verify_only"]
    assert parallel["checksums_match"] and parallel["mode"] == "benchmark"

    cpu, v8, threads = {}, {}, {}
    for name, case in native["benchmarks"].items():
        rows = list(case["sizes"]["medium"]["rows"].values())
        assert all(r["ok"] and len(r["all_ms"]) == 8 for r in rows)
        sq, = (r["ms"] for r in rows if r["kind"] == "squid")
        cpu[name] = sq / min(r["ms"] for r in rows if r["kind"] != "squid")
    for name in wasm["selected_workloads"]:
        runs = {r["language"]: r["samples_ms"] for r in wasm["runtime"] if r["name"] == name}
        assert len(runs["squid"]) == len(runs["rust"]) == 31
        v8[name] = median(runs["squid"]) / median(runs["rust"])
    for name, case in parallel["workloads"].items():
        for t in parallel["threads"]:
            arms = case["arms"]
            assert all(len(a[str(t)]["runs_ms"]) == 9 for a in arms.values())
            times = {key: a[str(t)]["median_ms"] for key, a in arms.items()}
            sq = min(times["squid_fast"], times["squid_peak"])
            threads[f"{name.removesuffix('_par')}  ·  {t}T"] = sq / min(times["cpp"], times["rust"])
    assert (len(cpu), len(v8), len(threads)) == (16, 18, 12)
    return cpu, v8, threads


def plot(old, new):
    ink, gray, teal, orange = "#12273c", "#53667a", "#087569", "#b54323"
    svg = ['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1110 865" width="1110" height="865">',
           '<title>Squid runtime relative to the fastest reference in each run</title>',
           '<rect width="1110" height="865" fill="#f7f9fa"/>']

    def label(x, y, msg, size=13, color=ink, bold=False, anchor="start"):
        svg.append(f'<text x="{x}" y="{y}" text-anchor="{anchor}" font-family="DejaVu Sans, sans-serif" '
                   f'font-size="{size}" font-weight="{700 if bold else 400}" fill="{color}">{html.escape(msg)}</text>')

    label(26, 38, "Runtime against the fastest reference", 24, bold=True)
    label(26, 65, "Lower is faster. The vertical line marks parity. Each run uses its own reference medians.", 14, gray)
    label(788, 38, "○  Squid 0.11.1", 15, gray, True)
    label(947, 38, "●  Development", 15, teal, True)
    panels = [
        ("Cross-language", "CPU time · all other implementations"),
        ("Idiomatic Wasm", "V8 · Rust Wasm at -O3"),
        ("Parallel", "Elapsed · faster Squid tier vs faster native reference"),
    ]
    for i, (title, detail) in enumerate(panels):
        x = 16 + i * 365
        after, before = new[i], old[i]
        assert before.keys() == after.keys()
        wins = sum(r < 1 for r in after.values())
        svg.append(f'<rect x="{x}" y="90" width="348" height="705" rx="12" fill="white" stroke="#dce4ea"/>')
        label(x + 13, 121, title, 17, bold=True)
        label(x + 335, 121, f"{wins}/{len(after)}", 17, teal, True, "end")
        label(x + 13, 145, detail, 11.5, gray)
        start = x + 151
        for tick in (0, 0.5, 1, 1.5):
            tx = start + tick * 90
            color = gray if tick == 1 else "#dee7ed"
            svg.append(f'<path d="M{tx} 179 v{33*len(after)}" stroke="{color}"/>')
            label(tx, 172, f"{tick:g}×", 11, gray, tick == 1, "middle")
        for j, (name, value) in enumerate(after.items()):
            y = 196 + j * 33
            a, b = start + before[name] * 90, start + value * 90
            color = teal if value < 1 else orange
            label(x + 13, y + 4, name, 12)
            svg.append(f'<path d="M{a:.2f} {y} H{b:.2f}" stroke="#98abbc" stroke-width="2"/>')
            svg.append(f'<circle cx="{a:.2f}" cy="{y}" r="5" stroke="{gray}" fill="white" stroke-width="1.5"/>')
            svg.append(f'<circle cx="{b:.2f}" cy="{y}" r="4" fill="{color}"/>')
            label(x + 336, y + 4, f"{value:.2f}×", 12, color, True, "end")
    label(26, 824, "Development includes compiler and library changes plus new Squid implementations of calc input generation and respond hashing.", 13, gray)
    label(26, 846, "AMD Ryzen 7 7800X3D  ·  Linux x86-64  ·  December 12, 2026  ·  Shared machine, separate runs", 12, gray)
    return "\n".join(svg + ["</svg>", ""])


if __name__ == "__main__":
    release = results(HERE.with_name("2026-12-12-squid-0.11"))
    (HERE / "runtime.svg").write_text(plot(release, results(HERE)))
