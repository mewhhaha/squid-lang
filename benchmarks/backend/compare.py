"""Compare fresh builds of one project and require identical validated Wasm."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
from statistics import median
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def build(compiler, entry, output, workers):
    command = [
        compiler, "build-project", entry, output, "--std-root", ROOT / "std",
        "--prelude", ROOT / "std/prelude.sq", "--inference-budget", "100000000",
        "--frontend-workers", str(workers), "--semantic-workers", str(workers),
        "--runtime-index-checks", "--stack-mb", "1024", "--heap-mb", "1024",
        "--transport-mb", "512", "--profile",
    ]
    process = subprocess.run(command, stdout=subprocess.PIPE, text=True)
    if process.returncode:
        raise RuntimeError(f"{compiler} failed on {entry}\n{process.stdout}")
    stats = json.loads(process.stdout.splitlines()[-1])
    profile = stats["phase_profile"]
    subprocess.run(["wasm-validate", "--enable-all", output], check=True)
    return (output.read_bytes(), stats["emitted_functions"]), {
        "backend_us": profile["phases"]["backend"]["us"],
        "total_us": profile["total_us"],
        "peak_rss_kib": profile["peak_rss_kib"],
        "frontend_retries": profile["checking"]["parallel_retries"],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("entry", type=Path)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--workers", type=int, default=4, choices=range(1, 17))
    parser.add_argument("--samples", type=int, default=3)
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    compilers = [("baseline", args.baseline.resolve()), ("candidate", args.compiler.resolve())]
    runs = {label: [] for label, _ in compilers}
    reference = None
    with tempfile.TemporaryDirectory() as work:
        for i in range(args.samples):
            for label, compiler in compilers:
                output = Path(work) / f"{label}-{i}.wasm"
                result, row = build(compiler, args.entry.resolve(), output, args.workers)
                if reference is None:
                    reference = result
                if result != reference:
                    raise RuntimeError(f"{label} sample {i + 1} changed Wasm or function count")
                runs[label].append(row)
                print(json.dumps(dict(compiler=label, sample=i + 1, **row)), flush=True)
            compilers.reverse()
    wasm, functions = reference
    medians = {label: {k: median(r[k] for r in rows) for k in rows[0]} for label, rows in runs.items()}
    print(json.dumps(dict(functions=functions, wasm_bytes=len(wasm),
                          sha256=sha256(wasm).hexdigest(), medians=medians)))


if __name__ == "__main__":
    main()
