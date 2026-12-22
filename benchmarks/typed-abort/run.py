"""Compare two release compilers on identical inputs. Run from any directory."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
from statistics import median
import subprocess
import tempfile
from time import perf_counter_ns

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
STD = ROOT / "std"
SOURCES = {name: HERE / (name + ".sq") for name in (
    "ordinary", "mixed", "stateful", "checked", "result", "repeated", "repeated_result",
    "in_loop", "in_loop_result", "nested", "nested_result", "cleanup_result",
)}
SOURCES["cleanup"] = ROOT / "compiler-goose/tests/fixtures/handler_lifecycle.sq"


def output(*args):
    return subprocess.check_output(args, text=True, cwd=ROOT, timeout=600)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def inspect(wasm):
    # WABT disassembles instruction boundaries, including multi-byte operands.
    instructions = re.findall(r"^ [0-9a-f]+: [^|\n]+\|\s*(\S+.*)$",
                              output("wasm-objdump", "-d", wasm), re.M)
    assert instructions
    checks = sum(a.startswith("global.get ") and b.startswith("br_if ")
                 for a, b in zip(instructions, instructions[1:]))
    indirect = sum(op.startswith(("call_indirect ", "return_call_indirect ")) for op in instructions)
    return dict(bytes=wasm.stat().st_size, instructions=len(instructions), checks=checks,
                indirect=indirect, sha256=digest(wasm))


def trace(wasm, cost):
    text = output("wasm-interp", wasm, "--trace", "-r", "run", "-a", f"i32:{cost}")
    value = int(text.strip().split("=> i32:")[1])
    # Include the slow path and nested allocation helpers in runtime.stack.
    symbols = output("wasm-objdump", "-x", wasm)
    stack, = re.findall(r"func\[(\d+)\] <runtime\.stack>", symbols)
    stack_call = "| call $" + stack
    stack_depth = 0
    stack_calls = 0
    stack_steps = 0
    for line in text.splitlines():
        if not line.startswith("#"):
            continue
        depth = int(line[1:line.index(".")])
        if stack_depth and depth >= stack_depth:
            stack_steps += 1
        else:
            stack_depth = 0
        if line.endswith(stack_call):
            stack_depth = depth + 1
            stack_calls += 1
    return dict(steps=text.count("\n#"), indirect=text.count("call_indirect "),
                i32_loads=text.count("| i32.load "), stack_calls=stack_calls,
                stack_steps=stack_steps, value=value)


def measure(compilers, folder, rounds, repetitions, node_flags):
    stats = {}
    for name, source in SOURCES.items():
        paths = [folder / f"{name}-{tag}.wasm" for tag in ("base", "new")]
        times = [dict(compile_ms=[], compiler_us=[], emit_us=[]) for _ in paths]
        for i in range(-2, rounds):
            for j in (i % 2, 1 - i % 2):
                start = perf_counter_ns()
                report = output(compilers[j], "build-project", source, paths[j],
                                "--std-root", STD, "--prelude", STD / "prelude.sq")
                elapsed = (perf_counter_ns() - start) / 1e6
                if i >= 0:
                    data = json.loads(report)
                    times[j]["compile_ms"].append(elapsed)
                    times[j]["compiler_us"].append(data["total_us"])
                    times[j]["emit_us"].append(data["emit_us"])
        stats[name] = [dict(**inspect(path), **samples)
                       for path, samples in zip(paths, times)]
    timings = json.loads(output("node", *node_flags, HERE / "trace.mjs", folder,
                                str(rounds), str(repetitions), *SOURCES))
    for key, samples in timings.items():
        name, start = key.split("/")
        cost = int(start) + 1
        for tag, record, ns in zip(("base", "new"), stats[name], samples):
            record[start] = dict(**trace(folder / f"{name}-{tag}.wasm", cost), ns=ns)
        assert stats[name][0][start]["value"] == stats[name][1][start]["value"]
    return stats


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--rounds", type=int, default=30)
    parser.add_argument("--repetitions", type=int, default=100000)
    parser.add_argument("--default-tiering", action="store_true",
                        help="Allow V8 to start in its baseline compiler and tier up normally")
    parser.add_argument("--no-wasm-inlining", action="store_true",
                        help="Disable V8's own Wasm inliner to isolate compiler-side inlining")
    parser.add_argument("--json", type=Path)
    args = parser.parse_args()
    if args.rounds < 1 or args.repetitions < 1:
        parser.error("rounds and repetitions must be positive")
    compilers = [args.baseline.resolve(), args.compiler.resolve()]
    inputs = [*sorted(HERE.glob("*.sq")), SOURCES["cleanup"]]
    node_flags = []
    if not args.default_tiering:
        node_flags.append("--no-liftoff")
    if args.no_wasm_inlining:
        node_flags.append("--no-wasm-inlining")
    load = os.getloadavg()
    with tempfile.TemporaryDirectory() as tmp:
        stats = measure(compilers, Path(tmp), args.rounds, args.repetitions, node_flags)
    if args.json:
        report = dict(compilers=list(map(digest, compilers)), node=output("node", "-v").strip(),
                      node_flags=node_flags,
                      sources={str(path.relative_to(ROOT)): digest(path) for path in inputs},
                      wabt=output("wasm-interp", "--version").strip(),
                      load_before=load, load_after=os.getloadavg(),
                      rounds=args.rounds, repetitions=args.repetitions, cases=stats)
        args.json.write_text(json.dumps(report, indent=2) + "\n")
    print("case version bytes ops checks indirect compile_ms success_steps loads indirect ns abort_steps loads indirect ns")
    for name, versions in stats.items():
        for tag, v in zip(("base", "new"), versions):
            row = [name, tag, v["bytes"], v["instructions"], v["checks"], v["indirect"],
                   round(median(v["compile_ms"]), 3)]
            for start in ("1", "8"):
                if start in v:
                    row.extend([v[start]["steps"], v[start]["i32_loads"], v[start]["indirect"],
                                round(median(v[start]["ns"]), 2)])
            print(*row)


if __name__ == "__main__":
    main()
