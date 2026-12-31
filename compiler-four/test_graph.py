"""Independent trace oracles and rejection tests for the three encodings."""
import bisect
import itertools
import random
import unittest

from four import run, scan
from graph import BIT, BYTE, TREE, WORD, F, T, Graph, Invalid, Decline, Reference, arithmetic
from lower import Evaluator, bits, evaluator, pack_inputs, simplify, unpack_outputs
from equations import parse, scanner
from streams import Observation, Stream, brackets, consume, observe, ordinal, tape


TARGETS = ("four", "three", "two")
FIXTURES = (b"", b"a", b"\x00", b"\n", b"\r", b"\r\n", b"a\r\nb\n", b"\n\r", b"\r\r\n",
            b"\xe2", b"\xe2\x80", b"\xe2\x80\xa8", b"\xe2\x80\xa9", b"\xe2\x80\xaa",
            b"\xe2\x80\r", b"\xe2\xe2\x80\xa8", b"ab\x00\ncd", b"\r\xe2\x80\xa9\r\n")


def scan_oracle(text):
    starts = [0]
    for i, b in enumerate(text, 1):
        if (b == 10 or (b == 13 and text[i:i + 1] != b"\n")
                or (i >= 3 and text[i - 3:i] in (b"\xe2\x80\xa8", b"\xe2\x80\xa9"))):
            starts.append(i)
    return dict(starts=starts, count=len(starts), everyOther=starts[::2], breaks=starts[1:],
                rank=[bisect.bisect_right(starts, i) - 1 for i in range(len(text) + 1)])


def ordinal_schedule(left, right):
    """Lengths suffice to predict the exact tick of each output independently of its data."""
    incoming, frozen, ready = [0, 0], [0, 0], [0, 0]
    lanes, ticks = (left, right), []
    for t in range(4 * (len(left) + len(right) + 1)):
        for i, data in enumerate(lanes):
            if t < len(data):
                incoming[i] += data[t] is not None
            elif incoming[i] + frozen[i] + ready[i] == 0:
                return ticks, t
        if all(ready) and not any(frozen):
            ticks.append(t)
            for i in range(2):
                ready[i] -= 1
            continue
        for i in range(2):
            if not (ready[i] or frozen[i]):
                frozen[i], incoming[i] = incoming[i], 0
        for i in range(2):
            if frozen[i]:
                frozen[i] -= 1
                ready[i] += 1
                break
    raise AssertionError("queue did not drain")


