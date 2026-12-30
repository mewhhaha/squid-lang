"""Measure mathematical checking separately from parsing, witness extraction and the compiler."""
import gc
import json
import time
import tracemalloc

from exact import Checker
from test_exact import comparator, stages


def measure(program, repeats=7):
    samples = []
    for _ in range(repeats + 1):
        gc.collect()
        start = time.perf_counter_ns()
        proof = Checker()
        result = proof.check(program)
        samples.append(time.perf_counter_ns() - start)
    tracemalloc.start()
    proof = Checker()
    assert proof.check(program) == result
    _, peak = tracemalloc.get_traced_memory()
    tracemalloc.stop()
    return dict(result=result, peak_python_bytes=peak, check_ns=samples[1:], **proof.stats())


if __name__ == "__main__":
    for kind, build, sizes in [("comparator", comparator, [4, 8, 64, 512]),
                               ("nested", stages, [8, 32, 96])]:
        for n in sizes:
            print(json.dumps(dict(kind=kind, size=n, **measure(build(n)))), flush=True)
