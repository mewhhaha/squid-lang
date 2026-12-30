"""Alternate identical sources on two release compilers, checked wtime x64 and V8."""
import argparse
import json
import os
from pathlib import Path
from statistics import median
import subprocess
import tempfile
from time import perf_counter_ns

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
NODE = """
const fs = require("node:fs");
const bytes = fs.readFileSync(process.argv[1]);
const guest = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
const n = Number(process.argv[2]);
const run = () => guest.run(n) >>> 0;
const start = process.hrtime.bigint();
const result = run();
const cold = Number(process.hrtime.bigint() - start);
const peak = process.resourceUsage().maxRSS;
const warm = process.hrtime.bigint();
for (let i = 0; i < 8; ++i) {
  guest["squid:finish_invocation"]();
  if (run() !== result) throw Error("warm result changed");
}
const elapsed = Number(process.hrtime.bigint() - warm);
console.log(0, result, guest["squid:memory"].buffer.byteLength / 65536,
            peak, cold, Math.round(elapsed / 8));
"""


def alternate(pairs):
    for i in range(pairs):
        yield i % 2
        yield 1 - i % 2


def game_builds(compilers, pairs, work):
    games = ROOT / "website/src/games"
    for name in ("tide", "blocks", "drive"):
        entry = games / ("tide.sq" if name == "tide" else name + "/main.sq")
        extra = ["--transport-mb", "16"] if name == "drive" else []
        samples = [[], []]
        wasm = work / (name + ".wasm")
        reference = None
        for side in alternate(pairs):
            start = perf_counter_ns()
            subprocess.run([compilers[side], "build", entry, wasm, "--std-root", ROOT / "std",
                            "--prelude", ROOT / "std/prelude.sq", *extra], check=True, stdout=subprocess.PIPE)
            samples[side].append(perf_counter_ns() - start)
            if reference is None:
                reference = wasm.read_bytes()
            elif wasm.read_bytes() != reference:
                raise RuntimeError(f"{name} Wasm changed")
        print(json.dumps(dict(case=name, pairs=pairs, wasm_bytes=len(reference),
                              compile_ns=list(map(median, samples)), samples=samples)), flush=True)


def compare(compilers, pairs, path, work, n):
    # The shared native runner calls an export named run.
    source = work / "run.sq"
    source.write_text(path.read_text().replace("io " + path.stem, "io run", 1))
    binaries = [work / "base", work / "candidate"]
    modules = [exe.with_suffix(".wasm") for exe in binaries]
    compile_ns = [[], []]
    for side in alternate(pairs):
        start = perf_counter_ns()
        subprocess.run([compilers[side], "build-project", source, modules[side],
                        "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq",
                        "--runtime-index-checks"], check=True, stdout=subprocess.PIPE)
        compile_ns[side].append(perf_counter_ns() - start)
    for wasm, exe in zip(modules, binaries):
        lib = exe.with_suffix(".so")
        subprocess.run([os.environ.get("WTIME_AOT_BIN", ROOT / "build/wtime-aot"),
                        wasm, "--backend", "x64", "--cdylib", "-o", lib], check=True)
        subprocess.run([os.environ.get("CC", "cc"), "-O2", HERE.parent / "frame-compaction/run.c",
                        lib, "-o", exe], check=True)
    if path.stem == "mapped_sum":
        expected = 2 * (n * (n - 1) * (2 * n - 1) // 6 + n * n) & 0xffffffff
    else:
        expected = sum(((i * 1664525 + 1013904223) & 7) < 3 for i in range(n))
    # Scalar exports keep memory private. Expose memory zero for V8
    # measurement only, keeping the original binaries for size and AOT.
    observed = []
    for wasm in modules:
        wat = subprocess.check_output(["wasm2wat", wasm], text=True)
        target = wasm.with_suffix(".observed.wasm")
        text = wat.rstrip()[:-1] + '(export "squid:memory" (memory 0)))'
        subprocess.run(["wat2wasm", "-", "-o", target], input=text, text=True, check=True)
        observed.append(target)
    for engine in ("wtime", "node"):
        samples = [[], []]
        for side in alternate(pairs):
            command = ([binaries[side]] if engine == "wtime" else
                       ["node", "--no-liftoff", "--no-wasm-lazy-compilation", "-e", NODE, observed[side]])
            text = subprocess.check_output([*command, str(n)], text=True, timeout=30)
            trap, result, *metrics = map(int, text.split())
            if trap or result != expected:
                raise RuntimeError((side, path, expected, text))
            samples[side].append(metrics)
        labels = ("pages", "cold_peak_kib", "cold_ns", "warm_ns")
        results = [dict(zip(labels, map(median, zip(*runs)))) for runs in samples]
        ratios = [a[-1] / b[-1] for a, b in zip(*samples)]
        print(json.dumps(dict(case=path.stem, engine=engine, n=n, pairs=pairs,
                              wasm_bytes=[w.stat().st_size for w in modules],
                              compile_ns=list(map(median, compile_ns)), speedup=median(ratios),
                              wins=sum(r > 1 for r in ratios), baseline=results[0],
                              candidate=results[1], samples=samples)), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--pairs", type=int, default=15)
    parser.add_argument("--n", type=int, default=65536)
    parser.add_argument("--games", action="store_true", help="time fresh game builds instead")
    args = parser.parse_args()
    if args.pairs < 1 or not 0 <= args.n <= 0xffffffff:
        parser.error("Expected positive pairs and a U32 input")
    with tempfile.TemporaryDirectory() as tmp:
        compilers = [args.baseline.resolve(), args.candidate.resolve()]
        if args.games:
            game_builds(compilers, args.pairs, Path(tmp))
        else:
            for name in ("mapped_sum", "filtered_count"):
                compare(compilers, args.pairs, HERE / (name + ".sq"), Path(tmp), args.n)
