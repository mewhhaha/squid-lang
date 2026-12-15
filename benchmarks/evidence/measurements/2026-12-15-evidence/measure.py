"""Measure the same programs with two release compilers from the repo root."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
PREVIOUS = HERE.parent / "2026-12-15-compiler"
sys.path.insert(0, str(PREVIOUS))
import probe


def record():
    fields = ", ".join(f"f{i}: U32 -> U32" for i in range(7))
    s = f"type Codec is data = $Codec {{{fields}}}\n"
    s += "@[noinline]\nfunc fold (fs: Codec) -> (x: U32): U32 =>\n  let acc = x\n"
    for i in range(7):
        s += f"  acc := fs.f{i} self\n"
    s += "  return acc\nio run (n: U32): U32 =>\n"
    for j in range(10):
        fields = ", ".join(f"f{i}: (func x => x + n + {j*7+i})" for i in range(7))
        s += f"  let fs{j} = $Codec {{{fields}}}\n"
    s += "  let total = n\n"
    return s + "".join(f"  total := fold fs{j} self\n" for j in range(10)) + "  return total\n"


def programs():
    for group, variant, source in probe.cases():
        if group == "handler":
            yield group, variant, source, 128 if variant == "provider" else 512
    for name in ("state", "nested", "dyn", "fork"):
        yield name, name, (HERE / f"{name}.sq").read_text(), 64 if name == "state" else 262144
    yield "record7", "captured", record(), 32768
    for count in (9, 16, 32, 33):
        yield f"fanout{count}", "whole", probe.fanout(count, False), 32


def main(baseline, candidate):
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        for group, kind, source, repeat in programs():
            path = Path(tmp) / "main.sq"
            path.write_text(source)
            for tag, compiler in zip(("baseline", "candidate"), (baseline, candidate)):
                wasm = Path(tmp) / f"{len(rows)}.wasm"
                r = subprocess.run([compiler, "build-project", path, wasm, "--std-root", "std",
                                    "--prelude", "std/prelude.sq", "--report-alloc"],
                                   text=True, capture_output=True, check=True)
                wat = subprocess.check_output(["wasm2wat", wasm], text=True)
                decisions = [s for s in r.stderr.splitlines() if s.startswith(
                    ("target-set:", "opt: handler", "opt: callback-context"))]
                rows.append(dict(group=group, variant=kind, compiler=tag, repeat=repeat,
                                 path=str(wasm), bytes=wasm.stat().st_size,
                                 indirect=wat.count("call_indirect"), decisions=decisions))
        subprocess.run(["node", "--no-liftoff", PREVIOUS / "measure.mjs"],
                       input=json.dumps(rows), text=True, check=True)


if __name__ == "__main__":
    main(*sys.argv[1:])
