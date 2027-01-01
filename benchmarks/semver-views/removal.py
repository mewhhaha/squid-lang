"""Check which programs actually change when #336's collections ablation is applied."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

from bench import COMPILER, build
from programs import inputs, program


def check(args, work):
    sys.path.insert(0, str(args.four / "benchmarks/squid-four"))
    import heap_meter

    files = inputs(args.ts)
    for name, body in files.items():
        (work / name).write_text(body)
    entry = work / "version_range.sq"
    for name in ("stock", "view", "filtered_count", "mapped_sum"):
        nested = name in ("stock", "view")
        if nested:
            entry.write_text(program(files, name))
            src = entry
        else:
            src = args.base / "benchmarks/collection-fusion" / (name + ".sq")
        outputs = []
        for tag, root in (("normal", args.base), ("cut", args.cut)):
            wasm = work / f"{tag}.wasm"
            build(root / COMPILER, src, wasm, [], args.base)
            outputs.append(wasm.read_bytes())
            if not nested:
                funcs = subprocess.check_output(["wasm-objdump", "-x", "-j", "Code", wasm], text=True)
                assert ("runtime.heap_alloc" in funcs) == (tag == "cut")
                if tag == "cut":
                    heap_meter.instrument(wasm, work / "cut-meter.wasm")
        print(name, "same bytes" if outputs[0] == outputs[1] else "changed")
        assert (outputs[0] == outputs[1]) == nested
        if not nested:
            subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const [dir, name] = process.argv.slice(1);
const n = 65536;
let expected = 0;
for (let i = 0; i < n; i++) {
  expected = (expected + (name === "mapped_sum" ? 2 * (i * i + n) :
    +(((Math.imul(i, 1664525) + 1013904223) & 7) < 3))) >>> 0;
}
for (const tag of ["normal", "cut-meter"]) {
  const wasm = readFileSync(dir + "/" + tag + ".wasm");
  const guest = new WebAssembly.Instance(new WebAssembly.Module(wasm)).exports;
  assert.equal(guest[name](n) >>> 0, expected);
  guest["squid:finish_invocation"]();
  if (tag === "cut-meter") {
    const peak = guest.meter_peak(0) >>> 0;
    console.log(name, tag, "peak bytes", peak);
    assert.ok(peak > 0);
  }
}
""", work, name], check=True)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--ts", type=Path)
    cli.add_argument("--base", type=Path, required=True, help="unmodified checkout at the cut revision")
    cli.add_argument("--cut", type=Path, required=True)
    cli.add_argument("--four", type=Path, required=True)
    if not __debug__:
        cli.error("enable Python assertions")
    with tempfile.TemporaryDirectory() as tmp:
        check(cli.parse_args(), Path(tmp))
