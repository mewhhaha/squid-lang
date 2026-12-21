"""Variable-length slice and two guarded writes. Use the existing checksum runners."""
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
RUNNERS = HERE.parent / "2026-12-21-disjoint"
ROOT = HERE.parents[3]
OLD, NEW = map(Path, sys.argv[1:3])


def source(size, variant):
    read = "let head = &xs[..end]"
    writes = ["xs[j] := i + 1", "xs[k] := i + 2"]
    statements = [read, *writes]
    if variant == "copy":
        statements = ["let old = xs.copy", "let head = &old[..end]", *writes]
    if variant == "reordered":
        statements = [*writes, read]
    body = "\n    ".join(statements)
    return f"""io run (n: U32): U32 =>
  let xs: #[{size + 4}; U32] = Array.create {size + 4} n
  let sum = 0u32
  for i in 0..n:
    xs[0] := i
    let end = {size} + (i & 1)
    let j = {size + 1} + (i & 1)
    let k = j + 1
    if end > j or end > k or j >= xs.length or k >= xs.length: return 0
    {body}
    if head.length < {size}: return 0
    sum := self + head[0] + head[{size - 1}] + xs[j] + xs[k]
  return sum
"""


def build(work, size, variant, make_source):
    src = work / f"{size}-{variant}.sq"
    src.write_text(make_source(size, variant))
    wasm = src.with_suffix(".wasm")
    args = ["build-project", src, wasm, "--std-root", ROOT / "std", "--prelude",
            ROOT / "std/prelude.sq", "--require-index-proofs"]
    old = subprocess.run([OLD, *args], capture_output=True)
    if variant == "guard":
        assert old.returncode and b"aliased_update" in old.stdout, old.stdout
    else:
        assert old.returncode == 0, old.stdout
        previous = wasm.read_bytes()
    subprocess.run([NEW, *args], check=True, stdout=subprocess.DEVNULL)
    if variant != "guard":
        assert wasm.read_bytes() == previous
    print(size, variant, wasm.stat().st_size, "bytes", file=sys.stderr)
    return wasm


def benchmark(work, make_source=source):
    runner = work / "run"
    subprocess.run(["clang", "-O2", RUNNERS / "run.c", "-ldl", "-o", runner], check=True)
    print("engine,elements,round,copy_us,reordered_us,guard_us")
    for size in (8, 256, 4096):
        paths = [build(work, size, v, make_source) for v in ("copy", "reordered", "guard")]
        libs = []
        for wasm in paths:
            lib = wasm.with_suffix(".so")
            subprocess.run([ROOT / "build/wtime-aot", wasm, "--cdylib", "--backend", "x64",
                            "-o", lib], check=True, stdout=subprocess.DEVNULL)
            libs.append(lib)
        for engine, cmd in [("wtime", [runner, *libs]),
                            ("node", ["node", "--no-liftoff", RUNNERS / "run.mjs", *paths])]:
            for line in subprocess.check_output(cmd, text=True).splitlines():
                print(f"{engine},{size},{line}")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        benchmark(Path(directory))
