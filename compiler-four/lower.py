"""Graph-to-graph translations. All passes consume a validated Plan."""
from dataclasses import replace

from graph import BIT, BYTE, TREE, F, T, Decline, Graph, Invalid, Machine, Reference, Wire, fits


def simplify(plan, history=False):
    """Fold and intern pure nodes. Only push tests through acyclic input history."""
    g, v, predicates = Graph(simplify=True), {}, {}
    histories = set()
    if history:
        # This fixed point is deliberately just a walk from each byte port.
        children = {}
        for i in plan.delays:
            children.setdefault(plan.nodes[i].args[0], []).append(i)
        todo = [i for i in plan.order if plan.nodes[i].op == "port" and plan.nodes[i].width == BYTE]
        while todo:
            i = todo.pop()
            histories.add(i)
            todo.extend(children.get(i, ()))

    def moved(i, key):
        chain = []
        while (i, key) not in predicates:
            n = plan.nodes[i]
            if n.op == "port":
                predicates[i, key] = g.op("eq", g.input(n.data, BYTE) if i not in v else v[i], g.const(key, BYTE))
                v[i] = g.names[n.data]
                break
            chain.append(i)
            i = n.args[0]
        out = predicates[i, key]
        for j in reversed(chain):
            out = g.delay(int(key == plan.nodes[j].data), out)
            predicates[j, key] = out
        return out

    for i in plan.order:
        n = plan.nodes[i]
        g.span = n.span
        if n.op == "port":
            if i not in v:
                v[i] = g.input(n.data, n.width, boolean=n.data in plan.boolean_ports)
            continue
        if n.op == "delay":
            v[i] = g.state(n.data, n.width)
            continue
        args = [v[j] for j in n.args]
        match n.op:
            case "alias": out = args[0]
            case "case": out = g.choose(*args)
            case "const": out = g.const(n.data, n.width)
            case "mask": out = g.mask(args[0], n.data)
            case "left" | "right":
                source = g.nodes[args[0].index]
                if source.op == "pair":
                    out = Wire(g, source.args[int(n.op == "right")])
                else:
                    out = g._add(n.op, args, TREE)
            case "leaf" | "pair" | "product": out = g._add(n.op, args, TREE)
            case "eq" if history:
                x, y = n.args
                if y in histories:
                    x, y = y, x
                constant = g.nodes[v[y].index]
                out = moved(x, constant.data) if x in histories and constant.op == "const" else g.op("eq", *args)
            case _: out = g.op(n.op, *args)
        v[i] = out
    for i in plan.delays:
        g.drive(v[i], v[plan.nodes[i].args[0]])
    return g.finish({name: v[i] for name, i in plan.outputs.items()}).live()


def reduce_tree(plan, target="three"):
    """Bind child projections once. Every past cell has an empty reset."""
    if target == "four":
        return plan
    if target not in ("three", "two") or any(plan.nodes[i].width != TREE for i in plan.order):
        raise Decline("tree encoding requires a tree plan")
    g, v, cells = Graph(simplify=True), {}, {}
    zero = g.state(F)
    g.drive(zero, zero)

    def d(t, x, y):
        return g._add("D", (t, x, y), TREE)

    def pair(x, y):
        return g.pair(x, y) if target == "three" else d(zero, x, y)

    one = pair(zero, zero)

    def choose(test, yes, no):
        return g.choose(test, yes, no) if target == "three" else d(pair(no, yes), test, zero)

    ready = g.delay(F, one)
    literals = {id(F): zero}

    def literal(t):
        # A seed can be a very deep or very widely shared literal.
        stack = [(t, False)]
        while stack:
            x, returning = stack.pop()
            if id(x) in literals:
                continue
            if returning:
                literals[id(x)] = pair(literals[id(x[0])], literals[id(x[1])])
            else:
                stack.extend(((x, True), (x[1], False), (x[0], False)))
        return literals[id(t)]

    for i in plan.order:
        n = plan.nodes[i]
        g.span = n.span
        if n.op == "delay":
            old = cells[i] = g.state(F)
            v[i] = old if n.data is F else choose(ready, old, literal(n.data))
            continue
        args = [v[j] for j in n.args]
        match n.op:
            case "port": out = g.input(n.data, boolean=n.data in plan.boolean_ports)
            case "leaf": out = zero
            case "alias": out = args[0]
            case "pair": out = pair(*args)
            case "case": out = choose(*args)
            case "left" | "right":
                if target == "three":
                    # case(t, zero, (l,r) => l) or its right-hand analogue.
                    # The binder index is wiring, never a free projection.
                    out = g._add("case", (args[0], zero), TREE, int(n.op == "right"))
                else:
                    out = d(args[0], one if n.op == "right" else zero, zero)
            case _: raise Decline(n.op)
        v[i] = out
    for i, old in cells.items():
        g.drive(old, v[plan.nodes[i].args[0]])
    lowered = g.finish({name: v[i] for name, i in plan.outputs.items()}).live()
    return replace(lowered, nodes=tuple(replace(n, op="past") if n.op == "delay" else n
                                        for n in lowered.nodes))


