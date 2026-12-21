"""Measure checked and proven calls through nested record paths."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
RUNNERS = HERE.parent / "2026-12-21-disjoint"
OLD, NEW = map(Path, sys.argv[1:3])


def source(depth, body):
    values = "Array.create n n"
    ty = "#[U32]"
    for _ in range(depth - 1):
        values = "{ part: " + values + " }"
        ty = "{ part: " + ty + " }"
    values = "{ part: " + values + ", tag: 0u32 }"
    ty = "{ part: " + ty + ", tag: U32 }"
    path = ".part" * depth
    if body == "argument":
        return f"""type World = {ty}
func first (world: World): U32 => world{path}[0]
func forward (world: World): U32 => first world
io run (n: U32): U32 =>
  let state = {values}
  if state{path}.length == 0: return 0
  let sum = 0u32
  for i in 0..n:
    sum := self + forward state + 3 * i + 3
  return sum
"""
    return f"""type World = {ty}
func edit (world: own World) -> (n: U32) =>
  world.tag := n
  return world
io run (n: U32): U32 =>
  let state = {values}
  let size = state{path}.length
  let next = edit state 3
  let sum = 0u32
  for i in 0..size:
    sum := self + next{path}[i] + 3 * i + next.tag
  return sum
"""


def build(tmp, depth, body, variant):
    src = tmp / "loop.sq"
    wasm = tmp / (variant + ".wasm")
    compiler = NEW
    if variant == "before":
        compiler = OLD
    if variant == "control":
        depth = 2
    src.write_text(source(depth, body))
    args = [compiler, "build-project", src, wasm, "--std-root", ROOT / "std",
            "--prelude", ROOT / "std/prelude.sq", "--report-alloc"]
    strict = subprocess.run([*args, "--require-index-proofs"], capture_output=True)
    if variant == "before":
        assert strict.returncode and json.loads(strict.stdout.splitlines()[0])["code"] == "index_proof_required"
    else:
        assert strict.returncode == 0, strict.stdout[:500]
        proven = wasm.read_bytes()
    checked = subprocess.run([*args, "--runtime-index-checks"], capture_output=True, check=True)
    if variant != "before":
        assert wasm.read_bytes() == proven
    totals = next(line for line in checked.stderr.decode().splitlines() if line.startswith("opt-totals:"))
    print(variant, wasm.stat().st_size, totals, file=sys.stderr)
    return wasm


def benchmark(tmp):
    runner = tmp / "run"
    subprocess.run(["clang", "-O2", RUNNERS / "run.c", "-ldl", "-o", runner], check=True)
    print("engine,workload,depth,round,before_us,after_us,two_fields_us")
    for name in ("argument", "result"):
        for depth in (3, 12):
            print(name, depth, file=sys.stderr)
            paths = [build(tmp, depth, name, v) for v in ("before", "after", "control")]
            assert paths[1].read_bytes() == paths[2].read_bytes()
            assert (paths[0].read_bytes() == paths[1].read_bytes()) == (name == "argument")
            libs = []
            for wasm in paths:
                lib = wasm.with_suffix(".so")
                subprocess.run([ROOT / "build/wtime-aot", wasm, "--cdylib", "--backend", "x64",
                                "-o", lib], check=True, stdout=subprocess.DEVNULL)
                libs.append(lib)
            for engine, cmd in [("wtime", [runner, *libs]),
                                ("tiered", ["node", RUNNERS / "run.mjs", *paths]),
                                ("node", ["node", "--no-liftoff", RUNNERS / "run.mjs", *paths])]:
                for line in subprocess.check_output(cmd, text=True).splitlines():
                    print(f"{engine},{name},{depth},{line}")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as work:
        benchmark(Path(work))
