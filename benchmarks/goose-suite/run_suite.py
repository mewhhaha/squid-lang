#!/usr/bin/env python3
"""Cross-language benchmark harness mirroring Goose's 16-benchmark suite with Squid added.

Compiles and runs Goose (clang -O2), C++ idiomatic & expert (clang++ -O2),
Rust (rustc -O -C codegen-units=1), and Squid (squidc-goose + wtime-aot x64-v3
via standalone native squid_runner) on the same machine, verifying byte-for-byte
identical checksum output across every implementation and measuring:
  - median child CPU and wall time over `--reps` rotating rounds
  - exact per-process peak RSS via `os.wait4` (`ru_maxrss`, NOT cumulative)
  - cold compile time (ms) and output binary size (bytes)

Usage:
  python3 benchmarks/goose-suite/run_suite.py --sizes medium --reps 3
  python3 benchmarks/goose-suite/run_suite.py --only sum,push,particles,blur --sizes small --reps 1
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import platform
import re
import shutil
import statistics
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SUITE_DIR = Path(__file__).resolve().parent
SQUID_SRC_DIR = SUITE_DIR / "squid"
GOOSE_BENCH_DIR = ROOT / "build/goose-port/upstream-d5ae5bb/source/bench"
GOOSE_EXE_DEFAULT = ROOT / "build/goose-port/upstream-d5ae5bb/build-precision/goose"
GOOSE_STDLIB_DEFAULT = ROOT / "build/goose-port/upstream-d5ae5bb/source-precision/stdlib"
SQUIDC_DEFAULT = Path(os.environ.get("SQUIDC_BIN", str(ROOT / "compiler-goose/build/squidc-goose")))
STD_ROOT = ROOT / "std"
PRELUDE_PATH = STD_ROOT / "prelude.sq"
WORK_DIR = ROOT / "build/goose-suite-work"
OUT_JSON_DEFAULT = WORK_DIR / "results.json"

STACK_RESERVE = "GS_STACK_RESERVE=2147483648ull"
SIZE_NAMES = ["small", "medium", "large"]

# These large workloads retain more data than fits in the default regions.
LARGE_SQUID_STORAGE = {
    "sum": ("--stack-mb", "512"),
    "push": ("--stack-mb", "256"),
    "records": ("--stack-mb", "320"),
    "interp": ("--stack-mb", "256"),
    "words": ("--stack-mb", "320", "--heap-mb", "256"),
    "scene": ("--stack-mb", "160"),
}

GOOSE_N_RE = re.compile(r"^(\s*let\s+\w+\s*=\s*)(\d+)(\s*;.*//\s*BENCH_N.*)$")
RUST_N_RE = re.compile(r"^(\s*const\s+\w+\s*:\s*\w+\s*=\s*)(\d+)(\s*;.*//\s*BENCH_N.*)$")
SQUID_N_RE = re.compile(r"^(\s*const\s+BENCH_N\s*:\s*U32\s*=\s*)(\d+)(\s*//\s*BENCH_N.*)$")

BENCHMARKS = [
    dict(
        name="sum",
        what="Build a flat 32-bit array, then scan it 8 times.",
        param="N",
        sizes=[1_000_000, 16_000_000, 128_000_000],
        squid=[dict(label="squid flat array", file="sum.sq")],
        goose=[dict(label="goose grow-only array", file="sum.goose")],
        cpp=[
            dict(label="cpp vector", file="sum.cpp", variant=0, tier="idiomatic"),
            dict(label="cpp vector+reserve", file="sum.cpp", variant=1, tier="expert"),
        ],
        rust=[dict(label="rust Vec, collect", file="sum.rs")],
    ),
    dict(
        name="push",
        what="Push N records while keeping links/indices to every 64th one.",
        param="N",
        sizes=[1_000_000, 16_000_000, 64_000_000],
        squid=[dict(label="squid packed records + indices", file="push.sq")],
        goose=[dict(label="goose array, typed references", file="push.goose")],
        cpp=[
            dict(label="cpp vector, indices", file="push.cpp", variant=0, tier="idiomatic"),
            dict(label="cpp vector+reserve, indices", file="push.cpp", variant=1, tier="expert"),
        ],
        rust=[dict(label="rust Vec+reserve, indices", file="push.rs")],
    ),
    dict(
        name="strlist",
        what="Split a text into N words, store them, scan 4 times.",
        param="N",
        sizes=[200_000, 2_000_000, 8_000_000],
        squid=[dict(label="squid packed bytes + offsets", file="strlist.sq")],
        goose=[dict(label="goose inline strings, owned", file="strlist.goose")],
        cpp=[
            dict(label="cpp vector<string>", file="strlist.cpp", variant=0, tier="idiomatic"),
            dict(label="cpp flat offsets", file="strlist.cpp", variant=2, tier="expert"),
        ],
        rust=[
            dict(label="rust Vec<String>", file="strlist_owned.rs"),
            dict(label="rust Vec<&str>", file="strlist_borrowed.rs"),
        ],
    ),
    dict(
        name="records",
        what="Build a log of N variant records, aggregate 4 times.",
        param="N",
        sizes=[500_000, 4_000_000, 16_000_000],
        squid=[dict(label="squid dense variant arrays + replay index", file="records.sq")],
        goose=[dict(label="goose variable enum", file="records_var.goose")],
        cpp=[
            dict(label="cpp variant + string", file="records.cpp", variant=1, tier="idiomatic"),
            dict(label="cpp variant + buffer", file="records.cpp", variant=2, tier="expert"),
        ],
        rust=[dict(label="rust enum + String", file="records.rs")],
    ),
    dict(
        name="tree",
        what="Build a complete binary tree of depth D, sum it 8 times.",
        param="depth",
        sizes=[16, 20, 24],
        squid=[dict(label="squid compact postorder tree", file="tree.sq")],
        goose=[dict(label="goose pool + typed relative refs", file="tree.goose")],
        cpp=[
            dict(label="cpp unique_ptr", file="tree.cpp", variant=0, tier="idiomatic"),
            dict(label="cpp arena + indices", file="tree.cpp", variant=2, tier="expert"),
        ],
        rust=[
            dict(label="rust Box nodes", file="tree_box.rs"),
            dict(label="rust arena + indices", file="tree_arena.rs"),
        ],
    ),
    dict(
        name="interp",
        what="Build an expression tree of depth D, evaluate it 8 times.",
        param="depth",
        sizes=[16, 20, 24],
        squid=[dict(label="squid arena + tag dispatch", file="interp.sq")],
        goose=[dict(label="goose case functions + relative refs", file="interp.goose")],
        cpp=[
            dict(label="cpp virtual + unique_ptr", file="interp.cpp", variant=0, tier="idiomatic"),
            dict(label="cpp tagged union + arena", file="interp.cpp", variant=2, tier="expert"),
        ],
        rust=[
            dict(label="rust enum + Box", file="interp_box.rs"),
            dict(label="rust enum + arena indices", file="interp_arena.rs"),
        ],
    ),
    dict(
        name="graph",
        what="Build CSR adjacency for V vertices / 8V edges, BFS from 4 sources.",
        param="V",
        sizes=[100_000, 500_000, 2_000_000],
        squid=[dict(label="squid CSR with bitset frontiers", file="graph.sq")],
        goose=[dict(label="goose CSR two-pass", file="graph_csr.goose")],
        cpp=[
            dict(label="cpp vector<vector>", file="graph.cpp", variant=0, tier="idiomatic"),
            dict(label="cpp CSR two-pass", file="graph.cpp", variant=1, tier="expert"),
        ],
        rust=[
            dict(label="rust Vec<Vec>", file="graph_nested.rs"),
            dict(label="rust CSR two-pass", file="graph_csr.rs"),
        ],
    ),
    dict(
        name="words",
        what="Count word frequencies over a text of N words.",
        param="N",
        sizes=[500_000, 4_000_000, 16_000_000],
        squid=[dict(label="squid packed bytes + open addressing", file="words.sq")],
        goose=[dict(label="goose slices + open addressing", file="words.goose")],
        cpp=[
            dict(label="cpp unordered_map<string>", file="words.cpp", variant=0, tier="idiomatic"),
            dict(label="cpp open addressing", file="words.cpp", variant=2, tier="expert"),
        ],
        rust=[
            dict(label="rust HashMap<&str>", file="words_hashmap.rs"),
            dict(label="rust open addressing", file="words_open.rs"),
        ],
    ),
    dict(
        name="particles",
        what="Integrate N particles for 200 steps of exact binary32 vector math.",
        param="N",
        sizes=[100_000, 1_000_000, 4_000_000],
        squid=[dict(label="squid tiled SoA, 4-wide SIMD", file="particles.sq")],
        goose=[dict(label="goose AoS, per component", file="particles_scalar.goose")],
        cpp=[
            dict(label="cpp AoS, elementwise", file="particles.cpp", variant=2, tier="idiomatic"),
            dict(label="cpp AoS, per component", file="particles.cpp", variant=0, tier="expert"),
        ],
        rust=[dict(label="rust AoS, per component", file="particles_scalar.rs")],
    ),
    dict(
        name="sexp",
        what="Generate N s-expression forms, build a tree and reduce it for four parameters.",
        param="N",
        sizes=[20_000, 100_000, 300_000],
        squid=[dict(label="squid 8B arena + postorder reduction", file="sexp.sq")],
        goose=[dict(label="goose pool + refs, inline text", file="sexp.goose")],
        cpp=[
            dict(label="cpp unique_ptr + string", file="sexp.cpp", variant=0, tier="idiomatic"),
            dict(label="cpp arena + string_view", file="sexp.cpp", variant=1, tier="expert"),
        ],
        rust=[
            dict(label="rust enum + Box + String", file="sexp_box.rs"),
            dict(label="rust arena + &str", file="sexp_arena.rs"),
        ],
    ),
    dict(
        name="lru",
        what="LRU cache of capacity N/8 under N skewed lookups & invalidations.",
        param="N",
        sizes=[2_000_000, 8_000_000, 32_000_000],
        squid=[dict(label="squid dense keys + recency ring", file="lru.sq")],
        goose=[dict(label="goose reusable pool + pool-relative refs", file="lru.goose")],
        cpp=[
            dict(label="cpp list + unordered_map", file="lru.cpp", variant=0, tier="idiomatic"),
            dict(label="cpp arena + open addressing", file="lru.cpp", variant=1, tier="expert"),
        ],
        rust=[
            dict(label="rust HashMap + arena", file="lru_hashmap.rs"),
            dict(label="rust open addressing + arena", file="lru_open.rs"),
        ],
    ),
    dict(
        name="scene",
        what="Build a depth-D scene graph, animate & update transforms for 16 frames.",
        param="depth",
        sizes=[12, 14, 16],
        squid=[dict(label="squid parent-ordered transform arena", file="scene.sq")],
        goose=[dict(label="goose pool + inline child refs", file="scene.goose")],
        cpp=[
            dict(label="cpp unique_ptr children", file="scene.cpp", variant=0, tier="idiomatic"),
            dict(label="cpp arena + child indices", file="scene.cpp", variant=1, tier="expert"),
        ],
        rust=[
            dict(label="rust Box children", file="scene_box.rs"),
            dict(label="rust arena + child indices", file="scene_arena.rs"),
        ],
    ),
    dict(
        name="calc",
        what="Generate, parse and evaluate N arithmetic expressions (1/3 malformed).",
        param="N",
        sizes=[100_000, 400_000, 1_600_000],
        squid=[dict(label="squid arena + error codes", file="calc.sq")],
        goose=[dict(label="goose local pool + return from", file="calc.goose")],
        cpp=[
            dict(label="cpp unique_ptr + exceptions", file="calc.cpp", variant=0, tier="idiomatic"),
            dict(label="cpp arena + error codes", file="calc.cpp", variant=1, tier="expert"),
        ],
        rust=[
            dict(label="rust Box + Result", file="calc_box.rs"),
            dict(label="rust arena + Result", file="calc_arena.rs"),
        ],
    ),
    dict(
        name="bintrees",
        what="Benchmarks Game binary-trees: build, check & discard trees up to depth D.",
        param="depth",
        sizes=[15, 17, 19],
        squid=[dict(label="squid exact postorder arena per tree", file="bintrees.sq")],
        goose=[dict(label="goose local pool per tree", file="bintrees.goose")],
        cpp=[
            dict(label="cpp new/delete", file="bintrees.cpp", variant=0, tier="idiomatic"),
            dict(label="cpp vector arena", file="bintrees.cpp", variant=1, tier="expert"),
        ],
        rust=[
            dict(label="rust Box", file="bintrees_box.rs"),
            dict(label="rust Vec arena", file="bintrees_arena.rs"),
        ],
    ),
    dict(
        name="respond",
        what="Build & render N JSON responses with FNV-1a checksum.",
        param="N",
        sizes=[100_000, 400_000, 1_600_000],
        squid=[dict(label="squid streaming", file="respond.sq")],
        goose=[
            dict(label="goose inline DTO", file="respond.goose"),
            dict(label="goose streaming", file="respond_stream.goose"),
        ],
        cpp=[
            dict(label="cpp DTO + string", file="respond.cpp", variant=0, tier="idiomatic"),
            dict(label="cpp streaming", file="respond.cpp", variant=1, tier="expert"),
        ],
        rust=[
            dict(label="rust DTO + String", file="respond_dto.rs"),
            dict(label="rust streaming", file="respond_stream.rs"),
        ],
    ),
    dict(
        name="blur",
        what="16 passes of a 3x3 blur over a WxW 8-bit image.",
        param="W",
        sizes=[1024, 2048, 8192],
        squid=[dict(label="squid tiled SIMD stencil", file="blur.sq")],
        goose=[dict(label="goose flat indexing", file="blur.goose")],
        cpp=[
            dict(label="cpp flat indexing", file="blur.cpp", variant=0, tier="idiomatic"),
            dict(label="cpp row pointers", file="blur.cpp", variant=1, tier="expert"),
        ],
        rust=[
            dict(label="rust flat indexing", file="blur_index.rs"),
            dict(label="rust row slices", file="blur_windows.rs"),
        ],
    ),
]


def resolve_wtime_aot() -> Path:
    env = os.environ.get("WTIME_AOT_BIN")
    if env and Path(env).is_file():
        return Path(env)
    sibling = ROOT.parent / "wtime/tools/wtime-aot/target/release/wtime-aot"
    if sibling.is_file():
        return sibling
    local = Path.home() / ".local/bin/wtime-aot"
    if local.is_file():
        return local
    found = shutil.which("wtime-aot")
    if found:
        return Path(found)
    raise SystemExit("wtime-aot not found")


def resolve_rustc() -> str:
    found = shutil.which("rustc")
    if found:
        return found
    cargo_bin = Path.home() / ".cargo/bin/rustc"
    if cargo_bin.is_file():
        return str(cargo_bin)
    raise SystemExit("rustc not found")


def write_sized(src: Path, dst: Path, n: int, pattern: re.Pattern[str]) -> None:
    lines = src.read_text(encoding="utf-8").splitlines()
    hit = False
    out = []
    for line in lines:
        if not hit:
            m = pattern.match(line)
            if m:
                out.append(f"{m.group(1)}{n}{m.group(3)}")
                hit = True
                continue
        out.append(line)
    if not hit:
        raise RuntimeError(f"no BENCH_N marker in {src}")
    dst.write_text("\n".join(out) + "\n", encoding="utf-8")


_MEASURE_BIN: Path | None = None


def build_measure_proc(work_dir: Path) -> Path:
    exe = work_dir / "measure_proc"
    cmd = ["clang", "-O2", str(SUITE_DIR / "measure_proc.c"), "-o", str(exe)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(f"failed building measure_proc:\n{r.stderr}")
    return exe


def run_measured(argv: list[str], cwd: Path | None = None) -> dict:
    """Run one child process via minimal posix_spawn wrapper for exact wall_ms, cpu_ms, and per-child peak RSS."""
    assert _MEASURE_BIN is not None
    metrics = WORK_DIR / f"metrics_{os.getpid()}.txt"
    r = subprocess.run(
        [str(_MEASURE_BIN), str(metrics), *argv],
        capture_output=True,
        cwd=str(cwd) if cwd else None,
    )
    wall_ms = 0.0
    cpu_ms = 0.0
    peak_bytes = 0
    if metrics.exists():
        parts = metrics.read_text(encoding="utf-8").strip().split()
        if len(parts) == 3:
            wall_ms = float(parts[0])
            cpu_ms = float(parts[1])
            peak_bytes = int(parts[2])
        metrics.unlink(missing_ok=True)
    return {
        "code": r.returncode,
        "wall_ms": wall_ms,
        "cpu_ms": cpu_ms,
        "ms": cpu_ms if cpu_ms > 0.0 else wall_ms,
        "peak_bytes": peak_bytes,
        "out": r.stdout.decode("utf-8", errors="replace").replace("\r\n", "\n"),
        "err": r.stderr.decode("utf-8", errors="replace").replace("\r\n", "\n"),
    }


def measure_group(commands: dict[str, list[str]], reps: int, warmups: int) -> dict:
    """Check all output, then summarize only timed rounds, in execution order."""
    labels = list(commands)
    samples = {label: [] for label in labels}
    errors = {}
    expected = None
    for i in range(-warmups, reps):
        # Rotate the first implementation and reverse after each full cycle.
        cycle, offset = divmod(max(i, 0), len(labels))
        order = labels[::-1] if cycle % 2 else labels
        for label in order[offset:] + order[:offset]:
            if label in errors:
                continue
            result = run_measured(commands[label])
            if result["code"] != 0:
                errors[label] = f"exit {result['code']}: {result['err'].strip()}"
                continue
            if result["cpu_ms"] <= 0 or result["peak_bytes"] <= 0:
                errors[label] = "missing child resource measurements"
                continue
            if expected is None:
                expected = result["out"]
            if result["out"] != expected:
                errors[label] = f"round {i}: expected {expected!r}, got {result['out']!r}"
                continue
            if i >= 0:
                samples[label].append(result)

    results = {}
    for label, rows in samples.items():
        if label in errors:
            results[label] = {"ok": False, "error": errors[label]}
            continue
        cpu = [r["cpu_ms"] for r in rows]
        wall = [r["wall_ms"] for r in rows]
        peaks = [r["peak_bytes"] for r in rows]
        results[label] = {
            "ok": True, "out": expected,
            "ms": statistics.median(cpu), "wall_ms": statistics.median(wall),
            "all_ms": cpu, "all_wall_ms": wall, "all_peak_bytes": peaks,
            "peak_bytes": max(peaks), "peak_mb": max(peaks) / (1024 * 1024),
        }
    return results


def build_squid_runner(work_dir: Path) -> Path:
    runner = work_dir / "squid_runner"
    cmd = ["clang", "-O2", str(SUITE_DIR / "squid_runner.c"), "-ldl", "-o", str(runner)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(f"failed building squid_runner:\n{r.stderr}")
    return runner


def build_squid(
    squidc: Path,
    wtime_aot: Path,
    work_dir: Path,
    file: str,
    n: int,
    tag: str,
    wasm3: bool = False,
    storage_flags: tuple[str, ...] = (),
    opt: str = "fast",
) -> dict:
    bdir = work_dir / "squid"
    bdir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(SQUID_SRC_DIR / "rng.sq", bdir / "rng.sq")
    src = bdir / f"{tag}.sq"
    wasm = bdir / f"{tag}.wasm"
    so = bdir / f"{tag}.so"
    write_sized(SQUID_SRC_DIR / file, src, n, SQUID_N_RE)

    cmd = [
        str(squidc),
        "build",
        str(src),
        str(wasm),
        "--prelude",
        str(PRELUDE_PATH),
        "--std-root",
        str(STD_ROOT),
        *storage_flags,
    ]
    if wasm3:
        cmd.append("--wasm3")
    r = run_measured(cmd)
    squidc_ms = r["ms"]
    if r["code"] != 0:
        return {"ok": False, "error": f"squidc failed:\n{r['out']}\n{r['err']}"}

    if opt == "peak":
        cache_dir = bdir / f"{tag}_peak_cache"
        if cache_dir.exists():
            shutil.rmtree(cache_dir)
        cache_dir.mkdir(parents=True, exist_ok=True)
        r2 = run_measured(
            [
                str(wtime_aot),
                "build",
                str(wasm),
                "--cache",
                str(cache_dir),
                "--blot-cdylib",
                "--backend",
                "c",
                "--c-opt",
                "O2",
                "--target-cpu",
                "native",
            ],
        )
        aot_ms = r2["ms"]
        if r2["code"] != 0:
            return {"ok": False, "error": f"wtime-aot peak failed:\n{r2['out']}\n{r2['err']}"}
        built_so_str = r2["out"].strip().splitlines()[-1].strip() if r2["out"].strip() else ""
        built_so = Path(built_so_str)
        if not built_so_str or not built_so.is_file():
            return {"ok": False, "error": f"wtime-aot peak produced no .so: {r2['out']!r}"}
        shutil.copy2(built_so, so)
    else:
        r2 = run_measured(
            [
                str(wtime_aot),
                "--backend",
                "x64",
                "--target-cpu",
                "native",
                "--guard-pages",
                "--blot-cdylib",
                str(wasm),
                "-o",
                str(so),
            ],
        )
        aot_ms = r2["ms"]
        if r2["code"] != 0:
            return {"ok": False, "error": f"wtime-aot failed:\n{r2['out']}\n{r2['err']}"}

    return {
        "ok": True,
        "so": so,
        "wasm_bytes": wasm.stat().st_size,
        "so_bytes": so.stat().st_size,
        "squidc_ms": round(squidc_ms, 2),
        "aot_ms": round(aot_ms, 2),
        "compile_ms": round(squidc_ms + aot_ms, 2),
    }


def build_goose(goose_exe: Path, work_dir: Path, file: str, n: int, tag: str) -> dict:
    gdir = work_dir / "goose"
    gdir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(GOOSE_BENCH_DIR / "goose/rng.goose", gdir / "rng.goose")
    src = gdir / f"{tag}.goose"
    cfile = gdir / f"{tag}.c"
    exe = gdir / tag
    write_sized(GOOSE_BENCH_DIR / "goose" / file, src, n, GOOSE_N_RE)

    r = run_measured([str(goose_exe), "-O2", "--stdlib", str(GOOSE_STDLIB_DEFAULT), "--standalone", "-o", str(cfile), str(src)])
    if r["code"] != 0:
        return {"ok": False, "error": f"goose failed:\n{r['out']}\n{r['err']}"}
    r2 = run_measured(
        ["clang", "-O2", "-w", f"-D{STACK_RESERVE}", str(cfile), "-o", str(exe), "-lm", "-pthread"]
    )
    compile_ms = r["ms"] + r2["ms"]
    if r2["code"] != 0:
        return {"ok": False, "error": f"clang goose C failed:\n{r2['err']}"}
    return {"ok": True, "exe": exe, "compile_ms": round(compile_ms, 2), "bin_bytes": exe.stat().st_size}


def build_cpp(work_dir: Path, file: str, variant: int, n: int, tag: str) -> dict:
    cdir = work_dir / "cpp"
    cdir.mkdir(parents=True, exist_ok=True)
    exe = cdir / tag
    r = run_measured(
        [
            "clang++",
            "-O2",
            "-std=c++20",
            "-w",
            f"-DBENCH_N={n}",
            f"-DVARIANT={variant}",
            str(GOOSE_BENCH_DIR / "cpp" / file),
            "-o",
            str(exe),
            "-lm",
            "-pthread",
        ]
    )
    compile_ms = r["ms"]
    if r["code"] != 0:
        return {"ok": False, "error": f"clang++ failed:\n{r['err']}"}
    return {"ok": True, "exe": exe, "compile_ms": round(compile_ms, 2), "bin_bytes": exe.stat().st_size}


def build_rust(rustc: str, work_dir: Path, file: str, n: int, tag: str) -> dict:
    rdir = work_dir / "rust"
    rdir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(GOOSE_BENCH_DIR / "rust/bench.rs", rdir / "bench.rs")
    src = rdir / f"{tag}.rs"
    exe = rdir / tag
    write_sized(GOOSE_BENCH_DIR / "rust" / file, src, n, RUST_N_RE)
    r = run_measured([rustc, "-O", "-C", "codegen-units=1", "-o", str(exe), str(src)])
    compile_ms = r["ms"]
    if r["code"] != 0:
        return {"ok": False, "error": f"rustc failed:\n{r['err']}"}
    return {"ok": True, "exe": exe, "compile_ms": round(compile_ms, 2), "bin_bytes": exe.stat().st_size}


def geomean(xs: list[float]) -> float | None:
    vals = [x for x in xs if x and x > 0]
    if not vals:
        return None
    return math.exp(sum(math.log(x) for x in vals) / len(vals))


def cpu_model() -> str:
    try:
        for line in Path("/proc/cpuinfo").read_text().splitlines():
            if line.startswith("model name"):
                return line.split(":", 1)[1].strip()
    except OSError:
        pass
    return platform.processor() or "unknown"


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", default="", help="comma-separated benchmark names")
    ap.add_argument("--sizes", default="medium", help="comma-separated: small,medium,large")
    ap.add_argument("--reps", type=int, default=3)
    ap.add_argument("--warmups", type=int, default=2)
    ap.add_argument("--langs", default="squid,goose,cpp,rust", help="comma-separated subset of languages")
    ap.add_argument("--out", default=str(OUT_JSON_DEFAULT))
    ap.add_argument("--merge", action="store_true", help="merge into existing output JSON")
    ap.add_argument("--wasm3", action="store_true")
    ap.add_argument(
        "--squid-opt",
        choices=["fast", "peak", "both"],
        default="fast",
        help="Squid wtime-aot tier: fast (x64, default), peak (C backend -O2), or both",
    )
    args = ap.parse_args()

    if args.reps < 1 or args.warmups < 0:
        ap.error("require positive reps and nonnegative warmups")

    only = [s.strip() for s in args.only.split(",") if s.strip()]
    sizes = [s.strip() for s in args.sizes.split(",") if s.strip()]
    langs = {s.strip() for s in args.langs.split(",") if s.strip()}

    global _MEASURE_BIN
    wtime_aot = resolve_wtime_aot()
    rustc = resolve_rustc()
    WORK_DIR.mkdir(parents=True, exist_ok=True)
    _MEASURE_BIN = build_measure_proc(WORK_DIR)
    squid_runner = build_squid_runner(WORK_DIR) if "squid" in langs else None

    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    if args.merge and out_path.exists():
        state = json.loads(out_path.read_text(encoding="utf-8"))
        meta = state["meta"]
        if (meta.get("runtime_statistic"), meta["reps"], meta["warmups"]) != (
            "median", args.reps, args.warmups
        ):
            ap.error("cannot merge different timing methods or repetition counts")
    else:
        state = {"benchmarks": {}}

    clang_ver = subprocess.run(["clang", "--version"], capture_output=True, text=True).stdout.splitlines()[0]
    rust_ver = subprocess.run([rustc, "--version"], capture_output=True, text=True).stdout.strip()
    state["meta"] = {
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "cpu": cpu_model(),
        "os": f"{platform.system()} {platform.release()} ({platform.machine()})",
        "clang": clang_ver,
        "rust": rust_ver,
        "wtime_aot": str(wtime_aot),
        "squidc": str(SQUIDC_DEFAULT),
        "goose": str(GOOSE_EXE_DEFAULT),
        "reps": args.reps,
        "warmups": args.warmups,
        "sizes": sizes,
        "runtime_statistic": "median",
        "affinity": sorted(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else None,
        "protocol": "Rotate implementations each round and reverse after each cycle. Check every output. Report median child CPU, maximum peak RSS and one build CPU sample.",
        "binary_sha256": {str(path): hashlib.sha256(Path(path).read_bytes()).hexdigest()
                          for path in (SQUIDC_DEFAULT, wtime_aot, GOOSE_EXE_DEFAULT, rustc)
                          if Path(path).is_file()},
    }

    selected = [b for b in BENCHMARKS if not only or b["name"] in only]
    if not selected:
        raise SystemExit(f"no benchmarks matched --only {args.only}")

    failures = []
    for b in selected:
        bname = b["name"]
        bentry = state["benchmarks"].setdefault(
            bname,
            {"what": b["what"], "param": b["param"], "sizes": {}},
        )
        for si, sname in enumerate(SIZE_NAMES):
            if sname not in sizes:
                continue
            n = b["sizes"][si]
            sentry = bentry["sizes"].setdefault(sname, {"n": n, "rows": {}})
            sentry["n"] = n
            commands = {}
            builds = {}
            print(f"\n=== {bname} ({sname}: {b['param']}={n:,}) ===", flush=True)

            impls = []
            if "squid" in langs:
                opts = ["fast", "peak"] if args.squid_opt == "both" else [args.squid_opt]
                for it in b["squid"]:
                    for opt in opts:
                        item = dict(it)
                        item["opt"] = opt
                        if args.squid_opt == "both":
                            item["label"] = f"{it['label']} ({opt})"
                        elif opt == "peak":
                            item["label"] = f"{it['label']} (peak)"
                        impls.append(("squid", item))
            if "goose" in langs:
                for it in b["goose"]:
                    impls.append(("goose", it))
            if "cpp" in langs:
                for it in b["cpp"]:
                    impls.append(("cpp", it))
            if "rust" in langs:
                for it in b["rust"]:
                    impls.append(("rust", it))

            for kind, it in impls:
                label = it["label"]
                slug = re.sub(r"[^A-Za-z0-9]+", "_", f"{bname}_{sname}_{label}").strip("_")
                if kind == "squid":
                    bsrc = SQUID_SRC_DIR / it["file"]
                    if not bsrc.exists():
                        print(f"  [SKIP] {label:38s} (missing {it['file']})", flush=True)
                        continue
                    storage_flags = LARGE_SQUID_STORAGE.get(bname, ()) if sname == "large" else ()
                    sentry["squid_storage_flags"] = storage_flags
                    built = build_squid(
                        SQUIDC_DEFAULT, wtime_aot, WORK_DIR, it["file"], n, slug,
                        wasm3=args.wasm3, storage_flags=storage_flags,
                        opt=it.get("opt", "fast"),
                    )
                    argv = [str(squid_runner), str(built["so"])] if built["ok"] else []
                elif kind == "goose":
                    built = build_goose(GOOSE_EXE_DEFAULT, WORK_DIR, it["file"], n, slug)
                    argv = [str(built["exe"])] if built["ok"] else []
                elif kind == "cpp":
                    built = build_cpp(WORK_DIR, it["file"], it["variant"], n, slug)
                    argv = [str(built["exe"])] if built["ok"] else []
                else:
                    built = build_rust(rustc, WORK_DIR, it["file"], n, slug)
                    argv = [str(built["exe"])] if built["ok"] else []

                if not built["ok"]:
                    print(f"  [BUILD FAIL] {label:32s} {built['error'][:160]}", flush=True)
                    failures.append(f"{bname}/{sname}/{label}: build failed")
                    sentry["rows"][label] = {"kind": kind, "tier": it.get("tier"), "ok": False, "error": built["error"]}
                    continue

                commands[label] = argv
                builds[label] = kind, it, built

            if not commands:
                failures.append(f"{bname}/{sname}: no implementations built")
                continue
            for label, res in measure_group(commands, args.reps, args.warmups).items():
                kind, it, built = builds[label]
                if not res["ok"]:
                    print(f"  [RUN FAIL]   {label:32s} {res['error'][:160]}", flush=True)
                    failures.append(f"{bname}/{sname}/{label}: run failed: {res['error']}")
                    sentry["rows"][label] = {"kind": kind, "tier": it.get("tier"), "ok": False, "error": res["error"]}
                    continue

                extra = f"compile={built['compile_ms']:.0f}ms"
                if kind == "squid":
                    extra = f"squidc={built['squidc_ms']:.0f}ms aot={built['aot_ms']:.0f}ms wasm={built['wasm_bytes']//1024}KiB"
                print(
                    f"  [  OK  ] {label:38s} {res['ms']:8.2f} ms  {res['peak_mb']:6.1f} MiB  ({extra})",
                    flush=True,
                )
                row_data = {
                    "kind": kind,
                    "tier": it.get("tier"),
                    "ok": True,
                    "ms": res["ms"],
                    "wall_ms": res["wall_ms"],
                    "median_ms": res["ms"],
                    "all_peak_bytes": res["all_peak_bytes"],
                    "all_ms": res["all_ms"],
                    "all_wall_ms": res["all_wall_ms"],
                    "peak_bytes": res["peak_bytes"],
                    "peak_mb": res["peak_mb"],
                    "compile_ms": built["compile_ms"],
                    "stdout": res["out"].splitlines(),
                }
                if kind == "squid":
                    row_data["squidc_ms"] = built["squidc_ms"]
                    row_data["aot_ms"] = built["aot_ms"]
                    row_data["wasm_bytes"] = built["wasm_bytes"]
                sentry["rows"][label] = row_data

    out_path.write_text(json.dumps(state, indent=2) + "\n", encoding="utf-8")
    print(f"\nWrote {out_path}")
    if failures:
        print("\nFAILURES:")
        for f in failures:
            print(" -", f)
        sys.exit(1)


if __name__ == "__main__":
    main()
