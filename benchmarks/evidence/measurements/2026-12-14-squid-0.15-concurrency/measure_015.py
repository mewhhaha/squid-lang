"""Measure cold Gdev compilation for Squid 0.15.0 vs 0.14.0 (plus optional PGO).

Covers:
1. Paired end-to-end cold builds: squidc (auto workers) -> Wasm +
   wtime-aot (--blot-cdylib --backend x64) -> native .so (15 alternating pairs).
2. Paired standalone cold builds to Wasm at auto (default, 20 pairs) and
   w=12 / w=8 (15 pairs each), with elapsed time, process-tree CPU time,
   hardware user instruction counters, and Wasm size.
3. Paired scaling & phase-profile sweep across w=1, 4, 8, 12, 16, auto
   comparing 0.14.0, 0.15.0 portable release, and optional 0.15.0 Clang PGO.
"""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
from time import monotonic_ns

ROOT_DIR = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(ROOT_DIR))
sys.path.insert(0, str(ROOT_DIR / "benchmarks/evidence/measurements/2026-12-13-gdev-methods"))

from scripts.integration.gdev_project import gdev_project
from scripts.integration.project_client import ProjectClient
from instructions import compiler_counter
from cold import total_cpu


def record(**values):
    print(json.dumps(values), flush=True)


def input_digest(root):
    h = sha256()
    for base in (root / "gdev/src", root / "ink/lib", ROOT_DIR / "std"):
        for path in sorted(base.rglob("*.sq")):
            h.update(str(path.relative_to(base)).encode())
            h.update(b"\0")
            h.update(path.read_bytes())
    h.update((root / "gdev/pen.json").read_bytes())
    return h.hexdigest()


def config(root, compiler):
    cfg = gdev_project(root / "gdev", ROOT_DIR / "std", "src/main.sq", compiler)
    if "test/" in cfg["imports"] and not Path(cfg["imports"]["test/"]).is_dir():
        del cfg["imports"]["test/"]
    return cfg


def measure_wasm(cfg, workers, wasm_path=None):
    with compiler_counter() as counter:
        cpu = total_cpu()
        start = monotonic_ns()
        with ProjectClient(
            **cfg,
            frontend_workers=workers,
            profile_backend=False,
            startup_timeout_ms=180000,
        ) as client:
            opened = monotonic_ns()
            (startup,) = struct.unpack("Q", counter.read(8))
            result = client.build(timeout_ms=180000)
            end = monotonic_ns()
        elapsed_cpu = total_cpu() - cpu
        (instructions,) = struct.unpack("Q", counter.read(8))
    assert result.success and result.wasm, result.diagnostics
    stats = result.stats
    assert not stats.get("artifactHit")
    assert not stats["sourceLoad"]["reusedSyntaxModules"]
    if wasm_path is not None:
        wasm_path.write_bytes(result.wasm)
        subprocess.run(["wasm-validate", "--enable-all", str(wasm_path)], check=True)
    return dict(
        ms=round((end - start) / 1e6, 3),
        open_ms=round((opened - start) / 1e6, 3),
        cpu_ms=round(elapsed_cpu * 1000, 3),
        instructions=instructions,
        open_instructions=startup,
        wasm_bytes=len(result.wasm),
        wasm=sha256(result.wasm).hexdigest(),
        fresh=stats["freshModules"],
        cached=stats["cachedModules"],
        source_bytes=stats["sourceBytes"],
    )


def measure_e2e(cfg, workers, wtime_aot, tmp_dir, tag, pair):
    wasm_path = Path(tmp_dir) / f"e2e_{tag}_{pair}.wasm"
    so_path = Path(tmp_dir) / f"e2e_{tag}_{pair}.so"
    t0 = monotonic_ns()
    with ProjectClient(
        **cfg,
        frontend_workers=workers,
        profile_backend=False,
        startup_timeout_ms=180000,
    ) as client:
        result = client.build(timeout_ms=180000)
    t1 = monotonic_ns()
    assert result.success and result.wasm, result.diagnostics
    wasm_path.write_bytes(result.wasm)
    if pair == 0:
        subprocess.run(["wasm-validate", "--enable-all", str(wasm_path)], check=True)
    t2 = monotonic_ns()
    run = subprocess.run(
        [str(wtime_aot), str(wasm_path), "-o", str(so_path), "--blot-cdylib", "--backend", "x64"],
        capture_output=True,
        text=True,
        check=True,
    )
    t3 = monotonic_ns()
    so_bytes = so_path.stat().st_size
    assert so_bytes > 0, run.stderr
    wasm_path.unlink(missing_ok=True)
    so_path.unlink(missing_ok=True)
    squid_ms = (t1 - t0) / 1e6
    aot_ms = (t3 - t2) / 1e6
    stats = result.stats
    return dict(
        squid_ms=round(squid_ms, 3),
        aot_ms=round(aot_ms, 3),
        total_ms=round(squid_ms + aot_ms, 3),
        wasm_bytes=len(result.wasm),
        so_bytes=so_bytes,
        wasm=sha256(result.wasm).hexdigest(),
        fresh=stats["freshModules"],
        source_bytes=stats["sourceBytes"],
    )


