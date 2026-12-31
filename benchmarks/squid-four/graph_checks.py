"""Record graph size and repeat deterministic checks. Times describe this host only."""
import argparse
import json
from pathlib import Path
import resource
import subprocess
import sys
import time
import unittest

from common import FOUR  # puts the prototype on the module path
from graph import BIT, Graph
from lower import bits, reduce_tree
from streams import ordinal, brackets


def sticky(n):
    g = Graph()
    parity = g.const(0, BIT)
    for i in range(n):
        old = g.state(0, BIT)
        g.drive(old, g.op("or", old, g.input(str(i), BIT)))
        parity = g.op("xor", parity, old)
    return g.finish(dict(parity=parity))


def stress(n):
    t = time.perf_counter_ns()
    words = sticky(n)
    expanded = bits(words)
    plan = reduce_tree(expanded)
    build_ns = time.perf_counter_ns() - t
    elapsed = []
    for _ in range(10):
        start = time.perf_counter_ns()
        live = plan.live()
        elapsed.append(time.perf_counter_ns() - start)
        assert live.order == plan.order
    assert words.stats()["state_bits"] == n
    assert len(plan.delays) in range(n, n + 3)
    print(json.dumps(dict(bits=n, words=words.stats(), expanded=expanded.stats(), three=live.stats(),
                          build_ns=build_ns, live_ns=elapsed, peak_kib=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss)))


class Checks(unittest.TextTestResult):
    def startTest(self, test):
        super().startTest(test)
        self.start = time.perf_counter_ns()

    def addSuccess(self, test):
        print(json.dumps(dict(test=test.id(), passed=True, ns=time.perf_counter_ns() - self.start)), flush=True)
        super().addSuccess(test)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--bits", type=int)
    args = cli.parse_args()
    if args.bits:
        stress(args.bits)
    else:
        for name, plan in [("brackets", brackets()), ("ordinal", ordinal())]:
            print(json.dumps(dict(name=name, graphs={k: reduce_tree(plan, k).stats()
                                                       for k in ("four", "three", "two")})), flush=True)
        suite = unittest.defaultTestLoader.discover(str(FOUR))
        result = unittest.TextTestRunner(resultclass=Checks).run(suite)
        if not result.wasSuccessful():
            sys.exit(1)
        for n in (16, 256, 1024, 4096, 16384):
            subprocess.run([sys.executable, Path(__file__), "--bits", str(n)], check=True)
