"""Measure Squid-TS's unmodified release script from a fresh checkout and empty CLI cache."""
import argparse
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tempfile
import time

from common import TS_REV, digest
from ports import prepare
from measure import TAGS, add_compilers, compiler_for, flags, variant
from measure import cpu_ticks, inventory, order, scheduling, staging, write_json


def snapshot(root, dest, hashes):
    # Training can produce different native code from byte-identical Wasm.
    # Keep each independent build runnable with the guest timing harness.
    (dest / "build").mkdir(parents=True, exist_ok=True)
    shutil.copytree(root / "lib", dest / "lib", dirs_exist_ok=True)
    programs = ("tsc", "tsc.so", "tsc.wasm", "library.bin", "library.proofs")
    for name in programs:
        shutil.copy2(root / "build" / name, dest / "build" / name)
    write_json(dest / "built.json", dict(input=hashes["tsc.wasm"], meter=False,
                                         binaries={name: hashes[name] for name in programs}))


def build(root, compiler, tag):
    launcher = root / "squidc"
    command = shlex.quote(str(compiler.resolve())) + ' "$@"'
    launcher.write_text("#!/bin/sh\nexec " + command + " " + shlex.join(flags(tag)) + "\n")
    launcher.chmod(0o700)
    env = dict(os.environ, XDG_CACHE_HOME=str(root / "cache"), SQUIDC_BIN=str(launcher))
    with tempfile.TemporaryFile() as output:
        before = cpu_ticks()
        start = time.perf_counter_ns()
        with subprocess.Popen(["tools/build.sh"], cwd=root, env=env, stdout=output, stderr=output) as proc:
            _, status, usage = os.wait4(proc.pid, 0)
            wall = time.perf_counter_ns() - start
            proc.returncode = os.waitstatus_to_exitcode(status)
        host = scheduling(before)
        output.seek(0)
        log = output.read()
    assert proc.returncode == 0 and b"360 of 360 cases" in log, log[-1000:]
    target = root / "build"
    programs = sorted([*target.glob("*.wasm"), *target.glob("*.so"),
                       target / "tsc", target / "library.bin", target / "library.proofs"])
    hashes = {p.name: digest(p.read_bytes()) for p in programs}
    sizes = {p.name: p.stat().st_size for p in programs}
    assert len(hashes) == 55
    return dict(wall_ms=wall / 1e6, cpu_ms=(usage.ru_utime + usage.ru_stime) * 1000, rss_kib=usage.ru_maxrss,
                wasm_bytes=sum(n for p, n in sizes.items() if p.endswith(".wasm")),
                native_bytes=sum(n for p, n in sizes.items() if p.endswith(".so")),
                tsc_so_bytes=sizes["tsc.so"], sizes=sizes, hashes=hashes, host=host)


def run(args):
    targets = {tag: compiler_for(args, tag) for tag in args.tags}
    dest = args.out.resolve()
    dest.mkdir(parents=True, exist_ok=True)
    tools = {name: digest(Path(shutil.which(name)).read_bytes()) for name in ("squid", "wtime-aot", "cc")}
    entries, sources = inventory(args.ts)
    # A file can declare both test and io. The inventory builds such
    # roots with --test, while tools/build.sh uses ordinary entry points.
    dual = [str(p) for p, test in entries.items() if test and re.search(rb"^io ", (args.ts / p).read_bytes(), re.M)]
    manifest = dict(ts=TS_REV, tags=list(targets), projects=["tools/build.sh"], rounds=args.runs, native=True,
                    dual_entries=dual,
                    stage_sha256=digest(os.fsencode(dest / "_stage")),
                    recipe=digest((args.ts / "tools/build.sh").read_bytes()), tools=tools,
                    sources=sources["sha256"], compilers={k: digest(v.read_bytes()) for k, v in targets.items()})
    config = dest / "manifest.json"
    if config.exists():
        assert json.loads(config.read_text()) == manifest
    else:
        write_json(config, manifest)
    raw = dest / "samples.jsonl"
    complete = {(r["round"], r["tag"]) for r in map(json.loads, raw.read_text().splitlines())} if raw.exists() else set()
    for i in range(-1, args.runs):
        for tag in order(list(targets), i):
            if (i, tag) in complete:
                continue
            with staging(dest) as tmp:
                root = tmp / "client"
                generation = prepare(args.ts, root, variant(tag))
                data = build(root, targets[tag], tag)
                data["port_us"] = generation.get("port_us", 0)
                if args.guests:
                    expected = json.loads((args.guests / tag / "built.json").read_text())
                    for name in ("tsc.wasm", "library.bin", "library.proofs"):
                        assert data["hashes"][name] == expected["binaries"][name], (tag, name)
                if i >= 0:
                    snapshot(root, dest / "rebuilds" / str(i) / tag, data["hashes"])
                if i == args.runs - 1 and not (dest / tag).exists():
                    # Preserve one build for the upstream Go comparisons.
                    if (root / "cache").exists():
                        shutil.rmtree(root / "cache")
                    root.rename(dest / tag)
            with raw.open("a") as sink:
                sink.write(json.dumps(dict(round=i, project="tools/build.sh", tag=tag, **data)) + "\n")
            print(i, tag, data["wall_ms"], data["rss_kib"], data["tsc_so_bytes"], flush=True)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("ts", type=Path)
    cli.add_argument("out", type=Path)
    add_compilers(cli)
    cli.add_argument("--guests", type=Path, help="verify the inputs used by guest.py")
    cli.add_argument("--runs", type=int, default=6)
    cli.add_argument("--tags", choices=TAGS, nargs="+", default=["stock", "three", "full"])
    run(cli.parse_args())
