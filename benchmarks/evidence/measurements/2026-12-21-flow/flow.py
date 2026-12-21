"""Compare an experimental switch or two release compilers on the same inputs."""
import csv
import json
import os
from pathlib import Path
import random
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "2026-12-21-lighting"))
from paired import INK, ROOT, command, digest
from summary import read, report

STRICT = "--require-index-proofs"
RUNTIME = "--runtime-index-checks"
SWITCH = "SQUID_FLOW_PROBE"
HEADER = "func read (xs: #[U32]) -> (ys: #[U32]) -> (i: U32) -> (j: U32) -> (flag: Bool): U32 =>"
MAIN = "io main (x: U32): U32 => read #[11, 22, 33] #[44] x 1 (x == 0)"
BOTH = "if i >= xs.length or j >= xs.length: return 0"
ONE = "if i >= xs.length: return 0"
REST = "if i > xs.length or j >= xs.length - i: return 0"
CHOICE = "let k = if flag then i else j"
REVERSE = "return xs[xs.length - 1 - i]"
OFFSET = "return xs[i + j]"

# All index cases must otherwise type-check in runtime mode.
NEW = {
    "choice": [BOTH, CHOICE, "return xs[k]"],
    "reverse": [ONE, REVERSE],
    "remaining": [REST, OFFSET],
    "remaining_split": ["if i > xs.length: return 0", "if j >= xs.length - i: return 0", OFFSET],
    "reverse_loop": ["let total = 0", "for k in 0..xs.length:",
                     "  total := self + xs[xs.length - 1 - k]", "return total"],
}
UNSAFE = {
    "choice_left": [ONE, CHOICE, "return xs[k]"],
    "choice_right": ["if j >= xs.length: return 0", CHOICE, "return xs[k]"],
    "choice_other": [BOTH, CHOICE, "return ys[k]"],
    "choice_rebound": [BOTH, CHOICE, "k := xs.length", "return xs[k]"],
    "reverse_equal": ["if i > xs.length: return 0", REVERSE],
    "reverse_other": ["if i >= ys.length: return 0", REVERSE],
    "reverse_underflow": [ONE, "return xs[xs.length - 2 - i]"],
    "reverse_stale": [ONE, "let k = i", "k := xs.length", "return xs[xs.length - 1 - k]"],
    "missing_start": ["if j >= xs.length - i: return 0", OFFSET],
    "past_end": ["if i > xs.length or j > xs.length - i: return 0", OFFSET],
    "wrong_owner": ["if i > xs.length or j >= ys.length - i: return 0", OFFSET],
    "wrong_operand": [REST, "return xs[i + i]"],
    "offset_rebound": [REST, "let k = j", "k := xs.length", "return xs[i + k]"],
}
CONTROL = {
    "saved_guard": ["let ok = i < xs.length", "if ok: return xs[i]", "return 0"],
    "equal_lengths": ["if xs.length != ys.length or i >= xs.length: return 0", "return ys[i]"],
    "transitive": ["if i >= j or j > xs.length: return 0", "return xs[i]"],
    "remainder": ["if xs.length == 0: return 0", "return xs[i % xs.length]"],
}
OPEN = {
    "common_branch": ["if flag:", "  if i >= xs.length: return 0", "else:",
                      "  if i >= xs.length: return 1", "return xs[i]"],
    "disjunction": ["if (i < xs.length and flag) or (i < xs.length and j > 0): return xs[i]", "return 0"],
    "clamp": ["if xs.length == 0: return 0", "return xs[min i (xs.length - 1)]"],
    "slice": ["if i > j or j > xs.length: return 0", "let v = &xs[i..j]",
              "if i == j: return 0", "return v[0]"],
}
DOMAINS = {
    "direct": ["if i >= 256: return 0", "let n: 0..256 = i"],
    "named_condition": ["let small = i < 256", "if not small: return 0", "let n: 0..256 = i"],
    "named_limit": ["let limit = 256u32", "if i >= limit: return 0", "let n: 0..256 = i"],
    "transitive": ["if i >= j or j > 256: return 0", "let n: 0..256 = i"],
    "branch": ["if flag:", "  if i >= 100: return 0", "else:", "  if i >= 200: return 0",
               "let n: 0..256 = i"],
    "range": ["let n = 0", "for k in 0..256:", "  let byte: 0..256 = k", "  n := self + byte"],
}


def source(lines):
    return HEADER + "\n  " + "\n  ".join(lines) + "\n\n" + MAIN + "\n"


def cmd_for(cc, path, work, mode="build"):
    cmd = command(cc, path, mode, work)
    if RUNTIME not in cmd:
        cmd.append(STRICT)
    return cmd


def compile_one(cmd, on, baseline=None):
    env = os.environ.copy()
    env.pop(SWITCH, None)
    if baseline is not None:
        if not on:
            cmd = [baseline, *cmd[1:]]
    elif on:
        env[SWITCH] = "1"
    else:
        env["SQUID_FLOW_BLANK"] = "1"
    cmd[3].unlink(missing_ok=True)
    start = time.perf_counter_ns()
    run = subprocess.run(cmd, capture_output=True, env=env, timeout=60)
    wall = (time.perf_counter_ns() - start) // 1000
    data = json.loads(run.stdout.splitlines()[0])
    if run.returncode:
        return data["code"], wall, run.stderr
    if not data["success"] or data["shared_modules"]:
        raise RuntimeError(data)
    return "ok", wall, run.stderr


