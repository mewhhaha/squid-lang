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


def render(tree, field, consumers=False):
    if isinstance(tree, str):
        if callable(field):
            return field(int(tree))
        return field.replace("@", tree)
    children = ", ".join(render(child, field, consumers) for child in tree)
    name = ""
    if consumers:
        name = {2: "consume.both", 4: "consume.four"}.get(len(tree), f"group{len(tree)}") + " "
    return f"{name}({children})"


def groups(tree):
    if isinstance(tree, tuple):
        yield len(tree)
        for child in tree:
            yield from groups(child)


# Custom arities use a direct Step with the OR of every updated flag.
def factory(width):
    ids = range(width)

    def group(part):
        return '(' + ', '.join(part.replace('@', str(i)) for i in ids) + ')'

    state = group("Step s@")

    updates = "\n".join(f"    if a{i}.more:\n      a{i} := next{i} self.value x" for i in ids)
    live = " or ".join(f"a{i}.more" for i in ids)
    return f"""
@[inline]
func group{width} (sinks: own {group("Consumer [i, s@, r@]")}): Consumer [i, {state}, {group("r@")}] =>
  let {group("(s@, next@, end@)")} = sinks
  let seed = {group('continue_with s@')}
  let step = func (state: own {state}) -> x =>
    let {group('a@')} = state
{updates}
    return $Step {{ more: {live}, value: {group('a@')} }}
  let finish = func (state: own {state}) =>
    let {group('a@')} = state
    return {group("end@ a@.value")}
  return (seed, step, finish)
"""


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

// The dynamic reference uses limit 5, beyond every input in this test.
@[inline]
func keep (): Consumer [U32, U32, U32] =>
  let advance = func (n: own U32) -> (x: U32) => continue_with (n + 1)
  return (0u32, advance, (func (n: own U32) => n + 50u32))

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


def reducer(tree, digits, name):
    ids = range(len(digits))

    def consumer(i):
        if not digits[i]:
            if name == "direct":
                return "keep ()"
            if name == "sums":
                return "consume.sum ()"
        return f"leaf l{i}"

    if name in ("fused", "local"):
        setup = fused_setup(tree, ids)
    else:
        setup = "  let (seed, step, finish) = " + render(tree, consumer, consumers=True)
    # Base-five digits encode the first stop at 1..4, or still live after 4.
    limits = []
    for i, radix in enumerate(digits):
        if radix:
            limits.append(f"  let l{i} = plan / {radix} % 5 + 1")
        else:
            limits.append(f"  let l{i} = 5u32")
    limits = "\n".join(limits)
    live = " or ".join(f"l{i} > size" for i in ids)

    def expected(i):
        if name == "sums" and not digits[i]:
            return f"r{i} == size * (size + 1) / 2"
        return f"r{i} == expected l{i} size"

    checks = " and ".join(expected(i) for i in ids)
    poison = " and ".join(f"x > l{i}" for i in ids)
    driver = f"""  let source = iter.range 1 (size + 1) |> iter.map (func x =>
    if {poison}:
      @panic "source continued after last stop"
    return x)
  let result = source step seed"""
    if name in ("direct", "sums", "local"):
        driver = "  let result = iter.range 1 (size + 1) step seed"
    return f"""
func {name} (plan: U32) -> (size: U32): Bool =>
{limits}
{setup}
{driver}
  let {render(tree, 'r@')} = finish result.value
  return result.more == ({live}) and {checks}
"""


def program(tree, digits, variants):
    reducers = "".join(reducer(tree, digits, v) for v in variants)
    checks = "\n".join(f"""      if not ({v} plan size):
        return {i} + {len(variants)} * (5 * plan + size)""" for i, v in enumerate(variants, 1))
    factories = "".join(factory(n) for n in sorted(set(groups(tree)) - {2, 4}))
    return PREFIX + factories + reducers + f"""
io check (plans: U32): U32 =>
  for plan in 0..plans:
    for size in 0..5:
{checks}
  return 0
"""


