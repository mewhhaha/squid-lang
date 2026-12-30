"""Fresh Linux x64 processes, checked wtime AOT. See README.md."""
import argparse
import json
import os
from pathlib import Path
from statistics import median
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
COMPILER = ROOT / "compiler-goose/build/squidc-goose"


def program(words=4096, parts=1, result=1, heap=False, region=False):
    sizes = [words // parts + (i < words % parts) for i in range(parts)]
    lines = ["@[noinline]", "func read (xs: #[U32]) -> (i: U32): U32 => xs.at i",
             "@[noinline]", "func helper (i: U32): #[U32] =>" + (" region:" if region else "")]
    for j, size in enumerate(sizes):
        lines.append(f"  let tmp{j} = @array.fill {size} i")
    expr = " + ".join(f"(read tmp{j} (i % {size}))" for j, size in enumerate(sizes))
    if heap:
        lines += ["  let out: #[U32] = #[]", f"  out := self.push ({expr})", "  return out"]
    elif result == 1:
        lines.append(f"  return #[{expr}]")
    else:
        lines.append(f"  return @array.fill {result} ({expr})")
    return "\n".join(lines) + """

io run (n: U32): U32 =>
  let rows: #[#[U32]] = Array.with_capacity n
  for i in 0..n:
    let row = helper i
    rows := rows.push row
  let sum = 0u32
  for row in rows:
    sum := self + (read row 0)
  return sum
"""


def build(compiler, source, output, budget):
    entry = output.with_suffix(".sq")
    entry.write_text(source)
    cmd = [compiler, "build-project", entry, output, "--std-root", ROOT / "std",
           "--prelude", ROOT / "std/prelude.sq", "--runtime-index-checks"]
    if budget:
        cmd += ["--stack-mb", "1", "--heap-mb", "1"]
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=90)
    if proc.returncode:
        raise RuntimeError(proc.stdout + proc.stderr)


def executable(folder, name, compiler, config, budget):
    wasm = folder / f"{name}.wasm"
    build(compiler, program(**config), wasm, budget)
    lib = wasm.with_suffix(".so")
    exe = wasm.with_suffix("")
    subprocess.run([os.environ.get("WTIME_AOT_BIN", ROOT / "build/wtime-aot"),
                    wasm, "--backend", "x64", "--cdylib", "-o", lib], check=True)
    subprocess.run([os.environ.get("CC", "cc"), "-O2", HERE / "run.c", lib, "-o", exe], check=True)
    return exe


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--compiler", type=Path, default=COMPILER)
    parser.add_argument("--samples", type=int, default=9)
    parser.add_argument("--rows", type=int, default=1024)
    args = parser.parse_args()
    if args.samples < 1 or not 1 <= args.rows <= 1024:
        parser.error("use positive samples and 1..1024 rows")
    cases = {"issue": {}, "small": dict(words=128), "below": dict(words=1023),
             "threshold": dict(words=1024), "large": dict(words=16384),
             "six": dict(parts=6), "seven": dict(parts=7),
             "limit": dict(result=64), "over": dict(result=65),
             "heap": dict(heap=True), "tight": {}}
    with tempfile.TemporaryDirectory() as tmp:
        for case, config in cases.items():
            variants = [("base", args.baseline, config), ("candidate", args.compiler, config)]
            if case in ("issue", "tight"):
                variants.append(("region", args.compiler, dict(region=True)))
            runs = [executable(Path(tmp), name, cc, cfg, case == "tight") for name, cc, cfg in variants]
            expected = (args.rows * (args.rows - 1) // 2 * config.get("parts", 1)) & 0xffffffff
            samples = {name: [] for name, _, _ in variants}
            for r in range(args.samples):
                for i in range(len(runs)):
                    j = (r + i) % len(runs)
                    name = variants[j][0]
                    line = subprocess.check_output([runs[j], str(args.rows)], text=True)
                    trap, result, pages, peak, ns, warm = map(int, line.split())
                    if trap:
                        if case != "tight" or name != "base" or trap != 1:
                            raise RuntimeError((case, name, trap))
                    elif result != expected:
                        raise ValueError((case, name, result, expected))
                    samples[name].append([trap, result, pages, peak, ns, warm])
            for name, rows in samples.items():
                if len({tuple(row[:3]) for row in rows}) != 1:
                    raise RuntimeError((case, name, rows))
                trap, result, pages = rows[0][:3]
                size = (Path(tmp) / f"{name}.wasm").stat().st_size
                print(json.dumps(dict(case=case, variant=name, rows=args.rows, trap=trap, wasm_bytes=size,
                                      checksum=None if trap else result, pages=pages,
                                      peak_kib=median(row[3] for row in rows),
                                      cpu_ns=median(row[4] for row in rows),
                                      warm_ns=None if trap else median(row[5] for row in rows),
                                      samples=rows)), flush=True)


if __name__ == "__main__":
    main()
