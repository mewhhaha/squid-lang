"""Drive one retained session through changes to the same owned parameter."""
from qualify import ProjectClient, STD, compile_one, dump, remarks
from pathlib import Path
import json
import re
import subprocess as sp
import sys
import tempfile

CASES = [
    ("pass", "return xs", [2, 2], "absent", "absent"),
    ("write", "xs[0] := n\n  return xs", [2, 8], "possible", "absent"),
    ("grow", "xs := @storage.push self n\n  return xs", [3, 3], "possible", "possible"),
    ("escape", "return if n == 1 then xs else #[n]", [2, 8], None, None),
    ("restore", "return xs", [2, 2], "absent", "absent"),
]


def source(op):
    return f"""@[noinline]
func apply (xs: own #[U32]) -> (n: U32): #[U32] =>
  {op}
io run (n: U32): U32 =>
  let xs = apply #[1u32] n
  return xs[0] + xs.length
"""


def calls(wat):
    # Count logical calls in a separate module. Internal allocator
    # subcalls may overlap so they must not be added as disjoint costs.
    names = ["create", "open_array", "push", "stack", "release"]
    for name in names:
        increment = f"global.get $count_{name} i32.const 1 i32.add global.set $count_{name} "
        wat = re.sub(rf"\bcall \$runtime\.{name}\b", lambda m: increment + m[0], wat)
        wat = wat.rstrip()[:-1] + f'\n(global $count_{name} (export "{name}") (mut i32) (i32.const 0)))'
    return sp.check_output(["wat2wasm", "-", "-o", "-"], input=wat.encode())


def execute(module):
    return json.loads(sp.check_output(["node", "-e", """
const mod = new WebAssembly.Module(require("fs").readFileSync(0));
console.log(JSON.stringify([1, 7].map(n => {
  const e = new WebAssembly.Instance(mod).exports;
  const result = e.run(n);
  return {result, ...Object.fromEntries(["create","open_array","push","stack","release"]
      .filter(k => e[k]).map(k => [k, e[k].value]))};
})));
"""], input=module))


def measure(compiler, path):
    rows = []
    dest = path.with_suffix(".wasm")
    path.write_text(source(CASES[0][1]))
    with ProjectClient(executable=compiler, entry=path, runtime_index_checks=True,
                       profile_backend=True, **STD) as client:
        for label, op, expected, write, resize in CASES:
            text = source(op)
            path.write_text(text)
            us, log = compile_one(compiler, path, dest, "--runtime-index-checks", "--report-alloc")
            facts = [r for r in remarks(log) if r["kind"] == "footprint" and r["offset"] == text.index(op)]
            assert facts, log
            fact = facts[0]
            del fact["file"]
            assert fact.get("write") == write and fact.get("resize") == resize
            assert fact["outcome"] == ("bounded" if write else "escape-or-unsupported")
            build = client.build(sources={str(path): text})
            assert build.success, build.diagnostics
            original = execute(dest.read_bytes())
            assert expected == [r["result"] for r in original]
            assert original == execute(build.wasm)
            measured = execute(calls(dump(dest)))
            assert expected == [r["result"] for r in measured]
            profile = build.stats["phaseProfile"]
            rows.append(dict(case=label, footprint=fact, measured=measured, bytes=dest.stat().st_size,
                             freshUs=us, sessionUs=profile["total_us"], peakKiB=profile["peak_rss_kib"]))
    return rows


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        print(json.dumps(measure(Path(sys.argv[1]), Path(tmp) / "main.sq"), indent=1))
