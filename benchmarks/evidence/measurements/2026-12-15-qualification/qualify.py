"""From the repository root, pass the pre-handler, previous and current compilers, then Wtime AOT."""
from pathlib import Path
import json
import re
import subprocess as sp
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "2026-12-15-evidence"))
from build_costs import ProjectClient, count, digest
from measure import probe
from scripts.check_optimizations import remarks, append_bound

GUARD = r"i32\.ge_u\s+if[^\n]*\n\s*unreachable\s+end"
STD = dict(std_root=Path("std"), prelude=Path("std/prelude.sq"))


def dump(path):
    return sp.check_output(["wasm2wat", path], text=True)


def instrument(wat, dest):
    extra = "global.get $guards i32.const 1 i32.add global.set $guards "
    wat = re.sub(GUARD, lambda m: extra + m[0], wat)
    wat = wat.rstrip()[:-1] + '\n(global $guards (export "guards") (mut i32) (i32.const 0)))'
    sp.run(["wat2wasm", "-", "-o", dest], input=wat, text=True, check=True)


def sources():
    for name, old, new in (("caller", ">= 2", ">= 1"), ("gap", "a < b", "a <= b"),
                           ("parser", "* 10", "* 11")):
        src = (HERE / f"{name}.sq").read_text()
        yield name, src, src.replace(old, new)
    for n in (9, 16, 32, 33):
        src = probe.fanout(n, False)
        yield f"fanout{n}", src, src.replace(f"x * 3 + {n}\n", "1000 / x\n")


def compile_one(compiler, src, dest, *opts, env=None):
    built = sp.run([compiler, "build-project", src, dest, "--std-root", "std",
                    "--prelude", "std/prelude.sq", *opts], capture_output=True, text=True, env=env)
    assert built.returncode == 0, (built.stdout, built.stderr)
    return json.loads(built.stdout)["total_us"], built.stderr


def packs(candidate, path):
    rows = []
    for count in (12, 18, 40):
        names = [f"x{i}" for i in range(count)]
        src = "io run (xs: #[U32]): U32 =>\n"
        src += "".join(f"  let {x} = xs[{i}]\n" for i, x in enumerate(names))
        tests = [f"{a} < {b}" for a, b in zip(names, names[1:])] + [f"{names[-1]} <= xs.length"]
        src += "  if " + " and ".join(tests) + ":\n    return xs[x0 + 2]\n  return 0\n"
        path.write_text(src)
        us, log = compile_one(candidate, path, path.with_suffix(".wasm"),
                              "--runtime-index-checks", "--report-alloc")
        totals = next(r for r in remarks(log) if r["kind"] == "opt-totals")
        assert totals["index_proven"] == int(count == 12)
        assert totals["index_dynamic"] + totals["index_proven"] == count + 1
        rows.append(dict(bindings=count, us=us, totals=totals))
    return rows


def capacity(candidate, path):
    src = next(src for group, variant, src in probe.cases() if variant == "reserve-inline")
    for pushes in (1, 2):
        path.write_text(src if pushes == 1 else src.replace("return @storage.push xs i",
            "let more = @storage.push xs i\n    return @storage.push more i"))
        _, log = compile_one(candidate, path, path.with_suffix(".wasm"), "--report-alloc")
        sites = [r for r in remarks(log) if "requiredBytes" in r]
        assert len(sites) == 2 - pushes, log
        if sites:
            stride = sites[0]["stride"]
            assert stride == 4
    for start, end, length, cap, fits in [(5, 0, 3, 12, True), (2, 7, 3, 32, True),
                                          (2, 7, 3, 31, False), (0, 0xffffffff, 2, 16, False)]:
        assert append_bound(stride, start, end, length, cap)["fits"] == fits
    return append_bound(stride, 0, 32768, 0, 131072)


