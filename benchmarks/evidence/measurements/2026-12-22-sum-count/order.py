"""Trace all balanced orders in an empty directory with the both compiler."""
import csv
from itertools import permutations
import os
import re
from pathlib import Path
import subprocess
import sys

root, compiler, aot = map(Path, sys.argv[1:])
profile = Path(__file__).resolve().parents[1] / "2026-12-22-pair-profile"
fixture = (root / "compiler-goose/tests/fixtures/consumer_nested.sq").read_text()
os.environ.update(DEBUGINFOD_URLS="", MIN_LOOP_SPAN="100")
subprocess.run(["cc", "-O2", profile / "measure.c", "-ldl", "-o", "measure"], check=True)
out = csv.writer(sys.stdout, lineterminator="\n")
out.writerow(["first", "second", "third", "fourth", "instructions", "stack_stores", "update"])
variables = dict(sum="total", count="size", min="lo", max="hi")
for order in permutations(variables):
    names = iter(order)
    program = re.sub(r"consume\.(sum|count|min|max) ", lambda _: f"consume.{next(names)} ", fixture)
    a, b, c, d = (variables[name] for name in order)
    program = program.replace("((total, size), (lo, hi))", f"(({a}, {b}), ({c}, {d}))")
    Path("order.sq").write_text(program)
    with open("order.alloc", "w") as log:
        subprocess.run([compiler, "build-project", "order.sq", "order.wasm", "--std-root", root / "std",
                        "--prelude", root / "std/prelude.sq", "--report-alloc"],
                       check=True, stdout=log, stderr=log)
    assert Path("order.alloc").read_text().count("reason=live_add_") == 2
    subprocess.run([aot, "order.wasm", "--backend", "x64", "--cdylib", "-o", "./order.so"], check=True)
    trace = subprocess.check_output(["gdb", "-q", "-nx", "-batch", "-x", profile / "trace.py",
                                     "--args", "./measure", "4", "1", "./order.so"],
                                    stderr=subprocess.STDOUT, text=True)
    counts = trace.splitlines()[-1].split(",")
    lines = Path("order.so.trace").read_text().splitlines()
    stores = [i for i, line in enumerate(lines) if "mov    QWORD PTR [rbp-" in line]
    assert len(stores) == int(counts[3]) == 1
    update = " ".join(lines[stores[0] - 1].split()[1:])
    out.writerow([*order, counts[1], counts[3], update])
