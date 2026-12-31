"""Optional bounded check of the actual packed i32 -> i32 Wasm bodies.

Use WABT's unfolded output after validation. Allow one level of direct calls
to checked i32 -> i32 helpers. Reject loads, floats, loops, traps and anything
outside the measured, forward-only subset. This
is a differential test independent of the graph builder. It does not reason
about the ABI, dynamic execution costs, or allocation. Never run at build time.
"""
import json
from pathlib import Path
import re
import subprocess
import sys


class Unsupported(Exception):
    pass


class Decisions:
    """Reduced ordered decision diagrams. Bit 31 is at level zero."""
    def __init__(self, limit=250_000):
        self.nodes = [(32, 0, 0), (32, 1, 1)]
        self.index, self.memo, self.limit = {}, {}, limit
        self.x = tuple(self.make(31 - bit, 0, 1) for bit in range(32))

    def make(self, level, lo, hi):
        if lo == hi:
            return lo
        key = level, lo, hi
        if key in self.index:
            return self.index[key]
        if len(self.nodes) >= self.limit:
            raise Unsupported("decision node budget exceeded")
        self.index[key] = i = len(self.nodes)
        self.nodes.append(key)
        return i

    def choose(self, t, a, b):
        if t < 2:
            return a if t else b
        if a == b:
            return a
        if a == 1 and b == 0:
            return t
        key = t, a, b
        if key in self.memo:
            return self.memo[key]
        level = min(self.nodes[i][0] for i in key)
        def arm(k):
            return self.choose(*(self.nodes[i][k] if self.nodes[i][0] == level else i for i in key))
        out = self.make(level, arm(1), arm(2))
        if len(self.memo) >= 4 * self.limit:
            raise Unsupported("decision cache budget exceeded")
        self.memo[key] = out
        return out

    def merge(self, t, a, b):
        if a == b:
            return a
        return tuple(self.choose(t, x, y) for x, y in zip(a, b, strict=True))

    def truth(self, a):
        bit = 0
        for x in a:
            bit = self.choose(x, 1, bit)
        return bit

    def flip(self, x):
        return self.choose(x, 0, 1)

    def xor(self, a, b):
        return self.choose(a, self.flip(b), b)

    def difference(self, a, b):
        return self.truth(self.binary("xor", a, b))

    def binary(self, op, a, b):
        parts = list(zip(a, b, strict=True))
        if op == "and":
            return tuple(self.choose(x, y, 0) for x, y in parts)
        if op == "or":
            return tuple(self.choose(x, 1, y) for x, y in parts)
        if op == "xor":
            return tuple(self.xor(x, y) for x, y in parts)
        if op == "sub":
            result, borrow = [], 0
            for x, y in parts:
                differs = self.xor(x, y)
                result.append(self.xor(differs, borrow))
                borrow = self.choose(differs, y, borrow)
            return tuple(result)
        if op in ("shr_u", "shl"):
            for k in range(len(a).bit_length() - 1):
                step = 1 << k
                zeros = (0,) * step
                shifted = a[step:] + zeros if op == "shr_u" else zeros + a[:-step]
                a = self.merge(b[k], shifted, a)
            return a
        if op in ("eq", "ne"):
            value = self.difference(a, b)
            if op == "eq":
                value = self.flip(value)
        elif op in ("lt_u", "le_u", "gt_u", "ge_u"):
            value = int(op in ("le_u", "ge_u"))
            for x, y in parts:
                value = self.choose(self.xor(x, y), x if op in ("gt_u", "ge_u") else y, value)
        else:
            raise Unsupported(op)
        return (value,) + (0,) * 31

    def one_input(self, value):
        """Requiring all 32 variables also checks uniqueness of a negative control."""
        result = 0
        for level in range(32):
            at, lo, hi = self.nodes[value]
            if at != level or bool(lo) == bool(hi):
                raise AssertionError("expected exactly one differing input")
            result = 2 * result + bool(hi)
            value = hi or lo
        assert value == 1
        return result


def instructions(body, helpers):
    lines = body.strip().removesuffix(")").splitlines()
    widths = []
    code, frames, ends, alternatives, jumps = [], [], {}, {}, {}
    for line in lines:
        s = line.split(";;")[0].split("(;")[0].strip()
        if s.startswith("(local "):
            widths.extend({"i32": 32, "i64": 64}[k] for k in s[7:-1].split())
            continue
        op, *args = s.split()
        pc = len(code)
        if op in ("block", "if"):
            if args and " ".join(args) not in ("(result i32)", "(result i64)"):
                raise Unsupported(s)
            frames.append(pc)
            arg = int(bool(args))
        elif op == "else":
            alternatives[frames[-1]] = pc + 1
            jumps[pc] = frames[-1]
            arg = None
        elif op == "end":
            ends[frames.pop()] = pc + 1
            arg = None
        elif op in ("br", "br_if"):
            jumps[pc] = frames[-1 - int(args[0])]
            arg = None
        elif op in ("i32.const", "i64.const", "local.get", "local.set"):
            arg = int(args[0])
        elif op == "call" and args[0] in helpers:
            arg = args[0]
        elif op in ("nop", "select", "return", "i64.extend_i32_u") or re.fullmatch(
                r"i(?:32|64)\.(?:and|or|xor|sub|shr_u|shl|eq|ne|lt_u|le_u|gt_u|ge_u)", op):
            arg = None
        else:
            raise Unsupported(s)
        code.append((op, arg))
    if frames:
        raise Unsupported("incomplete body")
    return code, widths, ends, alternatives, jumps


