from pathlib import Path
import unittest

from scoped_indices import elaborate


EXAMPLE = Path(__file__).with_name("queue.scope").read_text()


class ScopeChecks(unittest.TestCase):
    def test_queue_preserves_owner_after_update_and_append(self):
        source, proofs = elaborate(EXAMPLE)
        self.assertIn("if id >= nodes.length", source)
        self.assertEqual([item["access"] for item in proofs], ["nodes[id]", "nodes[queue[0]]"])

    def test_rejects_wrong_owner_even_at_the_same_length(self):
        bad = EXAMPLE.replace("return nodes[", "let other = #[10, 20]\nreturn other[")
        with self.assertRaisesRegex(ValueError, "belongs|index into nodes"):
            elaborate(bad)

    def test_rejects_shrink_and_invalid_queue_writes(self):
        for change in ("nodes := self.truncate 1", "queue := self.push 99",
                       "let other = #[0]\nlet other_id = other.index 0\nqueue := self.push other_id"):
            with self.subTest(change=change), self.assertRaises(ValueError):
                elaborate(EXAMPLE.replace("return ", change + "\nreturn "))


if __name__ == "__main__":
    unittest.main()
