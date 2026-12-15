"""Measure build costs, native code size and dynamic handler traffic."""
from pathlib import Path
import json
import re
import subprocess
import sys
import tempfile

from measure import programs
from scripts.integration.project_client import ProjectClient
from scripts.check_optimizations import digest


def count(wasm, n):
    wat = subprocess.check_output(["wasm2wat", "-"], input=wasm).decode()
    patterns = {
        "indirect": r"\bcall_indirect ",
        "stackRequests": r"\bcall \$runtime\.stack\b",
        # The operation trampoline follows the link at offset 12 until
        # the operation ID at the current frame matches its constant.
        "framesExamined": (r"local.get (\d+)\s+i32.load\s+i32.const \d+\s+i32.eq\s+"
                           r"br_if 1 [^\n]*\n\s*local.get \1\s+i32.load offset=12"),
    }
    for key, pattern in patterns.items():
        increment = f"global.get ${key} i32.const 1 i32.add global.set ${key} "
        wat = re.sub(pattern, lambda m: increment + m[0], wat)
        wat = wat.rstrip()[:-1] + f'\n  (global ${key} (export "{key}") (mut i32) (i32.const 0)))'
    counted = subprocess.check_output(["wat2wasm", "-", "-o", "-"], input=wat.encode())
    output = subprocess.check_output(["node", "-e", """
const [original, counted] = JSON.parse(require("fs").readFileSync(0)).map(s =>
  new WebAssembly.Instance(new WebAssembly.Module(Buffer.from(s, "hex"))).exports);
require("assert").strictEqual(original.run(+process.argv[1]), counted.run(+process.argv[1]));
console.log(JSON.stringify({indirect: counted.indirect.value, framesExamined: counted.framesExamined.value,
                            stackRequests: counted.stackRequests.value}));
""", str(n)], input=json.dumps([wasm.hex(), counted.hex()]), text=True)
    return json.loads(output)


def main(baseline, candidate, aot):
    results = []
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "main.sq"
        wasm = path.with_suffix(".wasm")
        lib = path.with_suffix(".so")
        for group, variant, source, _ in programs():
            if group in ("fork", "fanout33") or variant == "direct":
                continue
            edit = source.replace("x * 3", "x * 5", 1)
            if group == "state":
                edit = source.replace("value * 3", "value * 5")
            if group == "nested":
                edit = source.replace("x + 7", "x + 8")
            if group == "dyn":
                edit = source.replace("x + 1", "x + 2")
            if group == "record7":
                edit = source.replace("x + n + 3)", "x + n + 93)")
            assert edit != source
            path.write_text(source)
            compilers = [("baseline", baseline), ("candidate", candidate)]
            for r in range(5):
                for tag, compiler in compilers:
                    with ProjectClient(executable=compiler, entry=path, std_root=Path("std"),
                                       prelude=Path("std/prelude.sq"), profile_backend=True) as client:
                        for stage, program in (("fresh", source), ("edit", edit), ("revert", source)):
                            result = client.build(sources={str(path): program})
                            assert result.success, result.diagnostics
                            p = result.stats["phaseProfile"]
                            row = dict(tag=tag, case=group, stage=stage, us=p["total_us"],
                                       backendUs=p["phases"]["backend"]["us"], peakKiB=p["peak_rss_kib"],
                                       relocated=result.stats.get("relocatedOperands"))
                            if r == 0:
                                row.update(wasm=digest(result.wasm), bytes=len(result.wasm))
                                if stage == "fresh":
                                    wasm.write_bytes(result.wasm)
                                    subprocess.run([aot, wasm, "--backend", "x64", "--guard-pages",
                                                    "--cdylib", "-o", lib], check=True)
                                    row["nativeBytes"] = lib.stat().st_size
                                    if group in ("handler", "state", "nested", "dyn", "record7"):
                                        row.update(count(result.wasm, 32768))
                            results.append(row)
                compilers.reverse()
    print(json.dumps(dict(aot=digest(Path(aot).read_bytes()), rows=results), indent=1))


if __name__ == "__main__":
    main(*sys.argv[1:])
