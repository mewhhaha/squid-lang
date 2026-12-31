"""Generate, validate and compile independent Squid ABI 8 scanner guests."""
import argparse
from pathlib import Path
import re
import subprocess
import tempfile

from common import COMPILER, HERE, compile_guest, copy_client, digest, write_json
from emit import entry, vector, scan_body
from graph import Decline
from lower import bits, reduce_tree
from equations import OUTPUTS, scanner
from test_graph import FIXTURES

TARGETS = ("stock", "bytes", "words", "bits", "three", "two", "streaming", "buffered")
STOCK = (HERE / "stock.sq").read_text()


def source(target):
    if target == "stock":
        return STOCK
    text = 'import * as simd from "std/simd"\n\n' if target in ("streaming", "buffered") else ""
    text += "\n".join(entry(k, target) for k in OUTPUTS)
    query = "io queries" + STOCK.split("io queries")[1].split("  let lines =")[0]
    return text + "\n" + query + """  let ranks = scan_rank text
  let out: #[U32] = #[]
  for i in 0u32..positions.length / 4:
    let q = positions.load_u32_le (4 * i)
    let at = if q > text.length then text.length else q
    out := self.push (ranks.get at |> Maybe.unwrap_or 0u32)
  return out
"""


def build(compiler, root, out, name, text):
    src = root / "probe.sq"
    src.write_text(text)
    wasm = out / (name + ".wasm")
    record = compile_guest(compiler, src, wasm)
    record["probe_bytes"] = src.stat().st_size
    wat = subprocess.check_output(["wasm2wat", wasm], text=True)
    record["instructions"] = {op: wat.count(op) for op in ("v128.load", "i8x16.shuffle", "i8x16.eq",
                                                           "i8x16.bitmask", "i32.popcnt", "i32.ctz")}
    sizes = subprocess.check_output(["wasm-objdump", "-x", "-j", "Code", wasm], text=True)
    record["body_bytes"] = {k: int(v) for v, k in re.findall(r"size=(\d+) <named\.([^#]+)#", sizes)}
    record["worker_bytes"] = {k: int(v) for v, k in re.findall(r"size=(\d+) <worker\.(scan_\w+)>", sizes)}
    return record


def check_erasure(compiler, root, out):
    results = {}
    for target in TARGETS[1:]:
        group = {}
        for payload in ("index", "byte", "prev", "true", "no-first"):
            text = 'import * as simd from "std/simd"\n\n' if target in ("buffered", "streaming") else ""
            text += entry("count", target, initial=payload != "no-first",
                          payload="index" if payload == "no-first" else payload)
            group[payload] = build(compiler, root, out, f"{target}-{payload}", text)
        hashes = [record["sha256"] for record in group.values()]
        assert len(set(hashes[:-1])) == 1 and hashes[0] != hashes[-1], hashes
        results[target] = group
    return results


def main(args):
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    report = dict(compiler_sha256=digest(args.compiler.read_bytes()), graphs={}, targets={})
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp) / "scratch"
        copy_client(args.ts, root, full=False)
        for t in TARGETS:
            record = build(args.compiler, root, out, t, source(t))
            if t in ("streaming", "buffered"):
                for op in ("v128.load", "i8x16.eq", "i8x16.bitmask", "i32.popcnt", "i32.ctz"):
                    assert record["instructions"][op], (t, op)
                for k in ("rank", "everyOther"):
                    try:
                        vector(k, t == "buffered")
                    except Decline:
                        assert scan_body(k, t) == scan_body(k, "words")
                    else:
                        raise AssertionError("running feedback was vectorized")
            report["targets"][t] = record
            print(t, record["wasm_bytes"], flush=True)
        report["erasure"] = check_erasure(args.compiler, root, out)
    for key in (*OUTPUTS, "all"):
        outputs = [key] if key != "all" else OUTPUTS
        words = scanner(outputs)
        expanded = bits(words)
        report["graphs"][key] = dict(words=words.stats(), bytes=scanner(outputs, history=False).stats(),
                                     **{k: reduce_tree(expanded, k).stats() for k in ("four", "three", "two")})
    write_json(out / "build.json", report)
    write_json(out / "fixtures.json", [x.hex() for x in FIXTURES])


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("ts", type=Path)
    cli.add_argument("output", type=Path)
    cli.add_argument("--compiler", type=Path, default=COMPILER)
    main(cli.parse_args())
