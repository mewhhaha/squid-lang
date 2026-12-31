"""Extract fixed U32 predicates only from the pinned client. No general source parser."""
import argparse
import ast
from functools import reduce
from pathlib import Path
import re
import subprocess
import tempfile

from common import COMPILER, compile_guest, copy_client, digest, write_json
from emit import Step, indent
from graph import Graph, WORD
from lower import bits, simplify

MODULES = {"chars": ("stringutil/character", "acba1c5e113bcfe895022a43fffdbb7521b601bd9bc5a462b2717b7b88c7a8e8"),
           "fields": ("syntax/field", "d7e3c8aa58414761f7bb3c0caf47350adbca36f7f806f0be7cb736f13e9b8e55")}
NUMBER = r"(?:0x[\da-f]+|[0-9]+|'(?:\\.|[^'])')"


def literal(token):
    return ord(ast.literal_eval(token)) if token.startswith("'") else int(token, 0)


def characters(text, g, x):
    found = {}

    def interval(low, high):
        if low == high:
            return g.op("eq", x, g.const(low))
        if not 0 <= low < high < 0xffffffff:
            raise ValueError("unrecognized range")
        return g.op("lt", g.op("sub", x, g.const(low)), g.const(high - low + 1))

    def term(s):
        if s.startswith("(") and s.endswith(")"):
            s = s[1:-1]
        if match := re.fullmatch(r"(is_\w+) ch", s):
            return found[match[1]]
        if match := re.fullmatch(fr"ch == ({NUMBER})", s):
            return g.op("eq", x, g.const(literal(match[1])))
        match = re.fullmatch(fr"ch >= ({NUMBER}) and ch (<|<=) ({NUMBER})", s)
        if not match:
            raise ValueError(s)
        return interval(literal(match[1]), literal(match[3]) - (match[2] == "<"))

    for m in re.finditer(r"^pub func (is_\w+) \(ch: U32\): Bool =>(.*(?:\n +.+)*)$", text, re.M):
        name = m[1]
        if name in ("is_identifier_part", "is_identifier_start"):
            continue  # These also search tables of ranges.
        expr = m[2].strip().replace("\n  ", " ")
        with g.at(f"character.sq:{text.count(chr(10), 0, m.start()) + 1}"):
            if match := re.fullmatch(r"return case ch of +(.+) => true +_ => false", expr):
                clauses = []
                for item in match[1].split(" | "):
                    ends = list(map(literal, item.split("..=")))
                    clauses.append(interval(ends[0], ends[-1]))
            else:
                clauses = list(map(term, expr.split(" or ")))
            found[name] = reduce(lambda a, b: g.op("or", a, b), clauses)
    assert len(found) == 11
    return found


def shapes(text, g, x):
    """Translate only the uniform three-mask functions. The final choice
    also covers high out-of-domain tags and aliases every 64 values.
    """
    found = {}
    pattern = (r"^pub func (\w+) \(tag: U32\): Bool =>\s+let bits: U64 = if tag < 64\s+"
               r"then (0x[\da-f]+)\s+else if tag < 128\s+then (0x[\da-f]+)\s+else (0x[\da-f]+)\s+"
               r"return bits >> \(tag & 63\).to_u64 & 1 != 0$")
    low, middle = (g.op("lt", x, g.const(bound)) for bound in (64, 128))
    for m in re.finditer(pattern, text, re.M):
        with g.at(f"field.sq:{text.count(chr(10), 0, m.start()) + 1}"):
            a, b, c = (g.mask(x, int(s, 16)) for s in m.groups()[1:])
            found[m[1]] = g.choose(low, a, g.choose(middle, b, c))
    assert len(found) == 28
    return found


def extract(root, group):
    module, expected = MODULES[group]
    raw = (root / f"src/internal/{module}.sq").read_bytes()
    if digest(raw) != expected:
        raise ValueError(f"{module} differs from the checked input")
    g = Graph()
    values = (characters if group == "chars" else shapes)(raw.decode(), g, g.input("x", WORD))
    return simplify(g.finish(values))


def replace_bodies(text, plan):
    """Keep the original API, attributes and source-level call sites intact."""
    for name in plan.outputs:
        pattern = rf"^(pub func {name} \((\w+): U32\): Bool =>).*(?:\n +.+)*$"
        found, = re.finditer(pattern, text, re.M)
        step = Step(plan.live([name]), dict(x=found[2]))
        body = "\n".join([found[1], *indent(step.body), "  return " + step.out[name]])
        text = text[:found.start()] + body + text[found.end():]
    return text


def source(group, p, target, flip=None):
    if target in ("stock", "individual"):
        head = [f'import * as p from "./src/internal/{MODULES[group][0]}.sq"', ""]
        body = []
        values = {k: "p." + k + " x" for k in p.outputs}
    else:
        step = Step(p, dict(x="x"), target)
        head, body, values = [], step.body, step.out
    body.append("let result = 0u32")
    for bit, value in enumerate(values.values()):
        body.append(f"if {value}: result := self | {1 << bit}u32")
    if flip is not None:
        body.append(f"if x == {flip}u32: result := self ^ 1u32")
    body.append("return result")
    return "\n".join([*head, "io packed (x: U32): U32 =>", *indent(body), ""])


def build(root, out, compiler, group, p, target, flip=None):
    probe = root / "probe.sq"
    # Both graph targets import the original Squid functions. The Python
    # extractor only supplies the names and bit positions for these builds.
    flags = []
    if target in ("rebuild", "rebuild-bits"):
        flags.append("--squid-three-only")
        if target == "rebuild-bits":
            flags.append("--squid-three-bits")
    probe.write_text(source(group, p, "stock" if flags else target, flip))
    suffix = "" if flip is None else "-" + str(flip)
    output = out / (group + "-" + target + suffix + ".wasm")
    record = compile_guest(compiler, probe, output, *flags)
    code = subprocess.check_output(["wasm-objdump", "-x", "-j", "Code", output], text=True)
    record["body_bytes"] = int(re.search(r"size=(\d+) <named\.packed#", code)[1])
    return record


def main(args):
    out = args.output.resolve()
    out.mkdir(exist_ok=True, parents=True)
    result = {}
    with tempfile.TemporaryDirectory() as work:
        root = Path(work) / "client"
        copy_client(args.ts, root, full=False)
        for group in MODULES:
            p = extract(root, group)
            info = result[group] = dict(predicates=list(p.outputs), words=p.stats(), bits=bits(p).stats(),
                                        targets={}, controls={})
            for t in ("stock", "words", "bits"):
                row = info["targets"][t] = build(root, out, args.compiler, group, p, t)
                print(group, t, row["body_bytes"], flush=True)
            if args.rebuilt:
                for t in ("rebuild", "rebuild-bits"):
                    row = info["targets"][t] = build(root, out, args.rebuilt, group, p, t)
                    print(group, t, row["body_bytes"], flush=True)
            for x in ((0x85, 0x10ffff) if group == "chars" else (127, 0xffffffff)):
                info["controls"][x] = build(root, out, args.compiler, group, p, "words", x)
            path = root / ("src/internal/" + MODULES[group][0] + ".sq")
            path.write_text(replace_bodies(path.read_text(), p))
            info["targets"]["individual"] = build(root, out, args.compiler, group, p, "individual")
    write_json(out / "build.json", result)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("ts", type=Path)
    cli.add_argument("output", type=Path)
    cli.add_argument("--compiler", type=Path, default=COMPILER)
    cli.add_argument("--rebuilt", type=Path, help="also compile the originals with both strict graph targets")
    main(cli.parse_args())
