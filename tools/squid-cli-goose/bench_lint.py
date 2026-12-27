"""Time complete project lint invocations, requiring byte-identical diagnostics."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import statistics
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]


def loop_project(root, *, small=False, modules=4):
    entry = root / "main.sq"
    files = [root / f"part{i}.sq" for i in range(modules)]
    imports, exports, calls = [], [], []
    for i, leaf in enumerate(files):
        more = "" if small else """  for cell in #[3, 4, 5]:
    total := total + cell * n
"""
        leaf.write_text(f"""pub func helper{i} (n: U32): U32 =>
  let total = 0
  for row in 0..n:
    for side in #[(-1.0), 1.0]:
      total := total + row + (if side < 0.0 then 1 else n)
{more}  return total
""")
        imports.append(f'import * as part{i} from "./part{i}"\n')
        exports.append(f"io test{i} (n: U32): U32 => part{i}.helper{i} n\n")
        calls.append(f"part{i}.helper{i} (n + {i + 1})")
    entry.write_text("".join(imports + exports) + "io mix (n: U32): U32 => " + " + ".join(calls)
                     + "\nio keep (xs: #[U32]): #[U32] => @copy xs\n")
    return entry, files


def compare(reference, entry, files, rounds, synthetic):
    env = os.environ.copy()
    env.setdefault("SQUID_HOME", str(ROOT))
    env.setdefault("SQUIDC_BIN", str(ROOT / "compiler-goose/build/squidc-goose"))
    binaries = {"baseline": reference, "candidate": ROOT / "build/squid"}
    args = ["lint", "--json", "--entry", entry, *files]
    times = {key: [] for key in binaries}
    expected = None
    for i in range(rounds):
        order = list(binaries) if i % 2 == 0 else list(reversed(binaries))
        for key in order:
            start = time.perf_counter()
            run = subprocess.run([binaries[key], *args], env=env, capture_output=True, check=True)
            times[key].append(time.perf_counter() - start)
            if run.stderr:
                raise RuntimeError(run.stderr.decode(errors="replace"))
            if expected is None:
                expected = run.stdout
            if run.stdout != expected:
                raise AssertionError(f"{key} round {i + 1} changed the JSON diagnostics")
    items = json.loads(expected)
    literals = sum(d["code"] == "LITERAL_LOOP_ARRAY" for d in items)
    if synthetic and literals != 2 * len(files):
        raise AssertionError(f"Expected two literal loop hints per file, got {literals}")
    medians = {k: statistics.median(v) for k, v in times.items()}
    print(json.dumps({"diagnostics": len(items), "literalLoops": literals,
                      "sha256": hashlib.sha256(expected).hexdigest(),
                      "seconds": times, "medianSeconds": medians,
                      "speedup": medians["baseline"] / medians["candidate"]}, indent=2))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True, help="release CLI with the same checks")
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--entry", type=Path, help="real consumer for the specified files or directories")
    parser.add_argument("paths", nargs="*", type=Path)
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be positive")
    if bool(args.entry) != bool(args.paths):
        parser.error("supply both --entry and paths, or neither for the generated project")
    if args.entry:
        compare(args.baseline.resolve(), args.entry, args.paths, args.rounds, False)
    else:
        with tempfile.TemporaryDirectory() as tmp:
            entry, files = loop_project(Path(tmp), modules=16)
            compare(args.baseline.resolve(), entry, files, args.rounds, True)