def cases(cc, work):
    path = work / "probe.sq"
    for group, records in [("new", NEW), ("unsafe", UNSAFE), ("control", CONTROL),
                           ("open", OPEN), ("domain", DOMAINS)]:
        for name, lines in records.items():
            body = list(lines)
            if group == "domain":
                body.append("return n")
            path.write_text(source(body))
            cmd = cmd_for(cc, path, work)
            old = compile_one(cmd, False)[0]
            new = compile_one(cmd, True)[0]
            cmd[-1] = RUNTIME
            runtime = compile_one(cmd, True)[0]
            if group != "domain":
                assert runtime == "ok", name
            if group in ("unsafe", "open"):
                assert old == new == "index_proof_required", name
            if group == "new":
                assert old == "index_proof_required" and new == "ok", name
            if group == "control":
                assert old == new == "ok", name
            print(group, name, old, new, runtime, flush=True)
    for name in ("record", "scan"):
        cmd = cmd_for(cc, HERE / f"{name}.sq", work)
        old = compile_one(cmd, False)[0]
        new = compile_one(cmd, True)[0]
        cmd[-1] = RUNTIME
        print("span", name, old, new, compile_one(cmd, True)[0])


def stress(work, missing=False):
    # 32 repetitions, each with a choice, reverse access and guarded offset.
    path = work / "stress.sq"
    body = [BOTH, REST, "let total = 0"]
    if missing:
        # Bounds for a different array cannot justify the accesses below.
        body = [line.replace("xs.length", "ys.length") for line in body]
    for k in range(32):
        body.extend([f"let pick{k} = if flag then i else j",
                     f"total := self + xs[pick{k}] + xs[xs.length - 1 - i] + xs[i + j]"])
    path.write_text(source(body + ["return total"]))
    return path


def execute(cc, work, baseline=None):
    expected = {
        "choice": [11, 22, 22, 0],
        "reverse": [33, 22, 11, 0],
        "remaining": [22, 33, 0, 0],
        "remaining_split": [22, 33, 0, 0],
        "reverse_loop": [66, 66, 66, 66],
        "stress": [2112, 2464, 0, 0],
        "misses": [0, 0, 0, 0],
    }
    for name, outputs in expected.items():
        if name in ("stress", "misses"):
            path = stress(work, name == "misses")
        else:
            path = work / "run.sq"
            path.write_text(source(NEW[name]))
        for on in (False, True):
            cmd = cmd_for(cc, path, work)
            if not on or name in ("stress", "misses"):
                cmd[-1] = RUNTIME
            status, _, log = compile_one(cmd + ["--report-alloc"], on, baseline)
            assert status == "ok", (name, status)
            wasm = cmd[3]
            subprocess.run(["wasm-validate", wasm], check=True)
            actual = [int(subprocess.check_output([ROOT / "build/squid", "run", wasm, "main", str(x)]))
                      for x in (0, 1, 2, 4294967295)]
            assert actual == outputs, (name, actual)
            totals = next(line for line in log.decode().splitlines() if line.startswith("opt-totals:"))
            print(name, cmd[-1], int(on), wasm.stat().st_size, actual, *totals.split()[1:3])


def timed(cc, work, blocks, misses=False, baseline=None):
    paths = [
        ("stress", stress(work, misses), "build"),
        ("paths", ROOT / "compiler-goose/tests/fixtures/index_proof_paths.sq", "build"),
        ("lighting", INK / "examples/d2_lighting.sq", "build"),
        ("hardening", INK / "tests/hardening.sq", "test"),
    ]
    if misses:
        paths = [("misses", paths[0][1], "build")]
    rng = random.Random(217)
    expected = {}
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow(["entry", "round", "position", "variant", "wall_us", "wasm"])
    for block in range(-1, blocks):
        order = [False, True] * 4
        rng.shuffle(order)
        if block == -1:
            order = [False]
        for i, first in enumerate(order):
            rng.shuffle(paths)
            for name, path, mode in paths:
                cmd = cmd_for(cc, path, work, mode)
                if name in ("stress", "misses"):
                    cmd[-1] = RUNTIME
                for pos, on in enumerate((first, not first)):
                    result, wall, log = compile_one(cmd, on, baseline)
                    if result != "ok":
                        raise RuntimeError((name, result))
                    wasm = digest(cmd[3])
                    if expected.setdefault((name, on), wasm) != wasm:
                        raise RuntimeError("unstable output")
                    if block >= 0:
                        out.writerow([name, block * 8 + i, pos, int(on), wall, wasm])


if __name__ == "__main__":
    if sys.argv[1] == "summary":
        base = HERE
        if len(sys.argv) > 2:
            base = Path(sys.argv[2])
        for name, arms in (read(base / "timing.csv") | read(base / "misses.csv")).items():
            report(name, arms, "0", "1", ("wall_us",))
    else:
        with tempfile.TemporaryDirectory() as work:
            args = Path(sys.argv[2]).resolve(), Path(work)
            baseline = None
            if "--baseline" in sys.argv:
                baseline = Path(sys.argv[sys.argv.index("--baseline") + 1]).resolve()
            if sys.argv[1] == "cases":
                cases(*args)
            elif sys.argv[1] == "execute":
                execute(*args, baseline)
            elif sys.argv[1] in ("time", "misses"):
                timed(*args, int(sys.argv[3]), sys.argv[1] == "misses", baseline)
