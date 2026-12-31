"""Prove the standalone U32 predicate bodies we can identify in the full CLI.
Count only entries to those functions. Inlined work is outside this count.
"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

from common import digest, write_json
from guest import AOT, identity, training_project, tree
from heap_meter import host, instrument, part, read, wasm_sections
from validate import Decisions, Unsupported, evaluate, instructions, symbolic


def prove(body, model, expected, file):
    # Its original signature was checked separately. No context or callees
    # are available in this one-function module. WABT validates it first.
    standalone = b"\0asm\x01\0\0\0\x01\x06\x01\x60\x01\x7f\x01\x7f\x03\x02\x01\0\x0a"
    file.write_bytes(standalone + part(b"\x01" + part(body)))
    wat = subprocess.check_output(["wasm2wat", file], text=True, stderr=subprocess.PIPE)
    parsed = re.search(r"^  \(func [^\n]+\n(.*)\)\s*$", wat, re.M | re.S)
    assert parsed
    got = evaluate(instructions(parsed[1], {}), model, model.x, {})
    if got != (expected,) + (0,) * 31:
        raise AssertionError("different result from the corresponding packed bit")


def identify(wasm, predicates, work):
    def info(name):
        return subprocess.check_output(["wasm-objdump", "-x", "-j", name, wasm], text=True)
    subprocess.run(["wasm-validate", wasm], check=True)
    signature = re.search(r"type\[(\d+)\] \(i32\) -> i32\n", info("Type"))[1]
    imported = len(re.findall(r" - func\[", info("Import")))
    pattern = rf"func\[(\d+)\] sig={signature} <named\.(\w+)#\d+>"
    bindings = {int(i): k for i, k in re.findall(pattern, info("Function"))}
    raw = wasm.read_bytes()
    code = next(data for kind, _, data in wasm_sections(raw) if kind == 10)
    build = json.loads((predicates / "build.json").read_text())
    refs = {}
    for group, doc in build.items():
        d = Decisions()
        reference = symbolic(predicates / (group + "-stock.wasm"), d)
        for bit, name in enumerate(doc["predicates"]):
            refs[name] = (group + "_" + str(bit), d, reference[bit])
    found, skipped = {}, {}
    count, at = read(code, 0)
    for index in range(imported, imported + count):
        length, start = read(code, at)
        at = start + length
        if bindings.get(index) not in refs:
            continue
        key, d, expected = refs[bindings[index]]
        try:
            prove(code[start:at], d, expected, work / "test.wasm")
        except (Unsupported, subprocess.CalledProcessError) as error:
            skipped[key] = type(error).__name__
        else:
            assert key not in found.values()
            found[index] = key
    assert at == len(code) and found
    return found, skipped


def check(ts, guest, predicates, out):
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        build = root / "build"
        build.mkdir()
        wasm = guest / "build/tsc.wasm"
        digest_ = identity(guest)["input"]
        found, skipped = identify(wasm, predicates, root)
        print(guest.name, len(found), "proved", skipped, flush=True)
        for p in ("lib", "build/library.bin", "build/library.proofs"):
            (root / p).symlink_to(guest / p)
        host(ts / "tools/tsc.c", build / "host.c", found.values())
        subprocess.run([os.environ.get("CC", "cc"), "-O2", build / "host.c", "-o", build / "tsc"], check=True)
        instrument(wasm, build / "tsc.wasm", calls=found)
        subprocess.run(["wtime-aot", "build/tsc.wasm", "-o", "build/tsc.so", *AOT], cwd=root, check=True)
        cwd = training_project(guest)
        run = subprocess.run([build / "tsc", "--processes", "1", "--singleThreaded", "--pretty", "false",
                              "-p", "tests/inputs/training.json", "--sourceMap"], cwd=cwd, capture_output=True,
                             timeout=300)
        reference = json.loads((out / "end-to-end.json").read_text())[guest.name]["answer"]
        assert run.returncode == reference["status"]
        assert digest(run.stdout) == reference["diagnostics"]
        assert tree(cwd / "build/training") == reference["outputs"]
        counts = {k: int(v) for k, v in re.findall(r"^meter (\w+) (\d+)$", run.stderr.decode(), re.M)}
        assert set(counts) == set(found.values()) and len(counts) == len(run.stderr.splitlines())
        return dict(wasm=digest_, functions=found, calls=counts, declined=skipped, total=sum(counts.values()))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("ts", type=Path)
    cli.add_argument("guests", type=Path)
    cli.add_argument("predicates", type=Path)
    cli.add_argument("out", type=Path, help="directory with end-to-end.json from guest.py check")
    cli.add_argument("--tags", nargs="+", default=["stock", "full"])
    args = cli.parse_args()
    evidence = {k: check(args.ts, args.guests.resolve() / k, args.predicates, args.out) for k in args.tags}
    write_json(args.out / "predicate-calls.json", evidence)
