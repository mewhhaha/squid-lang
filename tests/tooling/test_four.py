"""Smoke-test the opt-in evaluator without requiring a Squid-TS checkout."""
import json
from pathlib import Path
import subprocess
import sys
import unittest


def run_four(*args):
    program = Path(__file__).resolve().parents[2] / "compiler-four/four.py"
    return json.loads(subprocess.check_output([sys.executable, program, *args], input=b"a\r\nb\n"))


class SquidFour(unittest.TestCase):
    def test_default_target(self):
        stats = run_four("--stats", "--observe", "count")
        self.assertEqual(set(stats["three"]["operations"]), {"port", "past", "case", "pair"})
        self.assertEqual(stats["words"]["state_bits"], 42)
        two = run_four("--stats", "--observe", "count", "--target", "two")["two"]["operations"]
        self.assertEqual(set(two), {"D", "past", "port"})
        self.assertLessEqual(two["D"], 310)
        self.assertLessEqual(two["past"], 44)
        self.assertEqual(run_four("--observe", "count", "--observe", "starts"), dict(count=3, starts=[0, 3, 5]))

    def test_encodings(self):
        expected = dict(starts=[0, 3, 5], count=3, rank=[0, 0, 0, 1, 1, 2], everyOther=[0, 5], breaks=[3, 5])
        for target in ("three", "four", "two"):
            with self.subTest(target=target):
                self.assertEqual(run_four("--target", target), expected)
