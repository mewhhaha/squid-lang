"""Cross-check the manual port boundaries independently of the Squid-TS checkout."""
import unittest

from graph import Reference
from lower import bits, evaluator, pack_inputs, unpack_outputs
from slices import candidate, errors, modifiers, move_references, probe


class Slices(unittest.TestCase):
    def agree(self, plan, cases):
        inputs = {n.data: n.width for n in plan.nodes if n.op == "port"}
        outputs = {k: plan.nodes[i].width for k, i in plan.outputs.items()}
        expanded = bits(plan)
        models = [evaluator(expanded, target) for target in ("three", "four", "two")]
        reference = Reference(plan)
        for values, expected in cases:
            self.assertEqual(reference.tick(values), expected)
            for m in models:
                self.assertEqual(unpack_outputs(m.tick(pack_inputs(values, inputs)), outputs), expected)

    def test_parser(self):
        for prefix in (0, 1):
            self.agree(errors(), [(dict(start=x, prefix_accepts=p), {"error.present": emit, "error": x})
                                  for x, p, emit in [(0, prefix, prefix), (0, 1, 0), (1, 0, 1), (0, 0, 1)]])
        self.agree(move_references(), [(dict(old=x, at=7, delta=3), dict(place=y))
                                       for x, y in [(6, 6), (7, 10), (8, 11), (0xffffffff, 2)]])
        self.agree(modifiers([0, 12, 14]), [(dict(keyword=x, node=x + 1),
                                             {"error.present": int(x not in (0, 12, 14)), "error": x + 1})
                                            for x in range(16)])

    def test_binder(self):
        self.agree(probe(), [(dict(first=19, hash=0xfffffffe, mask=7), dict(slot=x))
                             for x in (25, 26, 19, 20, 21, 22, 23, 24)])
        self.agree(candidate(), [(dict(want=18, item=k, position=i),
                                  {"match.present": int(k == 18), "match": i})
                                 for i, k in enumerate([8, 18, 19, 18, 8, 0])])
