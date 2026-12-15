"""Generate and execute the source-level controls from the Squid optimization study."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
sys.path.insert(0, str(ROOT))
from scripts.integration.project_client import ProjectClient


def fanout(n, split):
    """Both variants apply the same callbacks in the same order, wrapping at U32."""
    functions = "".join(
        f"func f{i} (x: U32): U32 => return x * 3 + {i+1}\n" for i in range(n)
    )
    source = functions + "io run (n: U32): U32 =>\n  let acc = n\n"
    loops = "  for i in 0..n:\n"
    for start in range(0, n, 8 if split else n):
        members = ", ".join(f"f{i}" for i in range(start, min(start + 8, n) if split else n))
        source += f"  let fs{start}: #[U32 -> U32] = #[{members}]\n"
        loops += f"    for f in fs{start}:\n      acc := f acc\n"
    return source + loops + "  return acc\n"


def literal_calls(n):
    source = "".join(f"func f{i} (x: U32): U32 => return x + {i+1}\n" for i in range(n))
    source += """func apply (fs: #[U32 -> U32]) -> (x: U32): U32 =>
  let acc = x
  for f in fs:
    acc := f acc
  return acc
io run (x: U32): U32 =>
  let acc = x
"""
    return source + "".join(f"  acc := apply #[f{i}] acc\n" for i in range(n)) + "  return acc\n"


def cases():
    for n in (8, 9, 16, 32):
        yield f"fanout{n}", "whole", fanout(n, False)
        if n > 8:
            yield f"fanout{n}", "groups8", fanout(n, True)
    yield "literal16", "singletons", literal_calls(16)
    yield "guard", "literal", """func second (xs: #[U32]): U32 => return xs[1]
@[noinline]
func read (xs: #[U32]) -> (x: U32): U32 =>
  if xs.length < 2:
    return x
  return second xs + x
io run (n: U32): U32 =>
  let xs = @array.fill (n % 3) 2u32
  let sum = 0
  for i in 0..n:
    sum := read xs self
  return sum
"""
    yield "recursive", "scalar", """@[noinline]
func weigh (x: U32) -> (n: U32): U32 =>
  if n == 0:
    return x
  return weigh (x + 2) (n - 1)
io run (n: U32): U32 =>
  let xs = @array.generate n (func (i: U32) => return i)
  let sum = 0
  for i in 0..xs.length:
    sum := self + weigh xs[i] 3
  return sum
"""
    step = """@[noinline]
func step (x: U32): U32 => return x * 3 + 1
"""
    yield "handler", "provider", step + """effect Tick: U32 -> U32
io run (n: U32): U32 =>
  return do (@effect.provider Tick step):
    let acc = n
    for i in 0..n:
      use x <- Tick acc
      acc := x
    return acc
"""
    yield "handler", "direct", step + """io run (n: U32): U32 =>
  let acc = n
  for i in 0..n:
    acc := step acc
  return acc
"""
    for mode, loop, index in (("offset", "0..(xs.length - 1)", "i + 1"),
                              ("shifted", "1..xs.length", "i")):
        yield "window", mode, f"""io run (n: U32): U32 =>
  let xs = @array.generate n (func (i: U32) => return i * 3)
  let acc = 0
  if xs.length > 0:
    for i in {loop}:
      acc := self + xs[{index}]
  return acc
"""
    for mode, init in (("grow", "#[]"), ("reserve", "Array.with_capacity n")):
        builder = f"""@[noinline]
func append (xs: own #[U32]) -> (i: U32): #[U32] =>
  if (i & 1) == 0:
    return @storage.push xs i
  return xs
io run (n: U32): U32 =>
  let xs: #[U32] = {init}
  for i in 0..n:
    xs := append self i
  let acc = 0
  for x in xs:
    acc := self + x
  return acc
"""
        yield "builder", mode, builder
        if mode == "reserve":
            yield "builder", "reserve-inline", builder.replace("@[noinline]", "@[inline]")

    # Control for a capacity-specialized builder: one allocated destination,
    # no append growth branch, explicit live length, same final traversal.
    yield "builder", "fixed", """io run (n: U32): U32 =>
  let xs = @array.fill n 0u32
  let used = 0
  for i in 0..n:
    if (i & 1) == 0:
      xs[used] := i
      used := self + 1
  let acc = 0
  for j in 0..used:
    acc := self + xs[j]
  return acc
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--baseline", type=Path, help="Also time the previous compiler on production changes")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as scratch:
        path = Path(scratch)
        modules = []
        for group, variant, source in cases():
            compilers = [("candidate", args.compiler)]
            if args.baseline and group in ("literal16", "guard", "recursive"):
                compilers.insert(0, ("baseline", args.baseline))
            for label, compiler in compilers:
                stem = path / f"{label}-{group}-{variant}"
                entry = stem.with_suffix(".sq")
                entry.write_text(source)
                with ProjectClient(executable=str(compiler.resolve()), entry=str(entry),
                                   std_root=str(ROOT / "std"), prelude=str(ROOT / "std/prelude.sq"),
                                   frontend_workers=1, runtime_index_checks=True) as client:
                    result = client.build()
                if not result.success:
                    raise RuntimeError(f"{group} {variant}: {result.diagnostics}")
                wasm = stem.with_suffix(".wasm")
                wasm.write_bytes(result.wasm)
                wat = subprocess.check_output(["wasm2wat", str(wasm)], text=True)
                modules.append(dict(compiler=label, group=group, variant=variant, path=str(wasm), size=len(result.wasm),
                                    indirect=wat.count("call_indirect"), traps=wat.count("unreachable")))
        subprocess.run(["node", "--no-liftoff", str(HERE / "measure.mjs")], input=json.dumps(modules),
                       text=True, check=True)


if __name__ == "__main__":
    main()
