"""Measure checked x64 wtime AOT on an append loop and verify every result."""
import argparse
import json
import os
from pathlib import Path
from statistics import median
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]

SOURCE = """io run (n: U32): U32 =>
  let out: #[U32] = Array.with_capacity (n * 4)
  for i in 0..n:
    out := self.extend #[i, n, i + 1, 2 * i]
  let sum = 0u32
  for x in out:
    sum := self + x
  return sum
"""


def build(compiler, source, exe):
    wasm, lib = exe.with_suffix(".wasm"), exe.with_suffix(".so")
    subprocess.run([compiler, "build-project", source, wasm, "--std-root", ROOT / "std",
                    "--prelude", ROOT / "std/prelude.sq"], stdout=subprocess.PIPE, check=True)
    subprocess.run([os.environ.get("WTIME_AOT_BIN", ROOT / "build/wtime-aot"),
                    wasm, "--backend", "x64", "--cdylib", "-o", lib], check=True)
    subprocess.run([os.environ.get("CC", "cc"), "-O2", HERE.parent / "frame-compaction/run.c",
                    lib, "-o", exe], check=True)
    return wasm.stat().st_size


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--pairs", type=int, default=9)
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("Expected a positive pair count")
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        source = folder / "extend.sq"
        source.write_text(SOURCE)
        binaries = [folder / "base", folder / "candidate"]
        sizes = [build(cc.resolve(), source, exe) for cc, exe
                 in zip((args.baseline, args.candidate), binaries)]
        for n in (256, 4096, 65536):
            samples = [[], []]
            for i in range(args.pairs):
                for side in ((0, 1) if i % 2 == 0 else (1, 0)):
                    text = subprocess.check_output([binaries[side], str(n)], text=True, timeout=30)
                    trap, result, *metrics = map(int, text.split())
                    if trap or result != (3 * n * n - n) & 0xffffffff:
                        raise RuntimeError((side, n, text))
                    samples[side].append(metrics)
            labels = ("pages", "cold_peak_kib", "cold_ns", "warm_ns")
            results = [dict(zip(labels, map(median, zip(*runs)))) for runs in samples]
            print(json.dumps(dict(n=n, pairs=args.pairs, wasm_bytes=sizes, baseline=results[0],
                                  candidate=results[1], samples=samples)))


if __name__ == "__main__":
    main()