class Evaluator(Machine):
    """Default evaluator. Past is entirely in the simultaneous register update."""
    target = "three"
    operations = {"port", "past", "pair", "case"}

    def __init__(self, plan):
        reduced = reduce_tree(plan, self.target)
        for i in reduced.order:
            n = reduced.nodes[i]
            if n.op not in self.operations or (n.op == "past" and n.data is not F):
                raise Decline(f"unexpected {n.op} in {self.target}")
        super().__init__(reduced)

    def evaluate(self, v):
        for i, n in self.steps:
            a = n.args
            t = v[a[0]]
            if n.op == "pair":
                v[i] = t, v[a[1]]
            elif n.data is None:
                v[i] = v[a[2]] if t is F else v[a[1]]
            else:
                v[i] = v[a[1]] if t is F else t[n.data]


class Two(Evaluator):
    """Separate expressiveness check, including the dummy trees on leaf projections."""
    target = "two"
    operations = {"port", "past", "D"}

    def evaluate(self, v):
        for i, n in self.steps:
            a, b, c = n.args
            t, x = v[a], v[b]
            v[i] = (x, v[c]) if t is F else t[int(x is not F)]


def evaluator(plan, target="three"):
    return {"three": Evaluator, "four": Reference, "two": Two}[target](plan)


def bit_name(port, bit):
    return f"{port}.{bit}"


def pack_inputs(inputs, widths):
    ports = {}
    for k, x in inputs.items():
        if not fits(x, widths[k]):
            raise Invalid(f"malformed input {k}")
        if widths[k] == TREE:
            ports[k] = x
        else:
            for i in range(widths[k]):
                ports[bit_name(k, i)] = T if x >> i & 1 else F
    return ports


def unpack_outputs(outputs, widths):
    def bit(value):
        if value is F:
            return 0
        if value == T:
            return 1
        raise ValueError("noncanonical Boolean output")
    return {k: outputs[k] if w == TREE else sum(bit(outputs[bit_name(k, i)]) << i for i in range(w))
            for k, w in widths.items()}


def bits(plan):
    """Expand each fixed product into low-bit-first Boolean tree wires."""
    g, v = Graph(simplify=True), {}
    f = g.leaf()
    t = g.pair(f, f)

    def mux(x, yes, no):
        # These wires are canonical Booleans. Exchange the arms of a
        # negated test and substitute its known value in either arm.
        n = g.nodes[x.index]
        if n.op == "case" and n.args[1:] == (f.index, t.index):
            x, yes, no = Wire(g, n.args[0]), no, yes
        if yes == x:
            yes = t
        if no == x:
            no = f
        return x if yes == t and no == f else g.choose(x, yes, no)

    def inv(x):
        return mux(x, f, t)

    def xor(x, y):
        return mux(x, inv(y), y)

    def add(a, b, sub):
        carry, result = (t if sub else f), []
        for x, y in zip(a, b, strict=True):
            if sub:
                y = inv(y)
            p = xor(x, y)
            result.append(xor(p, carry))
            carry = mux(p, carry, x)
        return result

    def compare(a, b, eq):
        value = t if eq else f
        for x, y in zip(a, b, strict=True):
            value = mux(xor(x, y), f if eq else y, value)
        return [value]

    for i in plan.order:
        n = plan.nodes[i]
        g.span = n.span
        w = n.width
        if n.op == "delay":
            v[i] = [g.state(n.data)] if w == TREE else [g.state(T if n.data >> j & 1 else F) for j in range(w)]
            continue
        args = [v[j] for j in n.args]
        # A Boolean clock can guard an unbounded tree. Keep that payload
        # on one wire, expanding only its typed neighbours.
        if w == TREE:
            if n.op == "port":
                out = g.input(n.data, boolean=n.data in plan.boolean_ports)
            elif n.op == "alias":
                out = args[0][0]
            elif n.op == "product":
                out = f
                for bit in reversed(args[0]):
                    out = bit if len(args[0]) == BIT else g.pair(bit, out)
            else:
                out = g._add(n.op, [a[0] for a in args], TREE, n.data)
            v[i] = [out]
            continue
        match n.op:
            case "port": out = [g.input(bit_name(n.data, j), boolean=True) for j in range(w)]
            case "alias": out = args[0]
            case "const": out = [t if n.data >> j & 1 else f for j in range(w)]
            case "case": out = [mux(args[0][0], x, y) for x, y in zip(*args[1:], strict=True)]
            case "eq" | "lt": out = compare(*args, n.op == "eq")
            case "add" | "sub": out = add(*args, n.op == "sub")
            case "and": out = [mux(x, y, f) for x, y in zip(*args, strict=True)]
            case "or": out = [mux(x, t, y) for x, y in zip(*args, strict=True)]
            case "xor": out = [xor(x, y) for x, y in zip(*args, strict=True)]
            case "mask":
                out = [t if n.data >> k & 1 else f for k in range(64)]
                for b in args[0][:6]:
                    out = [mux(b, out[j + 1], out[j]) for j in range(0, len(out), 2)]
            case "shr" | "shl":
                out = args[0]
                for k, b in enumerate(args[1][:w.bit_length() - 1]):
                    d = 1 << k
                    moved = out[d:] + [f] * d if n.op == "shr" else [f] * d + out[:-d]
                    out = [mux(b, x, y) for x, y in zip(moved, out, strict=True)]
            case _: raise Decline(n.op)
        v[i] = out
    for i in plan.delays:
        for cell, x in zip(v[i], v[plan.nodes[i].args[0]], strict=True):
            g.drive(cell, x)
    outputs = {}
    for k, i in plan.outputs.items():
        for j, b in enumerate(v[i]):
            name = k if plan.nodes[i].width == TREE else bit_name(k, j)
            g.require(name not in outputs, f"ambiguous output {name}")
            outputs[name] = b
    return g.finish(outputs).live()