def run(width, tree, folder, mask=0):
    # Allocate base-five digits only to the leaves with a dynamic stop.
    digits = []
    plans = 1
    for i in range(width):
        if mask & (1 << i):
            digits.append(0)
        else:
            digits.append(plans)
            plans *= 5
    name = render(tree, "@").replace(" ", "")
    src = folder / f"{name}.sq"
    wasm = folder / f"{name}.wasm"
    variants = ("original", "fused", "direct")
    if mask:
        variants += ("sums",)
    if width >= 7 and len(tree) == width:
        variants += ("local",)
    src.write_text(program(tree, digits, variants))
    build = subprocess.run(
        [CC, "build-project", src, wasm, "--std-root", ROOT / "std",
         "--prelude", ROOT / "std/prelude.sq", "--report-alloc"],
        capture_output=True, text=True)
    if build.returncode:
        raise RuntimeError(build.stdout + build.stderr)
    specialized = build.stderr.count("reason=grouped_steps")
    # Two words per leaf, one flag per nested group, four callback words.
    descriptor_words = 2 * width + len(list(groups(tree))) - 1 + 4
    expected = 0
    if descriptor_words <= 16:
        expected = 1 + bool(mask)
    # A local step avoids returning the boxed descriptor. Its carry adds
    # just the root flag, fitting seven U32 leaves but not eight.
    if "local" in variants and 2 * width + 1 <= 16:
        expected += 1
    if specialized != expected:
        raise ValueError(f"{name} expected {expected} direct loops, got {specialized}")
    live = mask.bit_count()
    for reason, expected in [("always_continue_leaf", 2 * live),
                             ("live_add_one", live), ("live_add_item", live)]:
        actual = build.stderr.count(f"reason={reason}")
        if actual != expected:
            raise ValueError(f"{name} mask {mask} expected {expected} {reason}, got {actual}")
    plans = str(plans)
    for cmd in [
        [ROOT / "build/squid", "run", "--aot", wasm, "check", plans],
        ["node", "--input-type=module", "-e", """
import {loadGuest} from "./tests/cli/instance.mjs";
console.log(loadGuest(process.argv[1]).invoke("check", Number(process.argv[2])));
""", wasm, plans],
    ]:
        answer = subprocess.check_output(cmd, text=True, cwd=ROOT).strip()
        if answer != "0":
            case, variant = divmod(int(answer) - 1, len(variants))
            plan, size = divmod(case, 5)
            stops = []
            for radix in digits:
                if radix:
                    stops.append(plan // radix % 5 + 1)
                else:
                    stops.append("always")
            which = variants[variant]
            raise ValueError(f"{name} {cmd[0]} {which} failed for size {size} and stops {stops}")
    return specialized


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        total = 0
        for width in range(2, 9):
            shapes = []
            if width <= 7:
                shapes = list(trees(0, width))
            if width == 7:
                balanced = ((("0", "1"), "2"), (("3", "4"), ("5", "6")))
                shapes = [shapes[0], balanced, shapes[-1]]
            if width >= 3:
                shapes.append(tuple(map(str, range(width))))
            if width == 4:
                shapes.extend([(("0", "1", "2"), "3"), ("0", ("1", "2"), "3")])
            if width == 5:
                shapes.extend([(("0", "1", "2", "3"), "4"), ("0", "1", "2", ("3", "4"))])
            hits = sum(run(width, tree, Path(temp)) for tree in shapes)
            count = len(shapes) * 5 ** (width + 1)
            print(f"{width} leaves, {len(shapes)} trees, {hits} specializations, {count:,} cases", flush=True)
            total += count
            if width in (2, 3, 4):
                masks = range(1, 1 << width)
                hits = sum(bool(run(width, t, Path(temp), m)) for t in shapes for m in masks)
                count = len(shapes) * 5 * (6**width - 5**width)
                print(f"  {hits} trees with continuing leaves, {count:,} cases", flush=True)
                total += count
        print(f"{total:,} cases passed on both native and Node")
