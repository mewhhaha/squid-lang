"""Interleave baseline and candidate versions of the original offset and builder probes."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
import tempfile

STUDY = Path(__file__).resolve().parent.parent / "2026-12-15-compiler"
sys.path.insert(0, str(STUDY))
from probe import ProjectClient, ROOT, cases
from count import count


def workloads():
    for group, variant, source in cases():
        if (group, variant) in (("window", "offset"), ("builder", "reserve"),
                               ("builder", "reserve-inline")):
            yield group, variant, source
        if variant == "reserve-inline":
            default = source.replace("@[inline]", "")
            yield group, "default", default
            yield group, "direct", default.replace(
                "xs := append self i", "if (i & 1) == 0:\n      xs := @storage.push self i"
            )


def executions(wat, group, scratch):
    # Instrument a separate copy. The actual performance measurements
    # run the untouched output in a different process.
    counted, keys = count(wat, group)
    source = scratch / "count.wat"
    wasm = scratch / "count.wasm"
    source.write_text(counted)
    subprocess.run(["wat2wasm", source, "-o", wasm], check=True)
    js = """
const fs = require("node:fs");
const code = new WebAssembly.Module(fs.readFileSync(process.argv[1]));
const exp = new WebAssembly.Instance(code).exports;
const samples = [];
for (const n of [...Array(256).keys(), 32768]) {
  const keys = process.argv.slice(2);
  for (const key of keys) exp[key].value = 0;
  const result = exp.run(n) >>> 0;
  const calls = Object.fromEntries(keys.map(k => [k, exp[k].value]));
  samples.push({result, calls});
  exp["squid:finish_invocation"]();
}
console.log(JSON.stringify(samples));
"""
    rows = json.loads(subprocess.check_output(["node", "-e", js, wasm, *keys]))
    for n, row in zip([*range(256), 32768], rows, strict=True):
        used = (n + 1) // 2
        expected = 3 * n * (n - 1) // 2 if group == "window" else used * (used - 1)
        assert row["result"] == expected % (2**32)
    return rows[-1]["calls"]


def measure(baseline, candidate, scratch):
    modules = []
    for group, variant, source in workloads():
        entry = scratch / f"{variant}.sq"
        entry.write_text(source)
        for label, compiler in [("baseline", baseline), ("candidate", candidate)]:
            with ProjectClient(executable=str(compiler.resolve()), entry=str(entry),
                               std_root=str(ROOT / "std"), prelude=str(ROOT / "std/prelude.sq"),
                               frontend_workers=1, runtime_index_checks=True) as client:
                result = client.build()
            if not result.success:
                raise RuntimeError(result.diagnostics)
            wasm = scratch / f"{variant}-{label}.wasm"
            wasm.write_bytes(result.wasm)
            wat = subprocess.check_output(["wasm2wat", wasm], text=True)
            modules.append(dict(compiler=label, group=group, variant=variant, path=str(wasm),
                                repeat=256 if variant == "reserve" else 2048,
                                calls=executions(wat, group, scratch),
                                sha256=sha256(result.wasm).hexdigest(), size=len(result.wasm),
                                traps=wat.count("unreachable"),
                                wideGuards=wat.count("i64.le_u"), vectorAdds=wat.count("i32x4.add")))
    subprocess.run(["node", "--no-liftoff", STUDY / "measure.mjs"], input=json.dumps(modules),
                   text=True, check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        measure(args.baseline, args.candidate, Path(directory))
