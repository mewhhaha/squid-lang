"""Build the same checked observer with different membership bodies, then run in V8."""
import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import platform
import statistics
import subprocess
import sys
import tempfile
import time

from programs import HERE, inputs, program

ROOT = HERE.parents[1]
COMPILER = "compiler-goose/build/squidc-goose-dev"


def digest(data):
    return hashlib.sha256(data).hexdigest()


def compiler_hash(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def build(compiler, src, out, flags, base):
    cmd = [compiler, "build-project", src, out, "--frontend-workers", "1",
           "--runtime-index-checks", "--std-root", base / "std", "--prelude",
           base / "std/prelude.sq", "--heap-mb", "64", "--report-alloc", *flags]
    with tempfile.TemporaryFile() as stdout, tempfile.TemporaryFile() as stderr:
        start = time.perf_counter_ns()
        with subprocess.Popen(cmd, stdout=stdout, stderr=stderr) as proc:
            _, status, usage = os.wait4(proc.pid, 0)
            proc.returncode = os.waitstatus_to_exitcode(status)
        elapsed = (time.perf_counter_ns() - start) / 1e6
        stdout.seek(0)
        stderr.seek(0)
        log, reports = stdout.read().decode(), stderr.read().decode().splitlines()
    if proc.returncode:
        raise RuntimeError(log + "\n".join(reports[-5:]))
    result = json.loads(log)
    assert result["success"]
    rss = usage.ru_maxrss / (1024 if sys.platform == "darwin" else 1)
    return dict(ms=elapsed, rss_kib=rss, **{k: result[k] for k in (
        "load_us", "check_us", "lower_us", "emit_us", "core_nodes", "wasm_bytes")},
        three=[r for r in reports if r.startswith("three: ")])


def run(args, work):
    suite = "semver" if args.ts else "public"
    files = inputs(args.ts)
    for name, body in files.items():
        (work / name).write_text(body)
    src = work / "version_range.sq"
    tags = ["stock", "view", "clock", "direct", "materialize"]
    result = dict(suite=suite, node=subprocess.check_output(["node", "-v"], text=True).strip(),
                  platform=platform.platform(), python=platform.python_version(),
                  sources={k: digest(v.encode()) for k, v in files.items()}, builds={})
    if args.four:
        sys.path.insert(0, str(args.four / "compiler-four"))
        sys.path.insert(0, str(args.four / "benchmarks/squid-four"))
        import heap_meter
        import tree
        result["tree_cases"] = tree.check()
        tags += ["off", "three"]

    def compiler_for(tag):
        return (args.four if tag in ("off", "three") else args.base) / COMPILER

    for tag in tags:
        compiler = compiler_for(tag)
        result["builds"][tag] = dict(compiler=compiler_hash(compiler), samples=[])
    for r in range(args.builds):
        order = tags[r % len(tags):] + tags[:r % len(tags)]
        for tag in order[::-1] if r % 2 else order:
            compiler = compiler_for(tag)
            start = time.perf_counter_ns()
            body = program(files, "stock" if tag in ("off", "three") else tag)
            gen_ms = (time.perf_counter_ns() - start) / 1e6
            src.write_text(body)
            out = work / (tag + ".wasm")
            row = build(compiler, src, out, ["--squid-three"] if tag == "three" else [], args.base)
            record = result["builds"][tag]
            for key, value in (("source", digest(body.encode())), ("wasm", digest(out.read_bytes())),
                               ("three", row.pop("three"))):
                assert record.setdefault(key, value) == value, (tag, key)
            record["samples"].append(dict(generate_ms=gen_ms, **row))
        print(f"build round {r + 1} passed", file=sys.stderr, flush=True)
    for tag in tags:
        compiler = compiler_for(tag)
        assert compiler_hash(compiler) == result["builds"][tag]["compiler"]
    if args.four:
        src.write_text(program(files, "stock"))
        try:
            build(compiler_for("three"), src, work / "strict.wasm", ["--squid-three-only"], args.base)
        except RuntimeError as error:
            diagnostic = json.loads(str(error).splitlines()[0])
            if "squid-three-only cannot lower" not in diagnostic.get("message", ""):
                raise
            result["strict"] = diagnostic["message"]
        else:
            result["strict"] = "compiled"
        for tag in tags:
            heap_meter.instrument(work / (tag + ".wasm"), work / (tag + "-meter.wasm"))
        report = result["builds"]["three"]["three"]
        assert report
        print("mixed backend", Counter(x.split()[1] for x in report), file=sys.stderr)
    output = subprocess.check_output(["node", HERE / "run.mjs", work, suite, str(args.rounds), *tags])
    result.update(json.loads(output))
    if args.four:
        for case in result["samples"].values():
            assert case["view"]["batch"]["bytes"] == case["view"]["setup"]["bytes"]
        last = result["samples"]["last"]["materialize"]
        assert last["batch"]["bytes"] > last["setup"]["bytes"]
    return result


def summarize(result):
    print(result["suite"], result["checks"], "checks per guest")
    print("variant   build_ms  RSS_KiB   core  wasm_B   single    first     last     miss   peak_B charged_B")
    for tag, record in result["builds"].items():
        rows = record["samples"]
        ms = statistics.median(x["ms"] + x["generate_ms"] for x in rows)
        rss = statistics.median(x["rss_kib"] for x in rows)
        times = [statistics.median(c[tag]["ms"]) for c in result["samples"].values()]
        last = result["samples"]["last"][tag]
        memory = ""
        if "batch" in last:
            memory = f'{last["batch"]["peak"]:9} {last["batch"]["bytes"] - last["setup"]["bytes"]:9}'
        print(f'{tag:12}{ms:7.1f}{rss:9.0f}{rows[0]["core_nodes"]:7}{rows[0]["wasm_bytes"]:8}',
              "".join(f"{x:9.4f}" for x in times), memory)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--base", type=Path, default=ROOT, help="stock compiler and shared std checkout")
    cli.add_argument("--ts", type=Path, help="authorized Squid-TS checkout")
    cli.add_argument("--four", type=Path, help="PR 336 checkout with compiler and WABT on PATH")
    cli.add_argument("--builds", type=int, default=3)
    cli.add_argument("--rounds", type=int, default=21)
    cli.add_argument("--json", type=Path)
    args = cli.parse_args()
    if args.builds < 1 or args.rounds < 1 or not __debug__:
        cli.error("use positive sample counts and enable Python assertions")
    with tempfile.TemporaryDirectory() as tmp:
        result = run(args, Path(tmp))
    if args.json:
        args.json.write_text(json.dumps(result, indent=2) + "\n")
    summarize(result)
