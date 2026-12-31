"""Measure exact counts and the cost of dropping the existing reduction pass."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile

from common import HERE, SQUID, STD, digest, write_json
from measure import server

FUSION = HERE.parent / "collection-fusion"
PROGRAMS = (HERE / "clock.sq", FUSION / "filtered_count.sq", FUSION / "mapped_sum.sq")


def shape_probe(directory):
    """Keep the upstream shape definitions, replacing the test vectors with a scalar consumer."""
    data = (SQUID / "tests/lang/batch_d/known_cases.sq").read_text()
    path = directory / "shapes.sq"
    path.write_text(data[data.index("type Shape"):data.index("/// Keeps")] + """
io shapes (n: U32): U32 =>
  let words: #[U32] = #[i * 5 | i <- 0u32..100]
  let total = 0u32
  for i in 0u32..n:
    let tag = (i * 2654435761) >> 25
    let t = number_of (read words tag)
    let moved = number_of (shifted words tag)
    total := self + t + (if is_some t then moved else 0u32)
  return total
""")
    return path


def build(compiler, dest, tag, file):
    path = dest / (tag + "-" + file.stem + ".wasm")
    cmd = [compiler.resolve(), "build-project", file, path, "--heap-mb", "32", "--std-root", STD,
           "--prelude", STD / "prelude.sq", "--report-alloc"]
    if tag == "four":
        cmd.append("--squid-four")
    built = subprocess.run(cmd, check=True, capture_output=True, text=True)
    stats = json.loads(built.stdout)
    assert stats["success"]
    report = [line for line in built.stderr.splitlines() if line.startswith("collection:")]
    subprocess.run(["wasm-validate", path], check=True)
    code = subprocess.check_output(["wasm-objdump", "-x", "-j", "Code", path], text=True)
    sizes = {k: int(v) for v, k in re.findall(r"size=(\d+) <named\.([^#]+)#", code)}
    tables = subprocess.check_output(["wasm2wat", path]).count(b"br_table")
    return dict(sha256=digest(path.read_bytes()), wasm_bytes=stats["wasm_bytes"], sizes=sizes,
                jump_tables=tables, report=report)


def session(compiler, tag):
    source = PROGRAMS[0]
    changed = source.read_text().replace("i * i + n", "0u32")
    outputs = []
    with tempfile.TemporaryDirectory() as work, server(
            compiler, tag, Path(work), source, extra_flags=["--heap-mb", "32"]) as client:
        for update in (None, {source: changed}, None):
            reply = client.build(sources=update)
            assert reply.success
            outputs.append(digest(reply.wasm))
        assert outputs[0] == outputs[2]
        assert (outputs[0] == outputs[1]) == (tag == "four")
        return dict(identity=client.compiler_identity, output=outputs)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("out", type=Path)
    cli.add_argument("--main", type=Path, required=True)
    cli.add_argument("--compiler", type=Path, required=True)
    cli.add_argument("--cut", type=Path, required=True)
    cli.add_argument("--cases", type=Path, required=True)
    args = cli.parse_args()
    args.out.mkdir(exist_ok=True, parents=True)
    variants = dict(stock=args.main, off=args.compiler, four=args.compiler, cut=args.cut)
    checks = {}
    for file in PROGRAMS:
        results = {tag: build(c, args.out, tag, file) for tag, c in variants.items()}
        assert results["off"] == results["stock"]
        if file.stem == "clock":
            assert results["four"]["sizes"]["exact"] < results["stock"]["sizes"]["exact"]
        else:
            assert results["four"] == results["stock"]
            assert results["stock"]["report"] and not results["cut"]["report"]
        checks[file.stem] = results
    with tempfile.TemporaryDirectory() as work:
        shape = shape_probe(Path(work))
        checks["shapes"] = {tag: build(c, args.out, tag, shape) for tag, c in
                            (("stock", args.main), ("four", args.compiler), ("no-cases", args.cases))}
        assert checks["shapes"]["stock"] == checks["shapes"]["four"]
        assert checks["shapes"]["no-cases"]["jump_tables"] > checks["shapes"]["stock"]["jump_tables"]
    sessions = {k: session(args.compiler, k) for k in ("off", "four")}
    assert sessions["off"]["identity"] != sessions["four"]["identity"]
    write_json(args.out / "build.json", dict(programs=checks, heap_mib=32, sessions=sessions,
                                            binaries={k: digest(v.read_bytes()) for k, v in
                                                      {**variants, "no-cases": args.cases}.items()}))
