"""Derived operations. Presence is a wire, independent of the value it enables."""
from dataclasses import dataclass

from graph import BIT, WORD, F, Graph, Invalid, Wire
from lower import simplify


@dataclass(frozen=True)
class Stream:
    clock: Wire
    item: Wire

    def __post_init__(self):
        g = self.clock.graph
        g.check(self.item)
        g.require(self.clock.width == BIT, "a clock must be Boolean")

    def map(self, f):
        return Stream(self.clock, f(self.item))

    def where(self, p):
        return Stream(self.clock.graph.op("and", self.clock, p(self.item)), self.item)

    def alternate(self):
        g = self.clock.graph
        odd = g.state(0, BIT)
        g.drive(odd, g.choose(self.clock, g.op("not", odd), odd))
        return Stream(g.op("and", self.clock, g.op("not", odd)), self.item)

    def previous(self, seed):
        g = self.clock.graph
        old = g.state(seed, self.item.width)
        g.drive(old, g.choose(self.clock, self.item, old))
        return Stream(self.clock, old)

    def fold(self, seed, width, f):
        g = self.clock.graph
        old = g.state(seed, width)
        new = g.choose(self.clock, f(old, self.item), old)
        g.drive(old, new)
        return new

    def size_so_far(self):
        g = self.clock.graph
        return self.fold(0, WORD, lambda old, _: g.op("add", old, g.const(1)))

    def inclusive(self, seed, width, f):
        return Stream(self.clock, self.fold(seed, width, f))

    def zip(self, other):
        if self.clock != other.clock:
            raise Invalid("independent clocks need explicit alignment")
        return self._paired(self.clock, other)

    def coincide(self, other):
        g = self.clock.graph
        return self._paired(g.op("and", self.clock, other.clock), other)

    def _paired(self, clock, other):
        g = clock.graph
        return Stream(clock, g.pair(g.as_tree(self.item), g.as_tree(other.item)))


@dataclass(frozen=True)
class Observation:
    payload: Wire
    clock: Wire | None = None

    @classmethod
    def collect(cls, stream):
        return cls(stream.item, stream.clock)

    @classmethod
    def length(cls, stream):
        return cls(stream.size_so_far())


def consume(trace, *, collect=(), last=(), defaults=None):
    """Finite host protocol. Explicitly supply the fold seed for a zero-tick trace."""
    result = {k: [] for k in collect}
    for tick in trace:
        for k in collect:
            if tick[k + ".present"]:
                result[k].append(tick[k])
        for k in last:
            result[k] = tick[k]
    for k in last:
        if k not in result:
            if defaults is None or k not in defaults:
                raise Invalid(f"last value of {k} requires a tick or a default")
            result[k] = defaults[k]
    return result


def observe(graph, observations, *, history=False):
    outputs = {}
    for name, value in observations.items():
        graph.require(name not in outputs and name + ".present" not in outputs, "ambiguous observation name")
        outputs[name] = value.payload
        if value.clock is not None:
            outputs[name + ".present"] = value.clock
    return simplify(graph.finish(outputs).live(), history=history)


def index(g):
    old = g.state(0, WORD)
    return g.drive(old, g.op("add", old, g.const(1)))


def brackets():
    """A two-kind pushdown recognizer. An unmatched close latches failure."""
    g = Graph()
    nil = g.leaf()
    one = g.pair(nil, nil)
    opening, kind = g.input("push", boolean=True), g.input("kind", boolean=True)
    stack, bad = g.state(F), g.state(F)
    same = g.case(stack, nil, lambda x, _: g.choose(x, kind, g.choose(kind, nil, one)))
    tail = g.case(stack, nil, lambda _, xs: xs)
    next_stack = g.choose(opening, g.pair(kind, stack), tail)
    next_bad = g.choose(opening, bad, g.choose(same, bad, one))
    g.drive(stack, next_stack)
    g.drive(bad, next_bad)
    return g.finish(dict(ok=g.choose(next_bad, nil, g.choose(next_stack, nil, one))))


def tape():
    """A two-stack tape. Blank is the leaf. The controller supplies a write and a direction."""
    g = Graph()
    nil = g.leaf()
    left, right = g.state(F), g.state(F)
    move, write = g.input("right", boolean=True), g.input("write")
    before = g.case(left, nil, lambda h, _: h)
    read = g.case(right, nil, lambda h, _: h)
    tail = g.case(right, nil, lambda _, t: t)
    g.drive(left, g.choose(move, g.pair(write, left), g.case(left, nil, lambda _, t: t)))
    g.drive(right, g.choose(move, tail, g.pair(before, g.pair(write, tail))))
    return g.finish(dict(read=read))


def ordinal():
    """Two FIFOs, with one shared reversal step per tick. No zip opcode.

    An event is (payload, leaf) or the leaf for no event. End is separate.
    Drain with absent events. 'invalid' latches data on or after end.
    """
    g = Graph()
    no = g.leaf()
    yes = g.pair(no, no)
    sel = g.choose

    def any_(a, b):
        return sel(a, yes, sel(b, yes, no))

    def head(s):
        return g.case(s, no, lambda h, _: h)

    def tail(s):
        return g.case(s, no, lambda _, t: t)

    done, invalid = g.state(F), g.state(F)
    stop, error = done, invalid
    lanes = []
    for side in ("left", "right"):
        event, end = g.input(side), g.input(side + "_end", boolean=True)
        back, frozen, front, closed = (g.state(F) for _ in range(4))
        ended = any_(closed, end)
        error = sel(event, any_(error, any_(ended, tail(event))), error)
        g.drive(closed, ended)
        arrived = sel(event, g.pair(head(event), back), back)
        empty = sel(any_(arrived, any_(front, frozen)), no, ended)
        stop = any_(stop, empty)
        ready = sel(frozen, no, sel(front, yes, no))
        lanes.append((back, frozen, front, arrived, ready))
    stop = any_(stop, error)  # Reject a malformed event before it can enter the queue.
    g.drive(done, stop)
    g.drive(invalid, error)
    emit = sel(stop, no, sel(lanes[0][4], lanes[1][4], no))
    available = sel(emit, no, yes)
    for back, frozen, front, arrived, ready in lanes:
        freeze = sel(frozen, no, sel(front, no, arrived))
        pending = sel(freeze, arrived, frozen)
        move = sel(available, sel(pending, yes, no), no)
        available = sel(move, no, available)
        g.drive(back, sel(stop, no, sel(freeze, no, arrived)))
        g.drive(frozen, sel(stop, no, sel(move, tail(pending), pending)))
        updated = sel(move, g.pair(head(pending), front), front)
        g.drive(front, sel(stop, no, sel(emit, tail(front), updated)))
    pair = g.pair(head(lanes[0][2]), head(lanes[1][2]))
    return g.finish(dict(event=sel(emit, g.pair(pair, no), no), done=stop, invalid=error))
