"""Exercise the build policies through serve-project, then sample actual resource peaks."""
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

from measure import HERE, probe
from scripts.check_optimizations import RegionChecks, failures, POLICIES, digest
from scripts.integration.project_client import ProjectClient

NODE = """
const m = new WebAssembly.Module(require('fs').readFileSync(0));
const results = [0,1,7,32].map(n => {
  const e = new WebAssembly.Instance(m).exports;
  let answer;
  try { answer = e.run(n) >>> 0; }
  catch (error) {
    if (!(error instanceof WebAssembly.RuntimeError)) throw error;
    answer = 'trap';
  }
  return [answer, e.scratch?.value ?? 0, e.journal?.value ?? 0];
});
console.log(JSON.stringify(results));
"""


def run(wasm):
    return json.loads(subprocess.check_output(["node", "-e", NODE], input=wasm))


def instrument(wasm):
    # These fixtures have no persistent statics. ABI 8 globals 9 and 26
    # track stack_live_bytes and undo_sp. Subtract undo_base for bytes.
    wat = subprocess.check_output(["wasm2wat", "-"], input=wasm).decode()
    for name, pos, subtract in (("scratch", 9, ""), ("journal", 26, "global.get 24 i32.sub")):
        if name == "journal" and "$runtime.undo_reserve" not in wat:
            continue
        value = f"global.get {pos} {subtract}"
        wat, count = re.subn(rf"global.set {pos}\b", rf"""\g<0>
          {value} global.get ${name} i32.gt_u
          if {value} global.set ${name} end""", wat)
        assert count
        wat = wat.rstrip()[:-1] + f'\n  (global ${name} (export "{name}") (mut i32) (i32.const 0)))\n'
    return subprocess.check_output(["wat2wasm", "-", "-o", "-"], input=wat.encode())


def sequence():
    def source(name):
        return (HERE / f"{name}.sq").read_text()
    direct = next(src for group, kind, src in probe.cases() if group == "handler" and kind == "direct")
    nested = source("nested").replace("  use y <- Tick x\n  return y * 3", "  return x * 3")
    scalar = """@[noinline]
func apply (n: U32): U32 => return n + 4
io run (n: U32): U32 => return apply n
"""
    yield "scalar", scalar
    yield "unchanged", scalar
    yield "literal", scalar.replace("+ 4", "+ 5")
    siblings = scalar.replace("io run", """@[noinline]
func sibling (n: U32): U32 => return n * 3
io run""").replace("return apply n", "return apply n + sibling n")
    yield "siblings", siblings
    yield "one-leaf", siblings.replace("+ 4", "+ 5")
    yield "push", source("push")
    yield "repair", scalar
    yield "direct", direct
    yield "nested", nested
    yield "forward", source("nested")
    yield "opaque", source("dyn")
    yield "redirect", source("dyn").replace("x + 1", "x + 7")
    yield "state", source("state")
    yield "bounds", source("bound")
    yield "fork", source("fork")
    yield "layout", source("fork").replace("#[n, 20]", "#[n, 20, 42]")
    yield "recursive", """@[noinline]
func again (n: U32): U32 =>
  if n == 0:
    return 0
  return 100 / (1 + again (n - 1))
io run (n: U32): U32 => return again n
"""
    yield "revert", scalar


def check(compiler, path):
    options = dict(executable=compiler, entry=path, std_root=Path("std"), prelude=Path("std/prelude.sq"),
                   runtime_index_checks=True, profile_backend=True)
    identity = digest(compiler.read_bytes()) + ":runtime-index"
    cache = RegionChecks()
    rows = []
    path.write_text(next(sequence())[1])
    with ProjectClient(**options) as retained:
        for step, text in sequence():
            build = retained.build(sources={str(path): text})
            assert build.success, (step, build.diagnostics)
            with ProjectClient(**options) as fresh:
                control = fresh.build(sources={str(path): text})
            assert control.success, (step, control.diagnostics)
            start = time.perf_counter_ns()
            receipt = cache.check(build.wasm, "run", identity)
            elapsed = (time.perf_counter_ns() - start) // 1000
            reference = RegionChecks().check(control.wasm, "run", identity)
            statuses = {k: v["status"] for k, v in receipt["properties"].items()}
            assert statuses == {k: v["status"] for k, v in reference["properties"].items()}, step
            assert receipt["upperBytes"] == reference["upperBytes"], step
            observed = run(build.wasm)
            assert observed == run(control.wasm), step
            problems = list(failures(receipt, POLICIES, {}))
            if step in ("scalar", "unchanged", "literal", "repair", "direct", "revert"):
                assert not problems, problems
            if step == "unchanged":
                assert receipt["reused"] and not receipt["recomputed"]
                prior = cache.cache
                cache.budget = 1
                exhausted = cache.check(build.wasm, "run", identity)
                assert cache.cache is prior and len(list(failures(exhausted, POLICIES, {}))) == len(POLICIES)
                cache.budget = 128
                assert not cache.check(build.wasm, "run", "changed-version")["reused"]
                cache.check(build.wasm, "run", identity)
            if step == "literal":
                assert len(receipt["recomputed"]) == 2, receipt
            if step == "one-leaf":
                assert len(receipt["reused"]) == 1 and "sibling" in receipt["reused"][0]
                assert len(receipt["recomputed"]) == 2, receipt
            if step == "push":
                assert statuses["no-growth"] == statuses["no-owner"] == "violated", problems
            if step == "bounds":
                assert statuses["no-bounds"] != "proved" and observed[-1][0] == "trap"
            if step == "opaque":
                assert statuses["no-indirect"] == "violated" and receipt["upperBytes"]["scratch"] is None
            if step == "recursive":
                assert receipt["upperBytes"]["scratch"] is None, receipt
            peaks = {}
            if step in ("nested", "state", "fork", "layout", "direct"):
                measured = run(instrument(build.wasm))
                assert [v[0] for v in measured] == [v[0] for v in observed]
                for i, key in enumerate(("scratch", "journal"), 1):
                    bound = receipt["upperBytes"][key]
                    peaks[key] = max(v[i] for v in measured)
                    if bound is not None:
                        assert peaks[key] <= bound, (step, key, peaks, bound)
                if step == "nested":
                    assert peaks["scratch"] == receipt["upperBytes"]["scratch"] == 32
                    assert statuses["no-scratch"] == "violated"
                if step == "state":
                    assert peaks["scratch"] == receipt["upperBytes"]["scratch"] == 48
                if step == "fork":
                    assert peaks["scratch"] == receipt["upperBytes"]["scratch"] == 16
                    assert peaks["journal"] == receipt["upperBytes"]["journal"] == 24
                    assert list(failures(receipt, [], {"journal": 23}))
                    assert not list(failures(receipt, [], {"journal": 24}))
            profile = build.stats["phaseProfile"]
            rows.append(dict(step=step, buildUs=profile["total_us"], checkUs=elapsed,
                             peakRssKiB=profile["peak_rss_kib"],
                             backendUs=profile["phases"]["backend"]["us"],
                             relocatedOperands=build.stats.get("relocatedOperands"),
                             lowered=build.stats["frontend"]["body_lowerings"],
                             sameBytes=build.wasm == control.wasm, measured=peaks,
                             results=[v[0] for v in observed], **receipt))
    return dict(compiler=identity, edits=rows)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        print(json.dumps(check(Path(sys.argv[1]), Path(tmp) / "main.sq"), indent=2))
