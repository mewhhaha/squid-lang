"""Measure repeated disjoint writes with a previous and a candidate compiler."""
import csv
import hashlib
from itertools import combinations, product
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
BEFORE, AFTER = [Path(arg).resolve() for arg in sys.argv[1:3]]
STD = ["--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq"]


def source(size, variant):
    lines = ["    let head = &xs[0..SIZE]", "    xs[SIZE] := i + 1", "    xs[NEXT] := i + 2"]
    if variant == "copy":
        lines[0] = "    let snapshot = xs.copy\n    let head = &snapshot[0..SIZE]"
    if variant == "reordered":
        lines.append(lines.pop(0))
    body = "\n".join(lines)
    return f"""io run (n: U32): U32 =>
  let xs: #[{size + 2}; U32] = Array.create {size + 2} n
  let sum = 0u32
  for i in 0..n:
    xs[0] := i
{body}
    if head.length < SIZE: return 0
    sum := self + head[0] + head[{size - 1}] + xs[SIZE] + xs[NEXT]
  return sum
""".replace("SIZE", str(size)).replace("NEXT", str(size + 1))


def runtime(work):
    print("elements,round,copy_us,reordered_us,borrow_us")
    for size in (8, 256, 4096):
        paths = []
        for variant in ("copy", "reordered", "borrow"):
            entry = work / f"{variant}.sq"
            entry.write_text(source(size, variant))
            out = entry.with_suffix(".wasm")
            args = ["build-project", entry, out, *STD, "--require-index-proofs"]
            old = subprocess.run([BEFORE, *args], capture_output=True)
            if variant == "borrow":
                assert old.returncode and b"aliased_update" in old.stdout
                subprocess.run([AFTER, *args], check=True, stdout=subprocess.DEVNULL)
            else:
                assert old.returncode == 0, old.stdout
                previous = out.read_bytes()
                subprocess.run([AFTER, *args], check=True, stdout=subprocess.DEVNULL)
                assert previous == out.read_bytes()
            paths.append(out)
            print(size, variant, out.stat().st_size, "bytes", file=sys.stderr)
        command = ["node", "--no-liftoff", HERE / "run.mjs", *paths]
        if "--wtime" in sys.argv:
            runner = work / "run"
            subprocess.run(["clang", "-O2", HERE / "run.c", "-ldl", "-o", runner], check=True)
            command = [runner]
            for path in paths:
                lib = path.with_suffix(".so")
                subprocess.run([ROOT / "build/wtime-aot", path, "--cdylib", "--backend", "x64",
                                "-o", lib], check=True, stdout=subprocess.DEVNULL)
                command.append(lib)
        results = subprocess.check_output(command, text=True)
        for row in results.splitlines():
            print(f"{size},{row}")


def verify_ranges(work):
    """Try every nonempty view of four elements and every pair of indexed writes."""
    path = work / "range.sq"
    wasm = path.with_suffix(".wasm")
    passed = rejected = 0
    for start, end in combinations(range(5), 2):
        for i, j in product(range(4), repeat=2):
            path.write_text(f"""io run (n: U32): U32 =>
  let xs = #[n, 2, 3, 4]
  let view = &xs[{start}..{end}]
  xs[{i}] := 5
  xs[{j}] := 6
  if view.length == 0: return 0
  return view[0] + xs[0] + xs[1] + xs[2] + xs[3]
""")
            result = subprocess.run([AFTER, "build-project", path, wasm, *STD, "--explain-proofs"],
                                    capture_output=True)
            if start <= i < end or start <= j < end:
                assert result.returncode and json.loads(result.stdout.splitlines()[0])["code"] == "aliased_update"
                rejected += 1
                continue
            assert result.returncode == 0, result.stdout[:500]
            xs = [1, 2, 3, 4]
            xs[i], xs[j] = 5, 6
            run = """const mod = new WebAssembly.Module(require("fs").readFileSync(process.argv[1]))
                     console.log(new WebAssembly.Instance(mod).exports.run(1))"""
            assert int(subprocess.check_output(["node", "-e", run, wasm])) == sum(xs) + start + 1
            passed += 1
    print(f"{passed} executed, {rejected} rejected")


def fresh():
    sys.path.insert(0, str(ROOT))
    from scripts.integration.project_client import ProjectClient

    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["entry", "round", "first", "before_us", "after_us", "wasm_sha256"])
    for name, repo, file in [
        ("lighting", "ink", "examples/d2_lighting.sq"),
        ("citadel", "pen/examples/citadel", "src/main.sq"),
    ]:
        root = ROOT.parent / repo
        config = json.loads((root / "pen.json").read_text())["compiler"]["settings"]
        assets = None
        if "nativeAssets" in config:
            assets = {"roots": [root / path for path in config["nativeAssets"]["roots"]]}
        options = dict(entry=root / file, prelude=ROOT / "std/prelude.sq", std_root=ROOT / "std",
                       imports={k: (root / v).resolve() for k, v in config["imports"].items()},
                       native_assets=assets, inference_budget=config["inferenceBudget"],
                       runtime_index_checks=True, frontend_workers=4, semantic_workers=4)
        hashes = set()
        for pair in range(-1, 16):
            order = [BEFORE, AFTER]
            if pair % 2:
                order.reverse()
            times = {}
            for cc in order:
                start = time.perf_counter_ns()
                with ProjectClient(executable=cc, **options) as client:
                    result = client.build()
                    times[cc] = (time.perf_counter_ns() - start) // 1000
                assert result.success, result.diagnostics[:1]
                hashes.add(hashlib.sha256(result.wasm).hexdigest())
                assert len(hashes) == 1
            if pair >= 0:
                first = "before"
                if order[0] == AFTER:
                    first = "after"
                writer.writerow([name, pair, first, times[BEFORE], times[AFTER], next(iter(hashes))])
                sys.stdout.flush()


if "--fresh" in sys.argv:
    fresh()
else:
    with tempfile.TemporaryDirectory() as directory:
        if "--verify" in sys.argv:
            verify_ranges(Path(directory))
        else:
            runtime(Path(directory))
