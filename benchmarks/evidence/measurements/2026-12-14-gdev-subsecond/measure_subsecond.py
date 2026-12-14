"""Measure cold Gdev builds across 0.11.1, 0.12.1, and the December 14 development build.

Covers:
1. 8-worker cold builds (source-only for 0.11.1/0.12.1/candidate, plus verified
   std+Ink library mode for 0.12.1/candidate), with hardware user instruction
   counters, process-tree CPU time, elapsed time, Wasm size, and checker profiles.
2. End-to-end 8-worker Gdev compilation through wtime-aot (--blot-cdylib --backend x64)
   for 0.12.1 vs candidate.
3. 1-worker cold builds for 0.12.1 vs candidate, capturing serial wall time,
   instructions, phase times, and import request counts.
"""
import argparse
from hashlib import sha256
from pathlib import Path
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
from time import monotonic_ns

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-13-gdev-sharing")
from sharing import config, digest, library_cases, measure, ProjectClient, record

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-13-gdev-methods")
from instructions import compiler_counter
from cold import total_cpu


def profile_mode(cfg, bundle, workers=8):
    with ProjectClient(**cfg, frontend_workers=workers, profile_backend=True,
                       dependencies=str(bundle[0]) if bundle else None,
                       startup_timeout_ms=180000) as client:
        result = client.build(timeout_ms=180000)
    assert result.success and result.wasm, result.diagnostics
    stats = result.stats
    assert not stats.get("artifactHit")
    assert stats["cachedModules"] == (bundle[1] if bundle else 0)
    checking = stats["phaseProfile"]["checking"]
    if workers > 1:
        assert checking["parallel_worker_jobs"] == stats["freshModules"]
        assert checking["parallel_retries"] == 0
    out = dict(
        workers=workers,
        fresh=stats["freshModules"],
        cached=stats["cachedModules"],
        wasm_bytes=len(result.wasm),
        types=checking["type_nodes"],
        requests=checking["import_requests"],
        added=checking["normalization"]["import_nodes_added"],
        visited=checking["normalization"]["import_depth_entries"],
        reply_bytes=checking["parallel_worker_reply_bytes"],
    )
    if "phases" in stats:
        out["phases"] = stats["phases"]
    return out


def measure_with_size(cfg, bundle, wasm_path):
    with compiler_counter() as counter:
        cpu = total_cpu()
        start = monotonic_ns()
        with ProjectClient(**cfg, frontend_workers=8, profile_backend=False,
                           dependencies=str(bundle[0]) if bundle else None,
                           startup_timeout_ms=180000) as client:
            opened = monotonic_ns()
            startup, = struct.unpack("Q", counter.read(8))
            result = client.build(timeout_ms=180000)
            end = monotonic_ns()
        elapsed_cpu = total_cpu() - cpu
        instructions, = struct.unpack("Q", counter.read(8))
    assert result.success and result.wasm, result.diagnostics
    stats = result.stats
    assert not stats.get("artifactHit") and not stats["sourceLoad"]["reusedSyntaxModules"]
    assert stats["cachedModules"] == (bundle[1] if bundle else 0), stats["cachedModules"]
    assert stats["freshModules"] + stats["cachedModules"] == 341
    if wasm_path is not None:
        wasm_path.write_bytes(result.wasm)
        subprocess.run(["wasm-validate", "--enable-all", wasm_path], check=True)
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


def measure_serial(cfg, bundle, wasm_path):
    with compiler_counter() as counter:
        cpu = total_cpu()
        start = monotonic_ns()
        with ProjectClient(**cfg, frontend_workers=1, profile_backend=False,
                           dependencies=str(bundle[0]) if bundle else None,
                           startup_timeout_ms=180000) as client:
            result = client.build(timeout_ms=180000)
            end = monotonic_ns()
        elapsed_cpu = total_cpu() - cpu
        instructions, = struct.unpack("Q", counter.read(8))
    assert result.success and result.wasm, result.diagnostics
    stats = result.stats
    assert not stats.get("artifactHit") and not stats["sourceLoad"]["reusedSyntaxModules"]
    assert stats["freshModules"] + stats["cachedModules"] == 341
    if wasm_path is not None:
        wasm_path.write_bytes(result.wasm)
        subprocess.run(["wasm-validate", "--enable-all", wasm_path], check=True)
    return dict(
        ms=round((end - start) / 1e6, 3),
        cpu_ms=round(elapsed_cpu * 1000, 3),
        instructions=instructions,
        wasm_bytes=len(result.wasm),
        wasm=sha256(result.wasm).hexdigest(),
        fresh=stats["freshModules"],
        cached=stats["cachedModules"],
    )


