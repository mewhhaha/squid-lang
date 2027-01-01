"""Language checks without a compiler or client checkout."""
import unittest

from programs import HERE
from views import lower, parse


class ViewTests(unittest.TestCase):
    def test_composition(self):
        plan = parse((HERE / "joined.view").read_text())
        self.assertEqual([(s.name, s.rank) for s in plan.sources], [("left", 2), ("right", 2)])
        self.assertEqual(plan.body.sources[0].rank, 1)
        self.assertEqual(plan.body.body.rank, 0)
        code = lower((HERE / "joined.view").read_text())
        self.assertEqual(code.count("for "), 4)
        self.assertEqual(code.count("break"), 4)
        self.assertIn("if answer1 == false:", code)
        self.assertNotIn("#[", code)
        self.assertNotIn("iter.", code)

    def test_alpha_renaming_and_order(self):
        self.assertEqual(lower("all(any(test(a) for a in b) for b in left)"),
                         lower("all(any(test(item0) for item0 in answer1) for answer1 in left)"))
        plan = parse("any(all(test(c) for c in r) for r in chain(chain(right, left), right))")
        self.assertEqual([x.name for x in plan.sources], ["right", "left", "right"])

    def test_declines(self):
        for source in [
            "test(left)", "test(c)", "any(test(r) for r in left)",
            "any(all(test(c) for c in r) for r in unknown)",
            "any(all(test(c) for c in r) for r in left if log(r))",
            "any(all(test(c) for c in chain(left, r)) for r in left)",
            "any(all(test(c) for c in r) for r in mutate(left))",
            "any(all(test(c) for c in r) for r in left.copy())",
            "any(all(test(c) for c in r) for r in left for s in right)",
            "any(all(test(c) for c in r) for r in left, limit=1)",
            "any(all(test(c) for c in r) for r in left)" + " " * 1024,
        ]:
            with self.subTest(source=source), self.assertRaises((ValueError, SyntaxError)):
                lower(source)

    def test_expansion_bound(self):
        def repeat(name):
            item = name
            for _ in range(10):
                item = f"chain({item}, {name})"
            return item

        with self.assertRaisesRegex(ValueError, "expansion budget"):
            lower(f"any(all(test(c) for c in {repeat('r')}) for r in {repeat('left')})")


if __name__ == "__main__":
    unittest.main()
