"""A finite system of synchronous equations. Only delay edges cross ticks.

Tree values are None and two-tuples. Widths record optional bit-product
layouts. The builder is an internal API, independent of Squid's grammar.
"""
from collections import Counter
from contextlib import contextmanager
from dataclasses import dataclass, replace

TREE, BIT, BYTE, WORD, WIDE = 0, 1, 8, 32, 64
SHAPES = (TREE, BIT, BYTE, WORD, WIDE)
F, T = None, (None, None)


class Invalid(ValueError):
    """The location and wire in the message identify the first bad equation."""


class Decline(Exception):
    """A target cannot lower a well-formed graph. Keep the existing program."""


def tree(value):
    """Check a literal or input without recursing or expanding a shared DAG."""
    todo, seen = [value], set()
    while todo:
        t = todo.pop()
        if t is None or id(t) in seen:
            continue
        if type(t) is not tuple or len(t) != 2:
            return False
        seen.add(id(t))
        todo.extend(t)
    return True


def fits(value, width):
    if type(width) is not int or width not in SHAPES:
        return False
    return tree(value) if width == TREE else type(value) is int and 0 <= value < 1 << width


@dataclass(frozen=True, slots=True)
class Node:
    op: str
    args: tuple
    width: int
    data: object
    span: str


@dataclass(frozen=True, slots=True)
class Wire:
    graph: object
    index: int

    @property
    def width(self):
        return self.graph.nodes[self.index].width


def _schedule(nodes):
    # Check every arm and every equation, before folding or choosing outputs.
    color = bytearray(len(nodes))
    order = []
    for root in range(len(nodes)):
        if color[root]:
            continue
        stack = [(root, 0)]
        while stack:
            i, at = stack[-1]
            color[i] = 1
            n = nodes[i]
            if n.op in ("delay", "past") or at == len(n.args):
                stack.pop()
                color[i] = 2
                order.append(i)
                continue
            j = n.args[at]
            stack[-1] = (i, at + 1)
            if color[j] == 1:
                trace = [f"{nodes[k].span}@{k}" for k, _ in stack[-8:]]
                raise Invalid("instantaneous cycle through " + " -> ".join([*trace, f"{nodes[j].span}@{j}"]))
            if not color[j]:
                stack.append((j, 0))
    return tuple(order)


@dataclass(frozen=True, slots=True)
class Plan:
    nodes: tuple
    order: tuple
    outputs: dict
    boolean_ports: frozenset = frozenset()

    def live(self, outputs=None):
        """Feedback successors are dependencies even when the first tick ignores them."""
        roots = self.outputs if outputs is None else {k: self.outputs[k] for k in outputs}
        todo, seen = list(roots.values()), set()
        while todo:
            i = todo.pop()
            if i not in seen:
                seen.add(i)
                todo.extend(self.nodes[i].args)
        return Plan(self.nodes, tuple(i for i in self.order if i in seen), roots, self.boolean_ports)

    @property
    def delays(self):
        return tuple(i for i in self.order if self.nodes[i].op in ("delay", "past"))

    def stats(self):
        bits = [self.nodes[i].width for i in self.delays]
        return dict(nodes=len(self.order), edges=sum(len(self.nodes[i].args) for i in self.order),
                    operations=dict(Counter(self.nodes[i].op for i in self.order)),
                    state_bits=sum(bits) if TREE not in bits else None, registers=len(bits))


