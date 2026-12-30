"""Cross-check the bounded checker against direct evaluation and the RFC's oracle."""
from itertools import combinations, product
import json
from pathlib import Path
import random
import unittest

from exact import Checker, Limits, run
import oracle


def encode(program):
    return "\n".join(map(json.dumps, program)).encode()


def slot(i):
    return ["slot", i]


def tag(i):
    return ["tag", i]


def comparator(d):
    assert d >= 4
    rows = [tag(0), slot(0)]
    for i in range(1, 4):
        tests = list(range(i)) + (list(range(4, d)) if i == 3 else [])
        rows.append(["if", [[slot(j), tag(0)] for j in tests], slot(i), tag(0)])
    terms = []
    for mask in range(15):
        terms.append([1 if mask.bit_count() % 2 else -1, len(rows)])
        parts = [[1, i + 1] for i in range(4) if mask & (1 << i)]
        rows.append(["pack", [[1 - len(parts), 0]] + parts])
    return [[["EQ", "GT", "LT"], list(map(str, range(d)))], *rows, ["share", terms, 4]]


def stages(n):
    rows = [tag(0)]
    for i in range(n):
        rows.append(["if", [[slot(j), tag(0)] for j in range(i)], slot(i), tag(0)] if i else slot(0))
        rows.append(["pack", [[1, len(rows) - 1], [1, len(rows) - 2], [-1, 0]]])
    return [[["F", "T"], list(map(str, range(n)))], *rows, ["infer", [[1, len(rows) - 1]]]]


IDENTITY = Path(__file__).with_name("identity.jsonl").read_bytes()
BOOL = [["F", "T"], ["x"]]