def measure_e2e(cfg, wtime_aot, tmp_dir, tag, pair):
    wasm_path = Path(tmp_dir) / f"e2e_{tag}_{pair}.wasm"
    so_path = Path(tmp_dir) / f"e2e_{tag}_{pair}.so"
    t0 = monotonic_ns()
    with ProjectClient(**cfg, frontend_workers=8, profile_backend=False,
                       startup_timeout_ms=180000) as client:
        result = client.build(timeout_ms=180000)
    t1 = monotonic_ns()
    assert result.success and result.wasm, result.diagnostics
    wasm_path.write_bytes(result.wasm)
    t2 = monotonic_ns()
    run = subprocess.run(
        [str(wtime_aot), str(wasm_path), "-o", str(so_path), "--blot-cdylib", "--backend", "x64"],
        capture_output=True, text=True, check=True,
    )
    t3 = monotonic_ns()
    so_bytes = so_path.stat().st_size
    assert so_bytes > 0, run.stderr
    wasm_path.unlink(missing_ok=True)
    so_path.unlink(missing_ok=True)
    squid_ms = (t1 - t0) / 1e6
    aot_ms = (t3 - t2) / 1e6
    return dict(
        squid_ms=round(squid_ms, 3),
        aot_ms=round(aot_ms, 3),
        total_ms=round(squid_ms + aot_ms, 3),
        wasm_bytes=len(result.wasm),
        so_bytes=so_bytes,
        wasm=sha256(result.wasm).hexdigest(),
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("v0111", type=Path, help="published 0.11.1 bin/squidc")
    parser.add_argument("v0121", type=Path, help="local release build of 0.12.1 (44ff69a8)")
    parser.add_argument("cand", type=Path, help="December 14 candidate release build")
    parser.add_argument("--wtime-aot", type=Path, default=Path("../pen/target/release/wtime-aot"))
    parser.add_argument("--root", type=Path, default=Path(".."))
    parser.add_argument("--pairs", type=int, default=20)
    parser.add_argument("--e2e-pairs", type=int, default=10)
    parser.add_argument("--serial-pairs", type=int, default=5)
    parser.add_argument("--profiles", type=int, default=3)
    args = parser.parse_args()

    binaries = dict(v0111=args.v0111, v0121=args.v0121, cand=args.cand)
    inputs = digest(args.root)
    hashes = {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    aot_hash = sha256(args.wtime_aot.read_bytes()).hexdigest()
    record(inputs=inputs, binaries=hashes, wtime_aot=aot_hash)

    with TemporaryDirectory() as tmp:
        cases = {tag: (config(args.root, compiler), None) for tag, compiler in binaries.items()}
        cases.update(library_cases(args.root, dict(v0121_lib=args.v0121, cand_lib=args.cand), tmp))

        # 8-worker checker profiles
        for sample in range(args.profiles):
            for tag in cases:
                record(sample=sample, tag=tag, **profile_mode(*cases[tag], workers=8))

        # 20 rotated/alternating 8-worker pairs
        for pair in range(args.pairs):
            order = list(cases)
            index = (pair // 2) % len(order)
            order = order[index:] + order[:index]
            for tag in order[::(-1 if pair % 2 else 1)]:
                wasm = Path(tmp) / f"{tag}.wasm" if pair == 0 else None
                row = measure_with_size(*cases[tag], wasm)
                record(pair=pair, tag=tag, **row)

        # 10 alternating end-to-end pairs (squidc + wtime-aot)
        e2e_tags = ("v0121", "cand")
        for pair in range(args.e2e_pairs):
            for tag in e2e_tags[::(-1 if pair % 2 else 1)]:
                row = measure_e2e(cases[tag][0], args.wtime_aot, tmp, tag, pair)
                record(e2e_pair=pair, tag=tag, **row)

        # 1-worker profiles & 5 alternating serial pairs
        serial_tags = ("v0121", "cand")
        for tag in serial_tags:
            record(serial_profile=0, tag=tag, **profile_mode(*cases[tag], workers=1))
        for pair in range(args.serial_pairs):
            for tag in serial_tags[::(-1 if pair % 2 else 1)]:
                wasm = Path(tmp) / f"serial_{tag}.wasm" if pair == 0 else None
                row = measure_serial(*cases[tag], wasm)
                record(serial_pair=pair, tag=tag, **row)

        # Validate 1-worker library output on candidate
        cand_lib_serial = measure_serial(*cases["cand_lib"], Path(tmp) / "serial_cand_lib.wasm")
        record(serial_lib_check=True, tag="cand_lib", **cand_lib_serial)

    assert inputs == digest(args.root)
    assert hashes == {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    assert aot_hash == sha256(args.wtime_aot.read_bytes()).hexdigest()
    record(inputs=inputs)


if __name__ == "__main__":
    main()