class Graph:
    def __init__(self, *, simplify=False, limit=1_000_000):
        self.nodes, self.free = [], []
        self.names, self.cache = {}, {}
        self.scope, self.boolean_ports = set(), set()
        self.span, self.limit, self.simplify = "equation", limit, simplify

    @contextmanager
    def at(self, span):
        old, self.span = self.span, span
        try:
            yield
        finally:
            self.span = old

    def require(self, ok, reason):
        if not ok:
            raise Invalid(f"{self.span} at wire {len(self.nodes)}: {reason}")

    def check(self, x, closed=False):
        self.require(isinstance(x, Wire) and x.graph is self and 0 <= x.index < len(self.nodes), "foreign wire")
        free = self.free[x.index]
        self.require(not free if closed else free <= self.scope, "escaping case binder")
        return x.index

    def _add(self, op, args, width, data=None, introduces=None, binds=None):
        ids = tuple(self.check(x) for x in args)
        self.require(type(width) is int and width in SHAPES, "invalid shape")
        free = frozenset().union(*(self.free[i] for i in ids))
        if introduces is not None:
            free = free | {introduces}
        if binds is not None:
            free = free - {binds}
        share = self.simplify and not free and op not in ("port", "ref", "delay")
        key = (op, ids, width, data)
        if share and key in self.cache:
            return self.cache[key]
        if len(self.nodes) >= self.limit:
            raise Decline(f"{self.span}: graph node limit {self.limit}")
        wire = Wire(self, len(self.nodes))
        self.nodes.append(Node(op, ids, width, data, self.span))
        self.free.append(free)
        if share:
            self.cache[key] = wire
        return wire

    def define(self, name, x):
        self.require(type(name) is str and name and name not in self.names, f"invalid or duplicate definition {name}")
        self.check(x, closed=True)
        self.names[name] = x
        return x

    def input(self, name, width=TREE, *, boolean=False):
        self.require(not boolean or width == TREE, "Boolean tree port needs a tree")
        x = self.define(name, self._add("port", (), width, name))
        if boolean:
            self.boolean_ports.add(name)
        return x

    def ref(self, name, width=TREE):
        self.require(type(name) is str and name, "invalid reference")
        # A forward edge can hide a cycle in a constant or unobserved arm.
        # Defer folding until finish has checked the whole network.
        self.simplify = False
        return self._add("ref", (), width, name)

    def state(self, seed, width=TREE):
        self.require(fits(seed, width), "expected a closed literal seed of the declared shape")
        return self._add("delay", (), width, seed)

    def drive(self, cell, next_value):
        n = self.nodes[self.check(cell)]
        arg = self.check(next_value, closed=True)
        self.require(n.op == "delay" and not n.args, "duplicate or invalid delay successor")
        self.require(n.width == next_value.width, "successor shape disagrees with seed")
        self.nodes[cell.index] = replace(n, args=(arg,))
        return cell

    def delay(self, seed, x):
        self.check(x)
        return self.drive(self.state(seed, x.width), x)

    def leaf(self):
        return self._add("leaf", (), TREE)

    def as_tree(self, x):
        """Materialize the static product only at an untyped observation."""
        self.check(x)
        return x if x.width == TREE else self._add("product", (x,), TREE)

    def pair(self, left, right):
        self.check(left)
        self.check(right)
        self.require(left.width == right.width == TREE, "pair requires trees")
        return self._add("pair", (left, right), TREE)

    def case(self, t, empty, branch):
        """Ports for child binders are private to the callback's lexical scope."""
        self.check(t)
        self.check(empty)
        self.require(t.width == empty.width == TREE, "case requires trees")
        token = object()
        self.scope.add(token)
        try:
            left, right = (self._add(k, (t,), TREE, introduces=token) for k in ("left", "right"))
            result = branch(left, right)
            self.check(result)
            self.require(result.width == TREE, "case arms disagree")
            return self._add("case", (t, result, empty), TREE, binds=token)
        finally:
            self.scope.remove(token)

    def choose(self, test, yes, no):
        for x in (test, yes, no):
            self.check(x)
        self.require(yes.width == no.width and
                     (test.width == BIT or test.width == yes.width == TREE), "bad selection")
        if self.simplify and not self.scope:
            n = self.nodes[test.index]
            if yes == no or n.op == "pair" or (n.op == "const" and n.data):
                return yes
            if n.op in ("leaf", "const"):
                return no
            if yes.width == BIT:
                a, b = self.nodes[yes.index], self.nodes[no.index]
                if a.op == b.op == "const" and a.data == 1 and b.data == 0:
                    return test
        return self._add("case", (test, yes, no), yes.width)

    def const(self, value, width=WORD):
        self.require(width != TREE and fits(value, width), "constant does not fit shape")
        return self._add("const", (), width, value)

    def op(self, op, x, y=None):
        """Total word abbreviations. No effectful or trapping operators."""
        self.check(x)
        self.require(x.width != TREE, "word operand required")
        if op == "not":
            self.require(y is None and x.width == BIT, "Boolean operand required")
            return self.choose(x, self.const(0, BIT), self.const(1, BIT))
        self.check(y)
        self.require(op in ("eq", "lt", "add", "sub", "and", "or", "xor", "shl", "shr"), "unknown operator")
        self.require(x.width == y.width, "operand widths disagree")
        width = BIT if op in ("eq", "lt") else x.width
        if self.simplify:
            a, b = self.nodes[x.index], self.nodes[y.index]
            if x == y and op in ("and", "or"):
                return x
            if x == y and op in ("eq", "lt", "sub", "xor"):
                return self.const(int(op == "eq"), width)
            if a.op == b.op == "const":
                return self.const(arithmetic(op, a.data, b.data, x.width), width)
            if b.op == "const" and b.data == 0 and op in ("add", "sub", "xor", "or", "shr", "shl"):
                return x
        return self._add(op, (x, y), width)

    def mask(self, index, bits):
        self.check(index)
        self.require(index.width == WORD and fits(bits, WIDE), "mask expects U32 and a 64-bit literal")
        if self.simplify and bits == 0:
            return self.const(0, BIT)
        return self._add("mask", (index,), BIT, bits)

    def finish(self, outputs):
        nodes = list(self.nodes)
        for i, n in enumerate(nodes):
            if n.op == "ref":
                x = self.names.get(n.data)
                if x is None or x.width != n.width:
                    raise Invalid(f"{n.span}@{i}: unbound or incompatible wire {n.data}")
                nodes[i] = replace(n, op="alias", args=(x.index,))
            if n.op == "delay" and not n.args:
                raise Invalid(f"{n.span}@{i}: missing successor")
        roots = {name: self.check(x, closed=True) for name, x in outputs.items()}
        return Plan(tuple(nodes), _schedule(nodes), roots, frozenset(self.boolean_ports))