def measure_profile(cfg, workers):
    t0 = monotonic_ns()
    with ProjectClient(
        **cfg,
        frontend_workers=workers,
        profile_backend=True,
        startup_timeout_ms=180000,
    ) as client:
        result = client.build(timeout_ms=180000)
    t1 = monotonic_ns()
    assert result.success and result.wasm, result.diagnostics
    stats = result.stats
    pp = stats["phaseProfile"]
    ph = pp["phases"]
    chk = pp["checking"]
    assert chk["parallel_retries"] == 0
    return dict(
        ms=round((t1 - t0) / 1e6, 3),
        load_parse_ms=round((ph["load"]["us"] + ph["lex"]["us"] + ph["parse"]["us"]) / 1000.0, 3),
        check_lower_ms=round((ph["check"]["us"] + ph["lower"]["us"]) / 1000.0, 3),
        worker_cpu_ms=round(chk["parallel_worker_cpu_us"] / 1000.0, 3),
        backend_ms=round(ph["backend"]["us"] / 1000.0, 3),
        assets_ms=round(ph["assets"]["us"] / 1000.0, 3),
        type_nodes=chk["type_nodes"],
        worker_slots=chk["parallel_worker_slots"],
        wasm_bytes=len(result.wasm),
        wasm=sha256(result.wasm).hexdigest(),
        fresh=stats["freshModules"],
        source_bytes=stats["sourceBytes"],
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("v0140", type=Path, help="Squid 0.14.0 squidc binary (1186aeb3)")
    parser.add_argument("v0150", type=Path, help="Squid 0.15.0 portable release squidc binary")
    parser.add_argument("--pgo", type=Path, help="Optional Squid 0.15.0 Clang IR PGO znver4 binary")
    parser.add_argument("--wtime-aot", type=Path, default=Path("../pen/target/release/wtime-aot"))
    parser.add_argument("--root", type=Path, default=Path(".."))
    parser.add_argument("--auto-pairs", type=int, default=20)
    parser.add_argument("--w12-pairs", type=int, default=15)
    parser.add_argument("--w8-pairs", type=int, default=15)
    parser.add_argument("--e2e-pairs", type=int, default=15)
    parser.add_argument("--scale-pairs", type=int, default=7)
    args = parser.parse_args()

    binaries = dict(v0140=args.v0140.resolve(), v0150=args.v0150.resolve())
    if args.pgo:
        binaries["v0150_pgo"] = args.pgo.resolve()
    root = args.root.resolve()
    wtime_aot = args.wtime_aot.resolve()
    inputs = input_digest(root)
    hashes = {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    aot_hash = sha256(wtime_aot.read_bytes()).hexdigest()
    record(inputs=inputs, binaries=hashes, wtime_aot=aot_hash)

    cfgs = {tag: config(root, path) for tag, path in binaries.items()}

    with TemporaryDirectory() as tmp:
        # Warmup once on each binary (not recorded)
        for tag in ("v0140", "v0150"):
            measure_wasm(cfgs[tag], None)

        # 1. End-to-end auto-worker builds: Squid -> Wasm + wtime-aot -> x64 .so
        for pair in range(args.e2e_pairs):
            tags = ("v0140", "v0150")
            for tag in tags[::(-1 if pair % 2 else 1)]:
                row = measure_e2e(cfgs[tag], None, wtime_aot, tmp, tag, pair)
                record(kind="e2e", pair=pair, tag=tag, **row)

        # 2. Standalone Wasm paired runs with hardware instruction counters
        for mode, workers, npairs in (
            ("auto", None, args.auto_pairs),
            ("w12", 12, args.w12_pairs),
            ("w8", 8, args.w8_pairs),
        ):
            for pair in range(npairs):
                tags = ("v0140", "v0150")
                for tag in tags[::(-1 if pair % 2 else 1)]:
                    wp = Path(tmp) / f"{mode}_{tag}.wasm" if pair == 0 else None
                    row = measure_wasm(cfgs[tag], workers, wp)
                    record(kind="wasm", mode=mode, pair=pair, tag=tag, **row)

        # 3. Scaling + phase-profile sweep across w=1, 4, 8, 12, 16, auto
        scale_tags = list(cfgs.keys())
        for workers, nruns in ((1, 3), (4, 5), (8, args.scale_pairs), (12, args.scale_pairs), (16, args.scale_pairs), (None, args.scale_pairs)):
            mode = "auto" if workers is None else f"w{workers}"
            for pair in range(nruns):
                order = scale_tags[pair % len(scale_tags):] + scale_tags[:pair % len(scale_tags)]
                if pair % 2 == 1:
                    order = list(reversed(order))
                for tag in order:
                    row = measure_profile(cfgs[tag], workers)
                    record(kind="scale", mode=mode, pair=pair, tag=tag, **row)

    assert inputs == input_digest(root)
    assert hashes == {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    assert aot_hash == sha256(wtime_aot.read_bytes()).hexdigest()
    record(inputs=inputs)


if __name__ == "__main__":
    main()