class Validation(unittest.TestCase):
    def test_equations(self):
        p = parse("""x = prev(byte, 97)
events = when(x == 97, false)
n = length(events)
values = collect(events)
""")
        for target in TARGETS:
            self.assertEqual(run(p, b"aaB", target), dict(n=3, values=[0, 0, 0]))
        for s in ("x = unknown", "x = byte\nx = byte", "x = prev(byte, byte)", "x = byte == 256",
                  "x = prev(byte, -1)", "x = when(byte, byte)", "x = foo.bar()", "x = 0 or true",
                  "x = index(byte)", "x = true\nprint(x)", "x = false and byte", "x = collect(byte)"):
            with self.assertRaisesRegex(Invalid, r"bad.txt:\d+"):
                parse(s, source="bad.txt")

    def test_definitions_and_spans(self):
        g = Graph()
        with g.at("sample.sq:38"):
            x = g.ref("x")
            with self.assertRaisesRegex(Invalid, "sample.sq:38.*unbound"):
                g.finish({})
            g.define("x", g.leaf())
            with self.assertRaisesRegex(Invalid, "duplicate"):
                g.input("x")
            self.assertIsNone(Evaluator(g.finish(dict(x=x))).tick({})["x"])
            g.ref("x", BIT)
            with self.assertRaisesRegex(Invalid, "incompatible"):
                g.finish({})

    def test_dead_cycles(self):
        for hidden, fold in itertools.product((False, True), repeat=2):
            g = Graph(simplify=fold)
            with g.at("cycle.sq:7"):
                x, nil = g.ref("x"), g.leaf()
                bad = g.pair(x, nil)
                g.define("x", g.choose(nil, bad, nil) if hidden else bad)
            with self.assertRaisesRegex(Invalid, "instantaneous cycle.*cycle.sq:7"):
                g.finish(dict(unrelated=nil))
        g = Graph(simplify=True)
        x = g.ref("x", WORD)
        g.define("x", g.op("sub", x, x))
        with self.assertRaisesRegex(Invalid, "instantaneous cycle"):
            g.finish({})

    def test_scope_and_seeds(self):
        g = Graph()
        nil, xs = g.leaf(), g.input("xs")
        leaked = []
        g.case(xs, nil, lambda x, _: leaked.append(g.pair(x, x)) or x)
        with self.assertRaisesRegex(Invalid, "binder"):
            g.finish(dict(bad=leaked[0]))
        with self.assertRaisesRegex(Invalid, "binder"):
            g.case(xs, nil, lambda x, _: g.delay(F, x))
        with self.assertRaisesRegex(Invalid, "binder"):
            g.case(xs, nil, lambda x, _: g.define("leak", x))
        for seed in [xs, (), (None, 42), [F, F]]:
            with self.assertRaisesRegex(Invalid, "literal"):
                g.state(seed)
        with self.assertRaisesRegex(Invalid, "foreign"):
            g.pair(xs, Graph().leaf())
        g = Graph(simplify=True)
        nil = g.leaf()
        with self.assertRaisesRegex(Invalid, "binder"):
            g.case(nil, nil, lambda x, _: g.delay(F, g.choose(nil, x, nil)))

    def test_shapes(self):
        g = Graph()
        for width in (-1, 2, 1.0, False, 2**91):
            with self.assertRaises(Invalid):
                g.state(0, width)
        cell, byte, flag = g.state(0, BYTE), g.input("byte", BYTE), g.const(1, BIT)
        with self.assertRaisesRegex(Invalid, "missing successor"):
            g.finish({})
        with self.assertRaisesRegex(Invalid, "shape"):
            g.drive(cell, flag)
        g.drive(cell, byte)
        with self.assertRaisesRegex(Invalid, "duplicate"):
            g.drive(cell, byte)
        with self.assertRaisesRegex(Invalid, "widths"):
            g.op("eq", flag, byte)
        p = g.finish(dict(x=cell))
        for bad in (-1, 256, "0", True):
            with self.assertRaises(Invalid):
                Reference(p).tick({"byte": bad})
            with self.assertRaises(Invalid):
                pack_inputs({"byte": bad}, {"byte": BYTE})
        for mode in TARGETS:
            with self.assertRaises(Invalid):
                evaluator(bits(p), mode).tick({f"byte.{i}": (T, F) for i in range(8)})
        with self.assertRaises(Decline):
            Graph(limit=0).leaf()


