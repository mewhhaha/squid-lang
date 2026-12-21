"""Measure the 32-field cross-function proof limit and local alternatives."""
import csv
from itertools import permutations
import json
from pathlib import Path
from statistics import median
import subprocess
import sys
import tempfile
from time import perf_counter_ns

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
RUNNERS = HERE.parent / "2026-12-21-disjoint"
ORDERS = list(permutations(range(3)))
VARIANTS = ["cross32", "cross33", "local33"]


def source(case, variant):
    depth = 33
    if variant in ("cross32", "alias"):
        depth = 32
    path = ".part" * depth
    ty, value = "#[U32]", "Array.create n n"
    if case == "result":
        ty, value = "&[U32]", "&xs[..]"
    for _ in range(depth - 1):
        ty = "{ part: " + ty + " }"
        value = "{ part: " + value + " }"
    header = f"type World = {{ part: {ty}, tag: U32 }}\n"
    state = f"let state = {{ part: {value}, tag: 0u32 }}"
    if case == "argument":
        guard = f"  if state{path}.length == 0: return 0\n"
        first = f"  return world{path}[0]"
        if variant == "alias":
            state = f"let outer = {{ top: {{ part: {value}, tag: 0u32 }} }}\n  let state = outer.top"
        if variant == "local33":
            first = guard.replace("state", "world") + first
            guard = ""
        if variant == "invalid":
            guard = "  if n == 0: return forward state\n"
        return header + f"""func first (world: World): U32 =>
{first}
func forward (world: World): U32 => first world
io run (n: U32): U32 =>
  {state}
{guard}  let sum = 0u32
  for i in 0..n:
    sum := self + forward state + 3 * i + 3
  return sum
"""
    edit = "let next = edit state 3"
    setup = f"let size = state{path}.length\n  {edit}"
    if variant == "local33":
        setup = f"{edit}\n  let size = next{path}.length"
    if variant == "invalid":
        setup = f"let size = state{path}.length + 1\n  {edit}"
    return header + f"""func edit (world: World) -> (n: U32) =>
  world.tag := n
  return world
io run (n: U32): U32 =>
  let xs = Array.create n n
  {state}
  {setup}
  let sum = 0u32
  for i in 0..size:
    sum := self + next{path}[i] + 3 * i + next.tag
  return sum
"""


def build(compiler, src, strict=False, reject=False):
    args = [compiler, "build-project", src, src.with_suffix(".wasm"),
            "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq"]
    if strict:
        args.append("--require-index-proofs")
    else:
        args.append("--runtime-index-checks")
    start = perf_counter_ns()
    proc = subprocess.run(args, capture_output=True)
    elapsed = (perf_counter_ns() - start) // 1000
    if reject:
        assert proc.returncode == 1, proc.stdout[:300]
        assert json.loads(proc.stdout.splitlines()[0])["code"] == "index_proof_required"
    else:
        assert proc.returncode == 0, proc.stdout[:300]
    return elapsed


def verify(compiler, tmp, case):
    files = []
    for variant in [*VARIANTS, "invalid"]:
        src = tmp / f"{variant}.sq"
        src.write_text(source(case, variant))
        wasm = src.with_suffix(".wasm")
        reject = variant in ("cross33", "invalid")
        build(compiler, src, strict=True, reject=reject)
        if not reject:
            proven = wasm.read_bytes()
        build(compiler, src)
        if not reject:
            assert wasm.read_bytes() == proven
        if variant == "invalid":
            run = subprocess.run([ROOT / "build/squid", "run", wasm, "run", "0"], capture_output=True)
            assert run.returncode == 3 and b"unreachable" in run.stderr + run.stdout
            continue
        print(case, variant, wasm.stat().st_size, "bytes", file=sys.stderr)
        files.append(src)
    modules = [src.with_suffix(".wasm") for src in files]
    if case == "argument":
        alias = tmp / "alias.sq"
        alias.write_text(source(case, "alias"))
        build(compiler, alias, strict=True)
        assert modules[0].read_bytes() == modules[1].read_bytes() == alias.with_suffix(".wasm").read_bytes()
    else:
        # View bounds checks do not appear in the array allocation counters.
        wat = [subprocess.check_output(["wasm2wat", path], text=True) for path in modules]
        assert wat[1].count("i32.ge_u") == wat[0].count("i32.ge_u") + 1
        assert wat[1].count("unreachable") == wat[0].count("unreachable") + 1
        assert wat[2].count("i32.ge_u") == wat[0].count("i32.ge_u")
    return files


def summarize(rows):
    # Compare guests within each timed round before combining rounds.
    values = [median(column) for column in zip(*rows)]
    for old, new in [(0, 1), (1, 2)]:
        values.append(median(100 * (r[new] / r[old] - 1) for r in rows))
    return [round(v, 5) for v in values]


def measure(compiler, tmp, writer):
    runner = tmp / "run"
    subprocess.run(["clang", "-O2", RUNNERS / "run.c", "-ldl", "-o", runner], check=True)
    writer.writerow(["case", "engine", "batch", *[v + "_us" for v in VARIANTS],
                     "cross33_vs_cross32_pct", "local33_vs_cross33_pct"])
    for case in ("argument", "result"):
        files = verify(compiler, tmp, case)
        modules = [src.with_suffix(".wasm") for src in files]
        libs = [src.with_suffix(".so") for src in files]
        for wasm, lib in zip(modules, libs):
            subprocess.run([ROOT / "build/wtime-aot", wasm, "--cdylib", "--backend", "x64",
                            "-o", lib], stdout=subprocess.DEVNULL, check=True)
        for batch in range(60):
            order = ORDERS[batch % len(ORDERS)]
            elapsed = [0] * 3
            for i in order:
                elapsed[i] = build(compiler, files[i])
            writer.writerow([case, "compile", batch, *summarize([elapsed])])
            for engine, command, guests in [
                ("wtime", [runner], libs),
                ("node", ["node", RUNNERS / "run.mjs"], modules),
                ("no-liftoff", ["node", "--no-liftoff", RUNNERS / "run.mjs"], modules),
            ]:
                args = [*command, *(guests[i] for i in order)]
                lines = subprocess.check_output(args, text=True).splitlines()
                assert len(lines) == 30
                rows = []
                for line in lines:
                    _, *times = line.split(",")
                    for i, t in zip(order, times, strict=True):
                        elapsed[i] = float(t)
                    rows.append(elapsed.copy())
                writer.writerow([case, engine, batch, *summarize(rows)])


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as work:
        measure(Path(sys.argv[1]).resolve(), Path(work), csv.writer(sys.stdout, lineterminator="\n"))