def main(tmp, original, baseline, candidate, aot):
    jobs, results = [], []
    path = tmp / "main.sq"
    for name, src, edit in sources():
        assert src != edit
        runtime = name in ("caller", "gap")
        opts = ["--runtime-index-checks"] if runtime else []
        compilers = [("base", baseline), ("new", candidate)]
        if name == "parser":
            compilers.insert(0, ("original", original))
        for tag, compiler in compilers:
            path.write_text(src)
            samples = []
            row = dict(name=name, tag=tag, builds=samples)
            results.append(row)
            for rep in range(5):
                with ProjectClient(executable=compiler, entry=path, profile_backend=True,
                                   runtime_index_checks=runtime, **STD) as client:
                    for stage, source in enumerate((src, edit, src)):
                        built = client.build(sources={str(path): source})
                        assert built.success, built.diagnostics
                        p = built.stats["phaseProfile"]
                        samples.append([p["total_us"], p["peak_rss_kib"]])
                        if rep:
                            continue
                        label = f"{name}-{tag}-{stage}"
                        dest = tmp / (label + ".wasm")
                        dest.write_bytes(built.wasm)
                        wat = dump(dest)
                        row.setdefault("staticGuards", []).append(len(re.findall(GUARD, wat)))
                        row.setdefault("bytes", []).append(len(built.wasm))
                        if stage == 0:
                            first = built.wasm
                            row["indirect"] = wat.count("call_indirect")
                            if name == "parser":
                                row.update(count(first, 32768))
                                lib = dest.with_suffix(".so")
                                sp.run([aot, dest, "--backend", "x64", "--guard-pages",
                                        "--cdylib", "-o", lib], check=True)
                                row["nativeBytes"] = lib.stat().st_size
                        if stage == 2:
                            assert built.wasm == first
                        job = dict(path=str(dest), name=name, tag=tag, edited=stage == 1)
                        if stage == 0 and not name.startswith("fanout"):
                            job["counted"] = str(dest.with_suffix(".counted.wasm"))
                            instrument(wat, job["counted"])
                        jobs.append(job)
            if tag != "new":
                continue
            for stage, source in enumerate((src, edit)):
                path.write_text(source)
                dest = tmp / "fresh.wasm"
                costs, trace = [], []
                for rep in range(5):
                    plain, _ = compile_one(compiler, path, dest, *opts)
                    fresh = dest.read_bytes()
                    reported, log = compile_one(compiler, path, dest, *opts, "--report-alloc")
                    assert dest.read_bytes() == fresh
                    assert fresh == (tmp / f"{name}-new-{stage}.wasm").read_bytes()
                    costs.append([plain, reported])
                    _, timing = compile_one(compiler, path, dest, *opts, env={"SQUID_LSS_TRACE": "1"})
                    trace.append(sum(json.loads(re.search(r"lss: .* us=(\[.*\])", timing)[1])))
                facts = [r for r in remarks(log) if r["kind"] in
                         ("target-set", "target-sets", "index-proof", "storage-summary", "footprint", "handler")]
                for fact in facts:
                    fact.pop("file", None)
                row.setdefault("decisions", []).append(dict(us=costs, lssUs=trace, facts=facts))
                if name.startswith("fanout"):
                    size = int(name[6:])
                    if size <= 32:
                        assert f"closed={size} dispatch=over-limit" in log
                        assert ("division=possible" if stage else "division=absent") in log
                    else:
                        assert "budget=1 " in log
                    off = tmp / f"{name}-off-{stage}.wasm"
                    compile_one(compiler, path, off, env={"SQUID_NO_LSS": "1"})
                    jobs.append(dict(path=str(off), name=name, tag="disabled", edited=stage == 1))
    execution = sp.check_output(["node", "--no-liftoff", HERE / "execute.mjs"],
                                input=json.dumps(jobs), text=True)
    print(json.dumps(dict(compilers=[digest(Path(c).read_bytes()) for c in (original, baseline, candidate)],
                          packLimits=packs(candidate, path), capacity=capacity(candidate, path), results=results, timings=json.loads(execution)), indent=1))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        main(Path(tmp), *sys.argv[1:])