class Machines(unittest.TestCase):
    def test_minimal(self):
        g = Graph()
        x = g.state((T, F))
        g.drive(x, g.pair(g.leaf(), x))
        plan = g.finish(dict(x=x))
        for machine, ops in ((Evaluator(plan), {"pair", "case", "past"}),
                             (evaluator(plan, "two"), {"D", "past"})):
            self.assertEqual(set(machine.plan.stats()["operations"]), ops)
            self.assertLessEqual(len(machine.cells), len(plan.delays) + 2)
            self.assertEqual(machine.tick({})["x"], (T, F))
            self.assertEqual(machine.tick({})["x"], (F, (T, F)))

    def test_nested_case(self):
        g = Graph()
        nil, xs = g.leaf(), g.input("xs")
        result = g.case(xs, nil, lambda x, y: g.case(x, y, lambda a, b: g.pair(y, b)))
        for p in (g.finish(dict(z=result)), simplify(g.finish(dict(z=result)))):
            for mode in TARGETS:
                machine = evaluator(p, mode)
                for x, expected in [(F, F), ((F, T), T), (((F, T), F), (F, T))]:
                    self.assertEqual(machine.tick(dict(xs=x))["z"], expected)

    def test_all_seeds(self):
        seeds = [F]
        for _ in range(3):
            seeds = [F, *itertools.product(seeds, repeat=2)]
        self.assertEqual(len(seeds), 26)
        for seed in seeds:
            g = Graph()
            x = g.state(seed)
            g.drive(x, g.pair(x, g.leaf()))
            for mode in TARGETS:
                machine, expected = evaluator(g.finish(dict(x=x)), mode), seed
                for _ in range(8):
                    self.assertEqual(machine.tick({})["x"], expected)
                    expected = expected, F

    def test_deep(self):
        seed = F
        for _ in range(50_000):
            seed = F, seed
        g = Graph()
        x = g.delay(seed, g.input("x"))
        for mode in TARGETS:
            machine = evaluator(g.finish(dict(x=x)), mode)
            for _ in range(2):
                v = machine.tick(dict(x=seed))["x"]
                for _ in range(50_000):
                    self.assertIs(v[0], F)
                    v = v[1]
                self.assertIs(v, F)

    def test_shared_seed(self):
        # A literal DAG with 2**1024 leaves should cost one pair per level.
        seed = F
        for _ in range(1024):
            seed = seed, seed
        g = Graph()
        x = g.delay(seed, g.input("x"))
        plan = g.finish(dict(x=x))
        for mode in TARGETS:
            m = evaluator(plan, mode)
            self.assertLess(len(m.plan.order), 1040)
            t = m.tick(dict(x=seed))["x"]
            for _ in range(1024):
                self.assertIs(t[0], t[1])
                t = t[0]
            self.assertIs(t, F)

    def test_simultaneous_and_unselected(self):
        g = Graph()
        x, y = g.state(F), g.state(T)
        g.drive(x, y)
        g.drive(y, x)
        t, b = g.input("t"), g.input("b")
        out = g.case(t, g.leaf(), lambda *_: g.delay(F, b))
        plan = g.finish(dict(x=x, y=y, out=out))
        for mode in TARGETS:
            m = evaluator(plan, mode)
            self.assertEqual(m.tick(dict(t=F, b=T)), dict(x=F, y=T, out=F))
            self.assertEqual(m.tick(dict(t=T, b=F)), dict(x=T, y=F, out=T))
            self.assertEqual(m.tick(dict(t=T, b=F)), dict(x=F, y=T, out=F))

    def test_word_laws(self):
        rng = random.Random(333)
        for w in (BIT, BYTE, WORD, 64):
            g = Graph()
            a, b = g.input("a", w), g.input("b", w)
            ops = {k: g.op(k, a, b) for k in ("eq", "lt", "add", "sub", "and", "or", "xor", "shl", "shr")}
            if w == WORD:
                ops["table"] = g.mask(a, 0x8100000000000035)
            p = bits(g.finish(ops))
            cases = [0, 1, (1 << w) - 1, 1 << (w - 1), *[rng.getrandbits(w) for _ in range(8)]]
            for mode in TARGETS:
                m = evaluator(p, mode)
                for x, y in itertools.product(cases, repeat=2):
                    v = m.tick(pack_inputs(dict(a=x, b=y), dict(a=w, b=w)))
                    got = unpack_outputs(v, {k: a.width for k, a in ops.items()})
                    for k in ops:
                        want = (0x8100000000000035 >> (x & 63)) & 1 if k == "table" else arithmetic(k, x, y, w)
                        self.assertEqual(got[k], want, (k, mode, w, x, y))

    def test_boolean_selectors(self):
        g = Graph()
        x, y = g.input("x", BIT), g.input("y", BIT)
        terms = [x, y, g.op("not", x), g.op("not", y), g.const(0, BIT), g.const(1, BIT)]
        raw = g.finish({str(i): g.choose(*args) for i, args in enumerate(itertools.product(terms, repeat=3))})
        ref = Reference(raw)
        for mode in TARGETS:
            m = evaluator(bits(raw), mode)
            for a, b in itertools.product(range(2), repeat=2):
                args = dict(x=a, y=b)
                got = m.tick(pack_inputs(args, dict(x=BIT, y=BIT)))
                self.assertEqual(unpack_outputs(got, dict.fromkeys(raw.outputs, BIT)), ref.tick(args))

    def test_brackets(self):
        inputs = {c: dict(push=T if c in "([" else F, kind=T if c in "[]" else F) for c in "()[]"}
        for mode in TARGETS:
            m = evaluator(brackets(), mode)
            n = 0
            for size in range(7):
                for trace in itertools.product(inputs, repeat=size):
                    m.reset()
                    stack, bad, ok = [], False, T  # empty sequence accepts
                    for c in trace:
                        if c in "([":
                            stack.append(c)
                        elif not stack or stack.pop() != {")": "(", "]": "["}[c]:
                            bad = True
                        ok = m.tick(inputs[c])["ok"]
                    self.assertEqual(ok, F if bad or stack else T, (mode, trace))
                    n += 1
            self.assertEqual(n, 5461)

    def test_tape(self):
        for mode in TARGETS:
            m, position, tape_cells = evaluator(tape(), mode), 0, {}
            rng = random.Random(333)
            for _ in range(3_000):
                right, write = rng.choice([F, T]), rng.choice([F, T, (T, F)])
                self.assertEqual(m.tick(dict(right=right, write=write))["read"], tape_cells.get(position))
                tape_cells[position] = write
                position += 1 if right else -1