def arithmetic(op, a, b, width):
    mask = (1 << width) - 1
    match op:
        case "eq": return int(a == b)
        case "lt": return int(a < b)
        case "add": return (a + b) & mask
        case "sub": return (a - b) & mask
        case "and": return a & b
        case "or": return a | b
        case "xor": return a ^ b
        case "shl": return (a << (b % width)) & mask
        case "shr": return a >> (b % width)
    raise Invalid(op)


class Machine:
    """One old register vector for every evaluated arm and every successor."""
    def __init__(self, plan):
        self.plan = plan
        self.cells = plan.delays
        self.ports = [(i, plan.nodes[i]) for i in plan.order if plan.nodes[i].op == "port"]
        self.steps = [(i, plan.nodes[i]) for i in plan.order if plan.nodes[i].op not in ("port", "delay", "past")]
        self.updates = [(i, plan.nodes[i].args[0]) for i in self.cells]
        self.reset()

    def reset(self):
        self.values = [None] * len(self.plan.nodes)
        for i in self.cells:
            self.values[i] = self.plan.nodes[i].data

    def tick(self, inputs):
        v = self.values
        for i, n in self.ports:
            x = inputs.get(n.data)
            if (n.data not in inputs or not fits(x, n.width)
                    or (n.data in self.plan.boolean_ports and x is not F and x != T)):
                raise Invalid(f"{n.span}@{i}: missing or malformed input {n.data}")
            v[i] = x
        self.evaluate(v)
        result = {k: v[i] for k, i in self.plan.outputs.items()}
        next_values = [v[j] for _, j in self.updates]
        for i, value in zip(self.cells, next_values):
            v[i] = value
        return result


class Reference(Machine):
    """Four forms and optional typed abbreviations, before tree reduction."""
    def evaluate(self, v):
        for i, n in self.steps:
            a = n.args
            match n.op:
                case "leaf" | "const": v[i] = n.data
                case "alias": v[i] = v[a[0]]
                case "pair": v[i] = v[a[0]], v[a[1]]
                case "product":
                    width = self.plan.nodes[a[0]].width
                    value, tail = v[a[0]], F
                    for j in reversed(range(width)):
                        head = T if value >> j & 1 else F
                        tail = head if width == BIT else (head, tail)
                    v[i] = tail
                case "left" | "right":
                    t = v[a[0]]
                    v[i] = None if t is None else t[int(n.op == "right")]
                case "case": v[i] = v[a[1]] if v[a[0]] else v[a[2]]
                case "mask": v[i] = (n.data >> (v[a[0]] & 63)) & 1
                case _: v[i] = arithmetic(n.op, v[a[0]], v[a[1]], self.plan.nodes[a[0]].width)