class Exact(unittest.TestCase):
    def test_identity(self):
        r = run(IDENTITY, diagnostic=True)
        self.assertEqual((r["supported"], r["defect"], r["witness"]), (1, 4, [(0,), (1,)]))
        self.assertEqual(dict(r["replies"]), {(0, 0): 1, (1, 1): 1, (1, 0): -1})
        src = list(map(json.loads, IDENTITY.splitlines()))
        src[-1:] = [["pack", [[1, 3]]], slot(0), ["share", [[1, 4]], 32]]
        proof = Checker()
        self.assertEqual(proof.check(src)["status"], "proved")
        self.assertEqual(proof.gram[-1][-2], 2)  # packed identity agrees with a later primitive
        self.assertEqual(proof.replies({3: 1}, [(0,), (1,)]), {(0, 1): 1})
        self.assertEqual(proof.replies(proof.definitions[3], [(0,), (0,)]), {(0, 0): 1})
        # Same branch twice and two independent binds give different answers.
        _, p = oracle.interpret(list(map(json.loads, IDENTITY.splitlines())))
        independent = oracle.group((a * b, (x[0], y[1])) for x, a in p.items() for y, b in p.items())
        self.assertEqual(independent, {(0, 1): 1})
        self.assertNotEqual(independent, oracle.project(p, [0, 1]))

    def test_hollow_triangle(self):
        p = {tuple(map(int, key)): n for n, keys in [(1, "001 010 100 111"), (-1, "011 101 110")]
             for key in keys.split()}
        for pair in combinations(range(3), 2):
            self.assertEqual(oracle.project(p, pair), {(0, 0): 1})
        self.assertEqual(oracle.group((n, 0 if a or b else c) for (a, b, c), n in p.items()), {1: 1})
        self.assertEqual(oracle.unpack(p), (0, 0, 0))
        # A guard and then an arm count even if the final projection erases the guard.
        x, y = ["read", "a", 0], ["read", "b", 1]
        client = ["if", x, ["literal"], ["then", y, ["read", "a", 2]]]
        self.assertTrue(oracle.bound(client, "a", 2))
        self.assertFalse(oracle.bound(["alias", "b", "a", client], "a", 2))
        self.assertTrue(oracle.bound(["if", ["literal"], x, x], "a", 1))
        for kind in ("loop", "escape", "unknown", "foreign", "inspect"):
            self.assertFalse(oracle.bound([kind], "a", 32))
            self.assertTrue(oracle.bound([kind], "a", "unlimited"))

    def test_all_sharing_families_on_five_keys(self):
        # Every downward-closed family with all singletons is determined by
        # its antichain of minimal forbidden sets. Construct and project it.
        def antichains(available):
            yield ()
            for i, mask in enumerate(available):
                rest = [t for t in available[i+1:] if t & mask != mask]
                for tail in antichains(rest):
                    yield (mask, *tail)

        masks = range(32)
        keys = [tuple(i for i in range(5) if mask >> i & 1) for mask in masks]
        total = 0
        for forbidden in antichains([s for s in masks if s.bit_count() >= 2]):
            terms = [(1, (0,) * 5)]
            for support in forbidden:
                for t in masks:
                    if t & support == t:
                        terms.append(((-1) ** (support ^ t).bit_count(),
                                      tuple(t >> i & 1 for i in range(5))))
            p = oracle.group(terms)
            for s in masks:
                safe = not any(s & f == f for f in forbidden)
                self.assertEqual(not oracle.defect(oracle.project(p, keys[s])), safe)
                total += 1
        self.assertEqual(total, 220608)

    def test_structural_cases(self):
        # The structural path uses distinct canonical keys. Signed single-key
        # replacements are an independent way to check their correspondence.
        for keys in ([0], [1, 0], [0, 1, 2], [1, 1]):
            rows = [tag(0)] + [["if", [[slot(0), tag(k)]], tag(i + 1), tag(0)]
                               for i, k in enumerate(keys)]
            terms = [[1 - len(keys), 0]] + [[1, i + 1] for i in range(len(keys))]
            src = [[list("ABCD"), ["key"]], *rows, ["result", terms]]
            proof = Checker()
            self.assertEqual(proof.check(src)["status"] == "proved", len(keys) == len(set(keys)))
            if len(keys) == len(set(keys)):
                for k in range(4):
                    winner = keys.index(k) + 1 if k in keys else 0
                    self.assertEqual(proof.replies(proof.linear(terms), [(k,)]), {(winner,): 1})

    def test_large_integers_and_errors(self):
        def report(*program, **options):
            return run(encode([BOOL, tag(0), tag(1), *program]), **options)

        c = 1 << 31
        bad = [[c, 0], [1 - c, 1]]
        r = report(["result", bad], diagnostic=True)
        self.assertEqual(r["status"], "insufficient_grade")
        self.assertGreater(r["defect"], 0)
        self.assertEqual(r["defect"] % (1 << 32), 0)
        self.assertEqual(report(["pack", bad], ["result", [[1, 0]]])["status"], "invalid_pack")
        program = encode([BOOL, tag(0), tag(1), ["pack", bad], ["result", [[1, 0]]]])
        result = run(program, diagnostic=True)
        self.assertEqual((result["status"], result["row"], result["witness"]), ("invalid_pack", 2, [(0,)]))
        self.assertEqual(dict(result["replies"]), {(0,): c, (1,): 1 - c})
        self.assertEqual(json.loads(program[slice(*result["span"])]), ["pack", bad])
        interrupted = run(program, Limits(witness_steps=0), diagnostic=True)
        self.assertEqual(interrupted["status"], "inconclusive")
        self.assertNotIn("defect", interrupted)
        huge = 1 << 3000
        self.assertEqual(report(["if", [[slot(0), slot(0)]], tag(0), tag(1)],
                                ["infer", [[huge, 0], [1 - huge, 2]]])["supported"], "unlimited")
        self.assertEqual(report(["result", [[2, 0]]])["status"], "mass_failure")
        for bad_row in (["if", [], tag(0), tag(0)], slot(-1), tag(2), ["linear", [[1, 2]]],
                        ["pack", []], ["linear", [[0.1, 1]]], tag(True)):
            r = report(bad_row, ["infer", [[1, 0]]])
            self.assertEqual((r["status"], r["line"], r["row"]), ("invalid_ir", 4, 2))
        for k in (0, 33, 1.0, False):
            self.assertEqual(report(["share", [[1, 0]], k])["status"], "invalid_ir")
        for domain in ([[], ["x"]], [["F", "F"], ["x"]], [["F"], []]):
            self.assertEqual(run(encode([domain, tag(0), ["infer", [[1, 0]]]]))["status"], "invalid_ir")
        self.assertEqual(report(["if", [[["or", 0], tag(0)]], tag(0), tag(1)],
                                ["result", [[1, 2]]])["status"], "unsupported")
        for key in ("bits", "pairs", "counts", "source_bytes", "rows", "work", "literal_bits", "witness_steps"):
            r = run(IDENTITY, Limits(**{key: 0}), diagnostic=True)
            self.assertEqual((r["status"], r["reason"]), ("inconclusive", key))
            self.assertNotIn("supported", r)

    def test_comparator(self):
        for d in [4, 8, 64, 512]:
            program = comparator(d)
            proof = Checker()
            result = proof.check(program)
            n = 3 ** d
            self.assertEqual(result["defect"], 14 * 24 * (2*n//3) * (2*n//9) * (2*n//27) * 2)
            self.assertEqual(result["supported"], 3)
            self.assertEqual(proof.counts, 46)
            c = proof.linear(program[-1][1])
            self.assertEqual([proof.defect(c, k) for k in (1, 2, 3)], [0, 0, 0])
            calls = [tuple(int(i == j) for j in range(d)) for i in range(4)]
            self.assertGreater(oracle.defect(proof.replies(c, calls)), 0)
            for subset in combinations(calls, 3):
                self.assertEqual(oracle.defect(proof.replies(c, subset)), 0)
            if d <= 8:
                self.assertEqual(proof.witness(c, 4), calls[::-1])
        proof = Checker()
        self.assertEqual(proof.check(stages(96))["supported"], "unlimited")
        self.assertEqual(proof.counts, 40756)

    def test_tiny_domains(self):
        randomizer = random.Random(333)
        for _ in range(600):
            q, d = randomizer.choice([(1, 2), (2, 1), (2, 2), (3, 1)])
            domain = [list(map(str, range(q))), list(map(str, range(d)))]
            atoms = [slot(i) for i in range(d)] + [tag(i) for i in range(q)]
            pick = lambda: randomizer.choice(atoms)
            rows = atoms.copy()
            for _ in range(randomizer.randint(1, 5)):
                guard = [[pick(), pick()] for _ in range(randomizer.randint(1, 3))]
                rows.append(["if", guard, pick(), pick()])
            rows.append(["pack", [[1, randomizer.randrange(len(rows))]]])
            rows.append(["linear", [[2, len(rows) - 1], [-1, 0]]])
            terms = [[randomizer.randint(-3, 3), randomizer.randrange(len(rows))]
                     for _ in range(randomizer.randint(1, 5))]
            terms.append([1 - sum(c for c, i in terms), randomizer.randrange(len(rows))])
            program = [domain, *rows, ["infer", terms]]
            calls, p = oracle.interpret(program)
            proof = Checker()
            result = proof.check(program)
            c = proof.linear(terms)
            self.assertEqual(proof.replies(c, calls), p)
            for k in [1, 2, 3, 4, 32]:
                defect = oracle.total(p, len(calls), k)
                self.assertEqual(proof.defect(c, k), defect)
                self.assertEqual(result["supported"] == "unlimited" or result["supported"] >= k, defect == 0)
            if result["supported"] != "unlimited":
                k = result["supported"] + 1
                first = next(t for t in product(range(len(calls)), repeat=k) if oracle.defect(oracle.project(p, t)))
                self.assertEqual(proof.witness(c, k), [calls[i] for i in first])


if __name__ == "__main__":
    unittest.main()
