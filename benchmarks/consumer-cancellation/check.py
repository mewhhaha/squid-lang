"""Compare nested and fused consumers across tree shapes and stop schedules."""
from pathlib import Path
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
CC = os.getenv("SQUIDC_BIN", ROOT / "compiler-goose/build/squidc-goose")


def trees(start, count):
    if count == 1:
        yield str(start)
        return
    for size in range(1, count):
        for left in trees(start, size):
            for right in trees(start + size, count - size):
                yield (left, right)


def render(tree, field, join=""):
    if isinstance(tree, str):
        return field.replace("@", tree)
    left, right = tree
    return f"{join}({render(left, field, join)}, {render(right, field, join)})"


PREFIX = """import * as iter from "std/iter"
import * as consume from "std/consume"
import { Consumer } from "std/consume"

// A stopped leaf traps if it sees a later item. Check exact input order too.
@[inline]
func leaf (limit: U32): Consumer [U32, U32, U32] =>
  let advance = func (n: own U32) -> (x: U32) =>
    if n >= limit or x != n + 1:
      @panic "unexpected leaf visit"
    return $Step { more: x < limit, value: x }
  let finish = func (n: own U32) => n + 10u32 * limit
  return (0u32, advance, finish)

func expected (limit: U32) -> (size: U32): U32 =>
  if limit < size:
    return limit + 10 * limit
  return size + 10 * limit
"""


def fused_setup(tree, ids):
    leaves = "\n".join(f"  let (s{i}, next{i}, end{i}) = leaf l{i}" for i in ids)
    state = render(tree, "Step U32")
    fields = render(tree, "a@")
    updates = "\n".join(f"    if a{i}.more:\n      a{i} := next{i} self.value x" for i in ids)
    live = " or ".join(f"a{i}.more" for i in ids)
    return f"""{leaves}
  let seed = {render(tree, 'continue_with s@')}
  let step = func (state: own {state}) -> (x: U32) =>
    let {fields} = state
{updates}
    return $Step {{ more: {live}, value: {fields} }}
  let finish = func (state: own {state}) =>
    let {fields} = state
    return {render(tree, 'end@ a@.value')}"""


def reducer(tree, width, name):
    ids = range(width)
    if name == "fused":
        setup = fused_setup(tree, ids)
    else:
        setup = "  let (seed, step, finish) = " + render(tree, "leaf l@", "consume.both ")
    # Base-five digits encode the first stop at 1..4, or still live after 4.
    limits = "\n".join(f"  let l{i} = plan / {5**i} % 5 + 1" for i in ids)
    live = " or ".join(f"l{i} > size" for i in ids)
    checks = " and ".join(f"r{i} == expected l{i} size" for i in ids)
    poison = " and ".join(f"x > l{i}" for i in ids)
    driver = f"""  let source = iter.range 1 (size + 1) |> iter.map (func x =>
    if {poison}:
      @panic "source continued after last stop"
    return x)
  let result = source step seed"""
    if name == "direct":
        driver = "  let result = iter.range 1 (size + 1) step seed"
    return f"""
func {name} (plan: U32) -> (size: U32): Bool =>
{limits}
{setup}
{driver}
  let {render(tree, 'r@')} = finish result.value
  return result.more == ({live}) and {checks}
"""


VARIANTS = ("original", "fused", "direct")


def program(tree, width):
    reducers = "".join(reducer(tree, width, v) for v in VARIANTS)
    checks = "\n".join(f"""      if not ({v} plan size):
        return {i} + {len(VARIANTS)} * (5 * plan + size)""" for i, v in enumerate(VARIANTS, 1))
    return PREFIX + reducers + f"""
io check (plans: U32): U32 =>
  for plan in 0..plans:
    for size in 0..5:
{checks}
  return 0
"""


def run(width, tree, folder):
    name = render(tree, "@").replace(" ", "")
    src = folder / f"{name}.sq"
    wasm = folder / f"{name}.wasm"
    src.write_text(program(tree, width))
    build = subprocess.run(
        [CC, "build-project", src, wasm, "--std-root", ROOT / "std",
         "--prelude", ROOT / "std/prelude.sq", "--report-alloc"],
        capture_output=True, text=True)
    if build.returncode:
        raise RuntimeError(build.stdout + build.stderr)
    specialized = build.stderr.count("reason=paired_steps")
    if width in (3, 4) and specialized != 1:
        raise ValueError(f"{name} expected the direct loop to specialize once, got {specialized}")
    plans = str(5**width)
    for cmd in [
        [ROOT / "build/squid", "run", "--aot", wasm, "check", plans],
        ["node", "--input-type=module", "-e", """
import {loadGuest} from "./tests/cli/instance.mjs";
console.log(loadGuest(process.argv[1]).invoke("check", Number(process.argv[2])));
""", wasm, plans],
    ]:
        answer = subprocess.check_output(cmd, text=True, cwd=ROOT).strip()
        if answer != "0":
            case, variant = divmod(int(answer) - 1, len(VARIANTS))
            plan, size = divmod(case, 5)
            stops = [plan // 5**i % 5 + 1 for i in range(width)]
            which = VARIANTS[variant]
            raise ValueError(f"{name} {cmd[0]} {which} failed for size {size} and stops {stops}")
    return specialized


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        total = 0
        for width in range(2, 8):
            shapes = list(trees(0, width))
            if width == 7:
                balanced = ((("0", "1"), "2"), (("3", "4"), ("5", "6")))
                shapes = [shapes[0], balanced, shapes[-1]]
            hits = sum(run(width, tree, Path(temp)) for tree in shapes)
            count = len(shapes) * 5 ** (width + 1)
            print(f"{width} leaves, {len(shapes)} trees, {hits} specializations, {count:,} cases", flush=True)
            total += count
        print(f"{total:,} cases passed on both native and Node")
