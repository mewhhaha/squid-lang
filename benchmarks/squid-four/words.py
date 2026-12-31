"""Compile deterministic integer expression trees for an independent BigInt check."""
import argparse
import json
from pathlib import Path
import random
import subprocess
import tempfile

from common import COMPILER, HERE, compile_guest, digest

TYPES = "u8 i8 u16 i16 u32 i32 u64 i64".split()
TARGETS = {"ordinary": [], "packed": ["--squid-three-only"],
           "literal": ["--squid-three-only", "--squid-three-bits"]}


def expression(rng, ty, depth):
    """Emit surface syntax and the corresponding tree for the test oracle."""
    size = int(ty[1:])
    if not depth or rng.randrange(6) == 0:
        if rng.choice(["variable", "constant", "variable"]) == "variable":
            name = rng.choice(["a", "b", "c"])
            return name, [name]
        n = rng.randrange(1 << size)
        if ty.startswith("i") and n >> (size - 1):
            n -= 1 << size
        return f"({n}{ty})", ["const", str(n)]
    a, left = expression(rng, ty, depth - 1)
    op = rng.choice(["+", "-", "*", "&", "|", "^", "<<", ">>", "if"])
    if op == "*" and size > 32:
        # Keep every generated graph below the per-body expansion limit.
        op = rng.choice(["+", "-"])
    if op == "if":
        b, right = expression(rng, ty, depth - 1)
        test = rng.choice(["==", "!=", "<", ">", "<=", ">="])
        return f"(if a {test} b then {a} else {b})", ["if", test, left, right]
    if op in ("<<", ">>"):
        name = rng.choice(["n", "(n ^ 178u32)"])
        return f"({a} {op} {name})", [op, left, ["n" if name == "n" else "m"]]
    b, right = expression(rng, ty, depth - 1)
    return f"({a} {op} {b})", [op, left, right]


def generate(rng, indices):
    text = []
    trees = {}
    for i in indices:
        ty = TYPES[i % len(TYPES)]
        name = f"word_{i}"
        expr, tree = expression(rng, ty, 4)
        cast = "" if ty == "u32" else ".to_" + ty
        result = expr if ty == "u32" else expr + ".to_u32"
        text.append(f"""io {name} (n: U32): U32 =>
  let a = n{cast}
  let b = (n ^ 0xbaadf00du32){cast}
  let c = (n + 59u32){cast}
  return {result}
""")
        trees[name] = [ty, tree]
    return "\n".join(text), trees


def check(compiler, work, seed, count):
    rng = random.Random(seed)
    src = work / "program.sq"
    for first in range(0, count, 16):
        source, trees = generate(rng, range(first, min(first + 16, count)))
        src.write_text(source)
        (work / "oracle.json").write_text(json.dumps(trees))
        images = {}
        for tag, options in TARGETS.items():
            reports = []
            build = compile_guest(compiler, src, work / (tag + ".wasm"), *options, "--report-alloc", reports=reports)
            assert len(reports) == (len(trees) if options else 0)
            assert all(s.startswith("three: body ") for s in reports)
            images[tag] = build["sha256"]
        result = subprocess.check_output(["node", HERE / "words.mjs"], cwd=work, text=True, timeout=90)
        samples = json.loads(result)
        assert samples == 775 * len(trees)
        yield dict(seed=seed, first=first, functions=len(trees), samples=samples,
                   source=digest(src.read_bytes()), wasm=images)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--compiler", type=Path, default=COMPILER)
    cli.add_argument("--seed", type=int, default=333)
    cli.add_argument("--functions", type=int, default=320)
    args = cli.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        for record in check(args.compiler, Path(temp), args.seed, args.functions):
            print(json.dumps(record), flush=True)
