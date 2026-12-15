"""Count executed operations separately from timing the untouched Wasm modules."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile

from probe import ProjectClient, ROOT, cases


def count(wat, group):
    # These are patterns for the measured compiler only. Check the signature
    # and initial capacity mask before counting calls to the growth routine.
    patterns = {}
    if group == "handler":
        patterns["indirect"] = r"call_indirect "
    elif group == "window":
        patterns["guard"] = (r"i32\.const 1\s+i32\.add\s+local\.set (\d+)\s+local\.get \1\s+"
                             r"local\.get \d+\s+i32\.ge_u\s+if[^\n]*\n\s*unreachable\s+end")
    else:
        assert re.search(r"\(func \(;32;\).*\(param (?:i32 ){5}i32\)\s+"
                         r"\(local [^)]+\)\s+local.get 5\s+i32.const 1073741823\s+i32.and", wat)
        patterns["growth"] = r"call 32\b"
        patterns["capacity"] = (r"i32\.const 1073741823\s+i32\.and\s+"
                                r"(?:local\.get \d+\s+i32\.lt_u|i32\.le_u\s+i32\.and)\s+if")
    for key, pattern in patterns.items():
        increment = f"global.get ${key} i32.const 1 i32.add global.set ${key} "
        wat = re.sub(pattern, lambda match: increment + match[0], wat)
        wat = wat.rstrip()[:-1] + f'\n  (global ${key} (export "{key}") (mut i32) (i32.const 0)))'
    return wat, list(patterns)


def run(compiler, path):
    rows = []
    for group, variant, source in cases():
        if group not in ("handler", "window", "builder"):
            continue
        path.write_text(source)
        with ProjectClient(executable=str(compiler.resolve()), entry=str(path),
                           std_root=str(ROOT / "std"), prelude=str(ROOT / "std/prelude.sq"),
                           frontend_workers=1, runtime_index_checks=True) as client:
            result = client.build()
        assert result.success, result.diagnostics
        original = subprocess.check_output(["wasm2wat", "-"], input=result.wasm).decode()
        counted, keys = count(original, group)
        path.with_suffix(".wat").write_text(counted)
        out = path.with_suffix(".wasm")
        subprocess.run(["wat2wasm", path.with_suffix(".wat"), "-o", out], check=True)
        rows.append(dict(group=group, variant=variant, counters=keys,
                         wasm=out.read_bytes().hex()))
    subprocess.run(["node", "-e", """
const assert = require("node:assert/strict");
const rows = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
for (const row of rows) {
  const mod = new WebAssembly.Module(Buffer.from(row.wasm, "hex"));
  const exp = new WebAssembly.Instance(mod).exports;
  delete row.wasm;
  for (const n of [...Array(256).keys(), 32768]) {
    for (const k of row.counters) exp[k].value = 0;
    const value = exp.run(n) >>> 0;
    const calls = Object.fromEntries(row.counters.map(k => [k, exp[k].value]));
    exp["squid:finish_invocation"]();
    if (row.group === "window") {
      assert.equal(value, (3 * n * (n - 1) / 2) >>> 0);
      assert.equal(calls.guard, row.variant === "offset" ? Math.max(n - 1, 0) : 0);
    } else if (row.group === "builder") {
      const used = Math.ceil(n / 2);
      assert.equal(value, (used * (used - 1)) >>> 0);
      if (row.variant !== "grow") assert.equal(calls.growth, 0);
      if (row.variant === "grow" && n === 32768) assert.ok(calls.growth > 0);
    } else {
      let x = n;
      for (let i = 0; i < n; i++) x = (x * 3 + 1) >>> 0;
      assert.equal(value, x);
    }
    if (n === 32768) Object.assign(row, {n, calls});
  }
}
console.log(JSON.stringify(rows, null, 2));
"""], input=json.dumps(rows), text=True, check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as scratch:
        run(args.compiler, Path(scratch) / "main.sq")
