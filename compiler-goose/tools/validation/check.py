# /// script
# requires-python = ">=3.11"
# dependencies = ["z3-solver==5.5.0.0"]
# ///
"""Opt-in translation checks. Run with uv run --no-project from the repo root."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile
import time

import z3

SOURCE = Path(__file__).with_name("rewrites.sq")
X = z3.BitVec("x", 32)
MIN = z3.BitVecVal(1 << 31, 32)
# Independent source expressions and a mutation of each emitted instruction stream.
# The shuffled lanes are [8, 2, 7, x]. Division truncates towards zero.
CASES = {
    "times": (X * 8, True, "i32.const 3", "i32.const 4"),
    "shift": (z3.UDiv(X, 8), True, "i32.shr_u", "i32.shr_s"),
    "mask": (z3.URem(X, 16), True, "i32.const 15", "i32.const 14"),
    "divide": (z3.UDiv(17, X), X != 0, "i32.div_u", "local.get 0 i32.eqz i32.or i32.div_u"),
    "signed": (MIN / X, z3.And(X != 0, X != -1), "i32.div_s", "mutant.div_no_overflow_trap"),
    "lanes": (49 + X * 7, True, "28 29 30 31", "24 25 26 27"),
}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def lanes(value, width):
    return [z3.Extract(i + width - 1, i, value) for i in range(0, 128, width)]


def interpret(code):
    stack, slots, defined = [], {0: X}, z3.BoolVal(True)
    for line in code.splitlines():
        words = line.partition(";;")[0].strip().split()
        if not words or words[0] in ("(local", "block", "end"):
            continue
        op, *args = words
        if op == "return":
            break
        if op == "local.get":
            stack.append(slots[int(args[0])])
        elif op == "local.set":
            slots[int(args[0])] = stack.pop()
        elif op == "i32.const":
            stack.append(z3.BitVecVal(int(args[0]), 32))
        elif op == "i32.eqz":
            stack.append(z3.If(stack.pop() == 0, z3.BitVecVal(1, 32), z3.BitVecVal(0, 32)))
        elif op == "i32x4.splat":
            stack.append(z3.Concat(*([stack.pop()] * 4)))
        elif op == "i32x4.replace_lane":
            item = stack.pop()
            v = lanes(stack.pop(), 32)
            v[int(args[0])] = item
            stack.append(z3.Concat(*reversed(v)))
        elif op == "i32x4.extract_lane":
            stack.append(lanes(stack.pop(), 32)[int(args[0])])
        elif op == "i8x16.shuffle":
            b, a = stack.pop(), stack.pop()
            src = lanes(a, 8) + lanes(b, 8)
            stack.append(z3.Concat(*(src[int(i)] for i in reversed(args))))
        else:
            b, a = stack.pop(), stack.pop()
            if op in ("i32.div_u", "i32.div_s", "mutant.div_no_overflow_trap"):
                defined = z3.And(defined, b != 0)
                if op == "i32.div_s":
                    defined = z3.And(defined, z3.Or(a != MIN, b != -1))
            stack.append({
                "i32.add": lambda: a + b, "i32.sub": lambda: a - b,
                "i32.mul": lambda: a * b, "i32.and": lambda: a & b,
                "i32.or": lambda: a | b, "i32.shl": lambda: a << (b & 31),
                "i32.shr_u": lambda: z3.LShR(a, b & 31),
                "i32.shr_s": lambda: a >> (b & 31),
                "i32.div_u": lambda: z3.UDiv(a, b), "i32.div_s": lambda: a / b,
                "mutant.div_no_overflow_trap": lambda: a / b,
            }[op]())
    (result,) = stack
    return result, defined


def check(code, spec, valid):
    try:
        actual, defined = interpret(code)
        solver = z3.SolverFor("QF_BV")
        solver.set(timeout=2000, rlimit=2_000_000)
        solver.add(z3.Or(defined != valid, z3.And(defined, actual != spec)))
        start = time.perf_counter_ns()
        result = solver.check()
        row = dict(us=(time.perf_counter_ns() - start) // 1000)
        if result == z3.unsat:
            return dict(row, verdict="proved")
        if result == z3.sat:
            return dict(row, verdict="counterexample",
                        x=solver.model().eval(X, model_completion=True).as_long())
        reason = solver.reason_unknown()
        return dict(row, verdict="timeout" if "timeout" in reason else "unknown", reason=reason)
    except (ValueError, KeyError, IndexError) as err:
        return dict(verdict="unsupported", reason=str(err))
    except z3.Z3Exception as err:
        return dict(verdict="error", reason=str(err))


def expected(expr, valid, x):
    def evaluate(term):
        return z3.simplify(z3.substitute(term, (X, z3.BitVecVal(x, 32))))
    return evaluate(expr).as_long() if valid is True or z3.is_true(evaluate(valid)) else None


# Instantiate afresh after traps. Compare the public ABI too, outside the proof.
RUNNER = """
const fs = require('node:fs');
const module_ = new WebAssembly.Module(fs.readFileSync(process.argv[1]));
for (const [name, x, want] of JSON.parse(fs.readFileSync(0))) {
  const e = new WebAssembly.Instance(module_).exports;
  let got = null;
  try { got = e[name](x) >>> 0; }
  catch (error) { if (!(error instanceof WebAssembly.RuntimeError)) throw error; }
  require('node:assert').strictEqual(got, want, name + '(' + x + ')');
}
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, default=Path("compiler-goose/build/squidc-goose"))
    compiler = parser.parse_args().compiler
    start = time.perf_counter()
    rows, probes = {}, []
    with tempfile.TemporaryDirectory() as tmp:
        wasm = Path(tmp) / "probe.wasm"
        subprocess.run([compiler, "build-project", SOURCE, wasm, "--std-root", "std",
                        "--prelude", "std/prelude.sq"], check=True, stdout=subprocess.DEVNULL)
        wat = subprocess.check_output(["wasm2wat", wasm], text=True)
        for name, (spec, valid, before, after) in CASES.items():
            body = re.search(r"^  \(func \$named\." + name + r"#\d+ [^\n]*\n(.*?)\)\n(?=  \()",
                             wat, re.M | re.S)
            if not body:
                rows[name] = dict(verdict="unsupported", reason="missing body")
                continue
            code = body[1]
            row = rows[name] = dict(check(code, spec, valid), body=digest(code.encode()))
            mutant = code.replace(before, after.replace(" i32.", "\ni32."), 1)
            row["mutation"] = dict(check(mutant, spec, valid), before=before, after=after)
            xs = {0, 1, 2, 7, 8, 15, 16, 0x7fffffff, 0x80000000, 0xffffffff}
            if "x" in row["mutation"]:
                xs.add(row["mutation"]["x"])
            for x in sorted(xs):
                probes.append([name, x, expected(spec, valid, x)])
        subprocess.run(["node", "-e", RUNNER, wasm], input=json.dumps(probes), text=True, check=True)
        print(json.dumps(dict(semantics="squid-i32-shuffle-v1", compiler=digest(compiler.read_bytes()),
                              source=digest(SOURCE.read_bytes()), wasm=digest(wasm.read_bytes()),
                              z3=z3.get_version_string(), executions=len(probes), cases=rows,
                              wall_ms=round((time.perf_counter() - start) * 1000, 2)), indent=2))
    if any(r["verdict"] != "proved" or r["mutation"]["verdict"] != "counterexample"
           for r in rows.values()):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