def symbolic(path, d):
    subprocess.run(["wasm-validate", path], check=True)
    text = subprocess.check_output(["wasm2wat", path], text=True)
    bodies = dict(re.findall(r"^  \(func (\$named\.\w+#\d+) \(type \d+\) \(param i32\) \(result i32\)\n"
                             r"(.*?)(?=^  \()", text, re.M | re.S))
    packed, = (name for name in bodies if name.startswith("$named.packed#"))
    body = bodies.pop(packed)
    helpers = {k: instructions(v, {}) for k, v in bodies.items()}
    return evaluate(instructions(body, helpers), d, d.x, helpers)


def evaluate(program, d, x, helpers):
    code, widths, ends, alternatives, jumps = program
    # Each edge carries a path condition, locals and operand stack.
    # All targets are forward. Merge once all predecessors have arrived.
    incoming = {0: (1, [x, *((0,) * w for w in widths)], [])}
    height = {}
    seen, answer = 0, (0,) * 32

    def edge(target, guard, stack):
        if not guard:
            return
        if target <= pc:
            raise Unsupported("back edge")
        if target not in incoming:
            incoming[target] = guard, values.copy(), stack.copy()
            return
        prior, env, items = incoming[target]
        if d.choose(guard, prior, 0):
            raise Unsupported("overlapping paths")
        def join(a, b):
            return [d.merge(guard, x, y) for x, y in zip(a, b, strict=True)]
        incoming[target] = d.choose(guard, 1, prior), join(values, env), join(stack, items)

    for pc, (op, arg) in enumerate(code + [("return", None)]):
        if pc not in incoming:
            continue
        live, values, stack = incoming.pop(pc)
        if op == "return":
            if d.choose(live, seen, 0):
                raise Unsupported("ambiguous return")
            seen = d.choose(live, 1, seen)
            answer = d.merge(live, stack.pop(), answer)
            continue
        if op in ("block", "if"):
            if op == "if":
                test = d.truth(stack.pop())
                edge(alternatives.get(pc, ends[pc]), d.choose(test, 0, live), stack)
                live = d.choose(test, live, 0)
            height[pc] = len(stack)
        elif op in ("br", "br_if", "else"):
            test = d.truth(stack.pop()) if op == "br_if" else 1
            block = jumps[pc]
            arity = code[block][1]
            args = stack[-arity:] if arity else []
            edge(ends[block], d.choose(test, live, 0), stack[:height[block]] + args)
            live = d.choose(test, 0, live)
        elif op == "select":
            t, no, yes = stack.pop(), stack.pop(), stack.pop()
            stack.append(d.merge(d.truth(t), yes, no))
        elif op == "local.get":
            stack.append(values[arg])
        elif op == "local.set":
            values[arg] = stack.pop()
        elif op == "call":
            stack.append(evaluate(helpers[arg], d, stack.pop(), {}))
        elif op.endswith(".const"):
            stack.append(tuple((arg >> k) & 1 for k in range(int(op[1:3]))))
        elif op == "i64.extend_i32_u":
            stack.append(stack.pop() + (0,) * 32)
        elif op not in ("nop", "end"):
            y, x = stack.pop(), stack.pop()
            stack.append(d.binary(op.split(".")[1], x, y))
        edge(pc + 1, live, stack)
    if incoming or seen != 1:
        raise Unsupported("not all inputs returned")
    return answer


def check(directory):
    build = json.loads((directory / "build.json").read_text())
    for name in build:
        d = Decisions()
        results = {}
        def run(tag):
            out = symbolic(directory / f"{name}-{tag}.wasm", d)
            results[tag] = dict(nodes=len(d.nodes))
            return out
        stock = run("stock")
        for t in sorted(set(build[name]["targets"]) - {"stock"}):
            if d.difference(stock, run(t)):
                raise AssertionError((name, t))
            results[t]["equal"] = True
        for x in build[name]["controls"]:
            tag = "words-" + x
            found = d.one_input(d.difference(stock, run(tag)))
            assert found == int(x)
            results[tag]["counterexample"] = found
        print(json.dumps(dict(group=name, checks=results, nodes=len(d.nodes), limit=d.limit)))


if __name__ == "__main__":
    check(Path(sys.argv[1]))