class Streams(unittest.TestCase):
    def test_trace_boundary(self):
        self.assertEqual(consume([], collect=["xs"], last=["n"], defaults={"n": 0}), dict(xs=[], n=0))
        with self.assertRaisesRegex(Invalid, "default"):
            consume([], last=["x"])

    def test_tree_on_subclock(self):
        g = Graph()
        stream = Stream(g.input("on", BIT), g.input("x"))
        pairs = stream.zip(stream.previous(T))
        p = observe(g, dict(out=Observation.collect(pairs), n=Observation.length(pairs)))
        widths = {k: p.nodes[i].width for k, i in p.outputs.items()}
        ticks = [dict(on=1, x=F), dict(on=0, x=T), dict(on=1, x=(T, T))]
        for mode in TARGETS:
            m = evaluator(bits(p), mode)
            trace = (unpack_outputs(m.tick(pack_inputs(t, dict(on=BIT, x=TREE))), widths) for t in ticks)
            self.assertEqual(consume(trace, collect=["out"], last=["n"]), dict(out=[(F, T), ((T, T), F)], n=2))

    def test_product_zip(self):
        g = Graph()
        c, item = g.input("on", BIT), g.input("x", BYTE)
        stream = Stream(c, item)
        pair = stream.zip(Stream(c, g.const(0, BIT)))
        p = observe(g, dict(pair=Observation.collect(pair)))
        value = F
        for bit in (1, 0, 0, 0, 0, 0, 1, 1):
            value = (T if bit else F), value
        inputs = dict(on=1, x=131)
        self.assertEqual(Reference(p).tick(inputs)["pair"], (value, F))
        for target in TARGETS:
            machine = evaluator(bits(p), target)
            self.assertEqual(machine.tick(pack_inputs(inputs, dict(on=BIT, x=BYTE)))["pair"], (value, F))

    def test_clocks(self):
        g = Graph()
        a, b = g.input("a", BIT), g.input("b", BIT)
        x, y = g.input("x"), g.input("y")
        left, right = Stream(a, x), Stream(b, y)
        with self.assertRaisesRegex(Invalid, "alignment"):
            left.zip(right)
        same = left.zip(left.map(lambda _: y))
        self.assertEqual(same.clock, a)
        both = left.coincide(right)
        m = Reference(observe(g, dict(both=Observation.collect(both),
                                      length=Observation.length(left), same=Observation.collect(same))))
        for i, (ai, bi) in enumerate(((1, 0), (0, 1), (1, 1))):
            tick = m.tick(dict(a=ai, b=bi, x=F, y=T))
            self.assertEqual(tick["length"], 1 + (i == 2))
            self.assertEqual(tick["both.present"], int(i == 2))
            self.assertEqual(tick["same.present"], ai)
            self.assertEqual(tick["same"], (F, T))

    def test_subclock_and_liveness(self):
        g = Graph()
        c, x = g.input("c", BIT), g.input("x", BYTE)
        s = Stream(c, x)
        prev = s.previous(77)
        filt = s.where(lambda v: g.op("lt", v, g.const(10, BYTE)))
        length = Observation.length(s.map(lambda v: g.op("add", v, v)))
        p = observe(g, dict(old=Observation.collect(prev), size=length, small=Observation.length(filt)))
        self.assertIsNone(Reference(p.live(["size"])).tick(dict(c=0)).get("old"))
        self.assertEqual(Reference(p.live(["size"])).tick(dict(c=0)), dict(size=0))
        with self.assertRaises(Invalid):
            Reference(p.live(["small"])).tick(dict(c=1))
        m = Reference(p)
        for i, (tick, val, old) in enumerate([(1, 3, 77), (0, 7, 3), (0, 99, 3), (1, 21, 3), (1, 0, 21)]):
            r = m.tick(dict(c=tick, x=val))
            self.assertEqual((r["old"], r["old.present"], r["small"]), (old, tick, 1 + (i == 4)))

    def test_history(self):
        self.assertEqual(scanner(["count"], history=False).stats()["state_bits"], 57)
        self.assertEqual(scanner(["count"]).stats()["state_bits"], 42)
        g = Graph()
        b = g.input("b", BYTE)
        y = g.delay(128, g.delay(1, b))
        p = g.finish(dict(ok=g.op("eq", y, g.const(128, BYTE))))
        m = Reference(simplify(p, history=True))
        self.assertEqual([m.tick(dict(b=x))["ok"] for x in (128, 127, 0, 0)], [1, 0, 1, 0])

    def test_scanner(self):
        for history in (False, True):
            for mode in TARGETS:
                for text in FIXTURES:
                    self.assertEqual(scan(text, history=history, target=mode), scan_oracle(text), (history, mode, text))

    def test_erased_and_shared_payloads(self):
        text = b"a\r\nb\n"
        values = dict(index=[0, 3, 5], byte=[97, 98, 0], prev=[0, 10, 10], true=[1, 1, 1])
        for mode in TARGETS:
            for payload, expected in values.items():
                count = scanner(["count"], payload=payload)
                self.assertEqual(count.stats()["state_bits"], 42)
                self.assertEqual(run(count, text, mode), {"count": 3})
                both = scanner(["count", "starts"], payload=payload)
                self.assertEqual(run(both, text, mode), {"count": 3, "starts": expected})
            self.assertEqual(run(scanner(["count"], initial=False), text, mode), {"count": 2})

    @staticmethod
    def lane(t, trace):
        x = trace[t] if t < len(trace) else None
        return (F if x is None else (T if x else F, F)), T if t == len(trace) else F

    def check_fifo(self, m, left, right):
        m.reset()
        out, times = [], []
        for t in range(4 * (len(left) + len(right) + 1)):
            a, ae = self.lane(t, left)
            b, be = self.lane(t, right)
            tick = m.tick(dict(left=a, left_end=ae, right=b, right_end=be))
            self.assertIs(tick["invalid"], F)
            if tick["event"]:
                pair, tail = tick["event"]
                self.assertIs(tail, F)
                out.append(pair)
                times.append(t)
            if tick["done"]:
                break
        else:
            self.fail("queue failed to drain")
        self.assertEqual(out, list(zip(*([T if v else F for v in x if v is not None] for x in (left, right)))))
        self.assertEqual((times, t), ordinal_schedule(left, right))

    def test_ordinal(self):
        traces = [s for n in range(5) for s in itertools.product([None, 0, 1], repeat=n)]
        self.assertEqual(len(traces), 121)
        machines = [evaluator(ordinal(), mode) for mode in TARGETS]
        for left, right in itertools.product(traces, repeat=2):
            for m in machines:
                self.check_fifo(m, left, right)

    def test_skew(self):
        for mode in TARGETS:
            m = evaluator(ordinal(), mode)
            a, b = [0, 0, 1, 1, 0] * 2000, [1, 0, 0, 1] * 2500
            late = [None] * len(a)
            for x, y in ((a, late + b), (late + b, a), (a, b), (b, [None] * 5000 + a[:121])):
                self.check_fifo(m, x, y)
            if mode == "four":
                self.check_fifo(m, a * 2, late * 2 + b * 2)

    def test_closed(self):
        for mode in TARGETS:
            m = evaluator(ordinal(), mode)
            for same_tick in (False, True):
                m.reset()
                if not same_tick:
                    m.tick(dict(left=F, left_end=T, right=F, right_end=F))
                bad = m.tick(dict(left=(F, F), left_end=T if same_tick else F, right=T, right_end=F))
                self.assertIsNotNone(bad["invalid"])
                end = m.tick(dict(left=F, left_end=F, right=T, right_end=F))
                self.assertEqual(end, dict(event=F, done=T, invalid=T))


if __name__ == "__main__":
    unittest.main()
