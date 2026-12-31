"""Fresh release builds, complete entry inventory, Core census and retained edits.

Linux. A round runs one process per configuration, alternating which member
of each pair comes first. Pass a new output directory for a new experiment.
No compiler or guest source is modified.
"""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import json
import os
from pathlib import Path
import platform
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from threading import Event
import time

from common import COMPILER, SQUID, STD, TS_REV, digest, write_json
from ports import VARIANTS, VERSION

sys.path.insert(0, str(SQUID / "scripts/integration"))
from project_client import ProjectClient

BUDGETS = ["--stack-mb", "1024", "--heap-mb", "1024", "--transport-mb", "512"]
LIMIT = 100_000_000
TSC = Path("src/tsc.sq")
GRAPH_TAGS = ("rebuild", "literal", "substitute", "bodies", "regions")
TAGS = (*VARIANTS, "off", "four", "bare", "trim", *GRAPH_TAGS)
COMPARISONS = ["stock", "four", "slice", "buffered", "three", "full"]
CUTS = ("no-collections", "no-cases", "both-deleted", "no-unroll")


def flags(tag):
    if tag in GRAPH_TAGS:
        return ["--squid-three-bits" if tag == "literal" else "--squid-three"]
    return [] if tag in ("stock", "bare", "trim", "off", *CUTS) else ["--squid-four"]


def add_compilers(cli):
    cli.add_argument("--main", type=Path, required=True)
    cli.add_argument("--compiler", type=Path, default=COMPILER)
    cli.add_argument("--rebuilt", type=Path, help="compiler for bare, rebuild and literal, defaults to --compiler")
    cli.add_argument("--trim", type=Path, help="compiler with the old specializations removed")
    cli.add_argument("--bodies", type=Path, help="graph compiler with region attempts removed")
    cli.add_argument("--regions", type=Path, help="graph compiler with whole-body attempts removed")


def compiler_for(args, tag):
    if tag == "stock":
        return args.main
    if tag in ("bare", "rebuild", "literal") and args.rebuilt:
        return args.rebuilt
    if tag in ("trim", "substitute", "bodies", "regions", *CUTS):
        key = "trim" if tag == "substitute" else tag
        path = getattr(args, key.replace("-", "_"))
        if not path:
            raise ValueError(f"{tag} needs --{key} EXECUTABLE")
        return path
    return args.compiler


def server(executable, tag, directory, entry, workers=1, **options):
    launcher = directory / "serve"
    args = options.pop("extra_flags", [])
    command = [str(executable.resolve())]
    if options.pop("isolate", False):
        command.insert(0, "setsid")
    launcher.write_text('#!/bin/sh\nexec ' + shlex.join(command) +
                        ' "$@" ' + shlex.join(flags(tag) + args) + '\n')
    launcher.chmod(0o700)
    return ProjectClient(executable=launcher, entry=entry, std_root=STD, prelude=STD / "prelude.sq",
                         frontend_workers=workers, semantic_workers=workers, runtime_index_checks=False, **options)


def inventory(root):
    """Enumerate actual entry files. Use the import graph to check the union."""
    files = sorted(p.relative_to(root) for d in ("src", "tests/squid") for p in (root / d).rglob("*.sq"))
    graph = {}
    entries = {}
    hashes = {}
    for path in files:
        data = (root / path).read_bytes()
        hashes[str(path)] = digest(data)
        graph[path] = {Path(os.path.normpath(path.parent / name))
                       for name in re.findall(r'from\s+"(\.[^"]+\.sq)"', data.decode())}
        if re.search(rb"^(?:io|test) ", data, re.M):
            entries[path] = bool(re.search(rb"^test ", data, re.M))

    def closure(start):
        todo, seen = [start], set()
        while todo:
            p = todo.pop()
            if p not in seen:
                todo.extend(graph[p])
                seen.add(p)
        return seen

    reach = {path: closure(path) for path in entries}
    assert set().union(*reach.values()) == set(files)
    assert (len(files), len(entries), len(reach[TSC])) == (572, 39, 526)
    return entries, dict(files=len(files), source_bytes=sum((root / p).stat().st_size for p in files),
                         entries={str(p): len(edges) for p, edges in reach.items()},
                         sha256=digest(json.dumps(hashes, sort_keys=True).encode()), sources=hashes)


def cpu_ticks():
    # The VM can lose time to the hypervisor. Read cumulative counters
    # outside the clock. Keep all samples regardless of scheduling noise.
    with open("/proc/stat") as stats:
        ticks = list(map(int, stats.readline().split()[1:9]))
    return sum(ticks), ticks[-1]


def scheduling(before):
    total, stolen = cpu_ticks()
    return dict(total_ticks=total - before[0], steal_ticks=stolen - before[1])


def phase_stats(profile):
    return {"phase_us": {k: v["us"] for k, v in profile["phases"].items()},
            "phase_rss_kib": profile["peak_rss_kib"]}


def memory_group(pid, stop):
    # Summing RSS would count pages inherited by workers multiple times.
    # This is a separate, untimed run. Sampling can perturb latency.
    peak = processes = samples = 0
    while True:
        total = count = 0
        for name in os.listdir("/proc"):
            if not name.isdigit():
                continue
            try:
                if os.getpgid(int(name)) == pid:
                    with open(f"/proc/{name}/smaps_rollup") as rollup:
                        total += next(int(line.split()[1]) for line in rollup if line.startswith("Pss:"))
                        count += 1
            except (FileNotFoundError, ProcessLookupError, StopIteration):
                continue
        if count:
            samples += 1
            peak = max(peak, total)
            processes = max(processes, count)
        if stop.wait(.1):
            break
    return dict(peak_pss_kib=peak, processes=processes, samples=samples)


@contextmanager
def observe_memory(pid, sample):
    if not sample:
        yield {}
        return
    assert os.getpgid(pid) == pid
    stop, result = Event(), {}
    with ThreadPoolExecutor(max_workers=1) as pool:
        future = pool.submit(memory_group, pid, stop)
        try:
            yield result
        finally:
            stop.set()
            result.update(future.result())


def allocation_counts(data):
    # The pinned Goose runtime reserves virtual regions with mmap. Physical
    # consumption comes from RSS and PSS. Count calls, never sum reservations.
    text = re.sub(rb"\x1b\[[0-9;]*m", b"", data)
    assert text.count(b"Memory usage summary") == 1
    counts = {}
    for name in (b"malloc", b"calloc", b"realloc", b"mmap(a)"):
        calls, requested, failed = re.search(re.escape(name) + rb"\|\s+(\d+)\s+(\d+)\s+(\d+)", text).groups()
        assert int(failed) == 0
        counts[name.decode()] = int(calls)
    return counts


def measure(cmd, path, stderr, sample=False, memusage=None):
    # wait4 reports one process high-water mark including reaped children.
    # Do not subtract two process-wide resource.getrusage(...).ru_maxrss values.
    env = {} if not memusage else dict(LD_PRELOAD=str(memusage), MEMUSAGE_NO_TIMER="1", MEMUSAGE_TRACE_MMAP="1")
    with tempfile.TemporaryFile() as output:
        before = cpu_ticks()
        start = time.perf_counter_ns()
        with subprocess.Popen(cmd, stdout=output, stderr=stderr, env=env, start_new_session=sample) as proc:
            with observe_memory(proc.pid, sample) as memory:
                _, status, usage = os.wait4(proc.pid, 0)
            elapsed = (time.perf_counter_ns() - start) // 1000
            proc.returncode = os.waitstatus_to_exitcode(status)
        host = scheduling(before)
        output.seek(0)
        data = output.read()
    if proc.returncode != 0:
        stderr.seek(0, 0)
        raise RuntimeError(cmd, data[:1500], stderr.read(1024))
    records = list(map(json.loads, data.splitlines()))
    assert len(records) == 1 and records[0]["success"]
    stats = records[0]
    if memusage:
        assert memory["processes"] == 1, "allocation accounting only covers a single process"
        stderr.seek(0)
        memory["libc_calls"] = allocation_counts(stderr.read())
    return dict(wall_us=elapsed, cpu_us=round((usage.ru_utime + usage.ru_stime) * 1e6), host=host,
                rss_kib=usage.ru_maxrss, **memory, wasm_sha256=digest(path.read_bytes()),
                # The persistent path reports checking and lowering together.
                pipeline="combined" if stats["lower_us"] == 0 and not stats["type_nodes"] else "separate",
                **phase_stats(stats["phase_profile"]),
                **{k: stats[k] for k in ("files", "source_bytes", "syntax_nodes", "core_nodes", "emitted_functions",
                                           "wasm_bytes", "total_us", "load_us", "check_us", "lower_us", "emit_us",
                                           "write_us", "teardown_us")})


def graph_coverage(lines, root, wasm, stats, dump=None):
    """Distinguish plans from final definitions after inlining and pruning."""
    files = sorted(p.relative_to(root) for d in ("src", "tests/squid") for p in (root / d).rglob("*.sq"))
    ordinals = {path: i for i, path in enumerate(files)}
    bodies, regions, local = {}, {}, {}
    remap = []
    for line in lines:
        if line.startswith(b"source-unit: "):
            _, unit, path = line.decode().strip().split(" ", 2)
            if Path(path).is_relative_to(root):
                local[int(unit)] = ordinals[Path(path).relative_to(root)]
        if line.startswith(b"three-live: "):
            mask = line.split()[1]
            assert set(mask) <= {48, 49}
            live = [i for i, bit in enumerate(mask) if bit == 49]
            # The unused-result pass can append new specialized copies
            # between two pruning passes. Keep these out of the original
            # definition counts even if their new index reuses an old one.
            if remap:
                assert len(mask) >= len(remap)
                remap.extend([None] * (len(mask) - len(remap)))
            remap = [remap[i] for i in live] if remap else live
        if not line.startswith(b"three: "):
            continue
        prefix, reason = line.decode().strip().split(" reason=", 1)
        _, kind, *pairs = prefix.split()
        fields = {k: int(v) for k, v in (pair.split("=") for pair in pairs)}
        site = tuple(fields[k] for k in ("function", "instance", "unit", "node"))
        row = dict(kind=kind, reason=reason, **fields)
        (regions if kind in ("region", "fastforward") else bodies)[site] = row
    plans = [*bodies.values(), *regions.values()]
    successful = [r for r in plans if r["kind"] != "residual"]
    # A survivor can also contain inlined code from other definitions.
    # Its category describes the emitter of its original definition.
    kinds = {r["function"]: "residual" for r in bodies.values()}
    for r in regions.values():
        if r["kind"] == "region" or kinds.get(r["function"]) != "region":
            kinds[r["function"]] = "fastforward" if r["kind"] == "fastforward" else "region"
    shapes = {}
    for r in bodies.values():
        if r["kind"] == "body":
            index = r["function"]
            kinds[index] = "body"
            # Classify complete bodies only. A function can contain many
            # disjoint regions, and a call does not have to reach any of them.
            origin = "client" if r["unit"] in local else "library"
            feature = next((k for k in ("collect", "budget", "stream", "loop") if r[k]), "scalar")
            label = f"{origin}_{feature}"
            assert shapes.setdefault(index, label) == label
    from heap_meter import read, wasm_sections
    sections = {kind: data for kind, _, data in wasm_sections(wasm.read_bytes()) if kind in (2, 10)}
    imported = 0
    if 2 in sections:
        listing = subprocess.check_output(["wasm-objdump", "-x", "-j", "Import", wasm], text=True)
        imported = len(re.findall(r" - func\[", listing))
    code = sections[10]
    count, at = read(code, 0)
    if not remap:
        remap = list(range(imported + count))
    assert count == stats["emitted_functions"] and len(remap) <= imported + count
    remap.extend([None] * (imported + count - len(remap)))
    classes, sizes, complete = {}, Counter(), {}
    for i, source in enumerate(remap[imported:], imported):
        length, start = read(code, at)
        at = start + length
        classes[i] = "specialized" if source is None else kinds.get(source, "unclassified")
        if source in shapes:
            complete[i] = shapes[source]
        sizes[classes[i]] += length
    assert at == len(code)
    if dump is not None:
        write_json(dump, dict(wasm=stats["wasm_sha256"], definitions=classes, bodies=complete))
    assert local
    # Unit IDs are local to one compilation. Number the client paths in
    # sorted order so shared modules can be counted once across all roots.
    by_kind = {kind: sorted({local[r["unit"]] for r in plans if r["unit"] in local and r["kind"] == kind})
               for kind in ("body", "region", "fastforward", "residual")}
    by_kind["compiled"] = sorted(set(local.values()))
    return dict(counts=Counter(r["kind"] for r in plans),
                client=Counter(r["kind"] for r in plans if r["unit"] in local),
                client_files=by_kind,
                client_units=len({r["unit"] for r in successful if r["unit"] in local}),
                surviving=Counter(classes.values()), surviving_bytes=sizes, surviving_bodies=Counter(complete.values()),
                decline=Counter(r["reason"] for r in bodies.values() if r["kind"] == "residual"),
                units=len({r["unit"] for r in successful}), instances=len({r["instance"] for r in successful}),
                **{k: sum(r[k] for r in successful)
                   for k in ("visits", "loop", "stream", "collect", "reads", "budget", "cells", "cases", "past")})


def cold(executable, tag, root, entry, test, workers, out, report=False, sample=False, memusage=None, dump=None):
    dest = out / (entry.stem + ".wasm")
    cmd = [executable, "build-project", root / entry, dest, "--std-root", STD, "--prelude", STD / "prelude.sq",
           *BUDGETS, "--inference-budget", str(LIMIT), "--profile", *flags(tag)]
    if workers:
        cmd.extend(["--frontend-workers", str(workers), "--semantic-workers", str(workers)])
    if test:
        cmd.append("--test")
    if report:
        cmd.append("--report-alloc")
    with tempfile.TemporaryFile() as stderr:
        result = measure(cmd, dest, stderr, sample, memusage)
        stderr.seek(0)
        if report:
            # Preserve the reason for every candidate, without storing paths or source text.
            result["census"] = dict(Counter(line.split(b"destination=")[1].strip().decode()
                                            for line in stderr if line.startswith(b"collection: ")))
            if tag in GRAPH_TAGS:
                stderr.seek(0)
                result["graphs"] = graph_coverage(stderr, root, dest, result, dump)
        elif not memusage:
            assert not stderr.read(1)
    return result


def resident(pid):
    # /proc includes earlier requests in VmHWM. VmRSS is the current process
    # after the reply. The fresh client of the next trial resets both.
    values = {}
    for row in Path(f"/proc/{pid}/status").read_text().splitlines():
        if row.startswith(("VmHWM:", "VmRSS:")):
            key, size, _ = row.split()
            values[key[:-1]] = int(size)
    return values


def changes(root):
    version, entry = root / VERSION, root / TSC
    text, source = version.read_text(), entry.read_text()
    cmp = text.replace("Ord.cmp a.major b.major", "Ord.cmp b.major a.major")
    leaf = source.replace("outcome.out.length + 64", "outcome.out.length + 65")
    assert text != cmp and source != leaf
    return [("initial", {}), ("unchanged", {}), ("space", {entry: source + "\n"}),
            ("literal", {entry: leaf}), ("comparator", {entry: source, version: cmp}),
            ("restore", {entry: source, version: text})]


def retained(executable, tag, root, workers, out, *, verify=False, sample=False):
    options = dict(inference_budget=LIMIT, profile_backend=True, extra_flags=BUDGETS)
    with server(executable, tag, out, root / TSC, workers or None, isolate=sample, **options) as client:
        for label, inputs in changes(root):
            before = cpu_ticks()
            start = time.perf_counter_ns()
            with observe_memory(client.pid, sample) as memory:
                reply = client.build(sources=inputs, timeout_ms=600_000)
            elapsed = (time.perf_counter_ns() - start) // 1000
            host = scheduling(before)
            if not reply.success:
                raise RuntimeError(label, reply.diagnostics[:3])
            stats = reply.stats
            signature = digest(reply.wasm)
            if label == "initial":
                base = signature
            elif label in ("restore", "space", "unchanged"):
                assert signature == base, label
            elif verify:
                # The server may emit relocatable code. Compare to the same
                # revision in a new server, with no previous successful build.
                with server(executable, tag, out, root / TSC, workers or None, **options) as fresh:
                    other = fresh.build(sources=inputs, timeout_ms=600_000)
                    if not other.success or reply.wasm != other.wasm:
                        raise AssertionError((label, tag, signature, digest(other.wasm)))
            yield dict(edit=label, wall_us=elapsed, host=host, wasm_bytes=len(reply.wasm), wasm_sha256=signature,
                       path=stats["analysis"]["path"], source_bytes=stats["sourceBytes"],
                       fresh=stats["freshModules"], cached=stats["cachedModules"], **resident(client.pid), **memory,
                       **phase_stats(stats["phaseProfile"]))


def order(configs, iteration):
    # Reverse each adjacent pair of rounds. Rotate starting positions too.
    at = (iteration // 2) % len(configs)
    result = configs[at:] + configs[:at]
    return result if iteration % 2 == 0 else result[::-1]


def variant(tag):
    return tag if tag in VARIANTS else "stock"


@contextmanager
def staging(dest):
    """Keep absolute input and output paths identical across variants."""
    path = dest / "_stage"
    path.mkdir()
    try:
        yield path
    finally:
        shutil.rmtree(path)


def run(args):
    targets = {tag: compiler_for(args, tag).resolve() for tag in args.tags}
    source = args.controls.resolve()
    out = args.out.resolve()
    out.mkdir(exist_ok=True, parents=True)
    inventories = {v: inventory(source / v) for v in set(map(variant, args.tags))}
    manifest = dict(ts=TS_REV, kernel=platform.release(), cpu=platform.machine(), workers=args.workers, strict=True,
                    stage_sha256=digest(os.fsencode(out / "_stage")),
                    host_cpus=len(os.sched_getaffinity(0)), budget=BUDGETS, inference=LIMIT,
                    controls={v: data for v, (_, data) in inventories.items()},
                    binaries={tag: digest(path.read_bytes()) for tag, path in targets.items()},
                    tags=args.tags, experiment=args.kind, rounds=args.runs, sample_memory=args.sample_memory,
                    memusage=digest(args.memusage.read_bytes()) if args.memusage else None)
    old = out / "manifest.json"
    if old.exists():
        assert json.loads(old.read_text()) == manifest, "choose a new output directory"
    else:
        write_json(old, manifest)
    raw = out / "samples.jsonl"
    completed = set()
    hashes = {}

    def check(sample):
        tag = sample["tag"]
        key = ("stock" if tag == "off" else tag), sample["entry"], sample.get("edit")
        actual = sample["wasm_sha256"]
        prior = hashes.setdefault(key, actual)
        if prior != actual:
            raise AssertionError((key, prior, actual))

    if raw.exists():
        for line in raw.read_text().splitlines():
            sample = json.loads(line)
            check(sample)
            completed.add((sample["round"], sample["tag"], sample["entry"], sample.get("edit")))
    entries = inventories[variant(args.tags[0])][0]
    if args.kind == "suite":
        entries = {p: test for p, test in entries.items() if p != TSC}
    elif args.kind != "audit":
        entries = {TSC: False}
    once = args.kind in ("audit", "verify") or args.sample_memory
    warm = args.kind in ("retained", "verify")
    with staging(out) as stage:
        root, build, compiler = stage / "client", stage / "build", stage / "squidc"
        build.mkdir()
        for v in inventories:
            shutil.copytree(source / v, stage / v)
        binaries = {exe: stage / f"compiler-{i}" for i, exe in enumerate(set(targets.values()))}
        for exe, copy in binaries.items():
            shutil.copy2(exe, copy)
        for iteration in (range(args.runs) if once else range(-1, args.runs)):
            for entry, test in entries.items():
                for tag in order(args.tags, iteration):
                    base = (iteration, tag, str(entry))
                    if base + (("restore" if warm else None),) in completed:
                        continue
                    (stage / variant(tag)).rename(root)
                    binaries[targets[tag]].rename(compiler)
                    if warm:
                        records = retained(compiler, tag, root, args.workers, build,
                                           verify=args.kind == "verify", sample=args.sample_memory)
                    else:
                        dump = out / f"{tag}-functions.json" if entry == TSC and tag in GRAPH_TAGS else None
                        records = [cold(compiler, tag, root, entry, test, args.workers, build,
                                        args.kind == "audit", args.sample_memory, args.memusage, dump)]
                        (out / tag).mkdir(exist_ok=True)
                        name = entry.stem + ".wasm"
                        (build / name).replace(out / tag / name)
                    for result in records:
                        sample = {"round": iteration, "tag": tag, "entry": str(entry), **result}
                        check(sample)
                        if base + (result.get("edit"),) not in completed:
                            with raw.open("a") as sink:
                                sink.write(json.dumps(sample, separators=(",", ":")) + "\n")
                        print(*base, sample.get("edit", ""), sample["wall_us"] / 1e6,
                              sample["wasm_bytes"], sample["wasm_sha256"][:12], flush=True)
                    compiler.rename(binaries[targets[tag]])
                    root.rename(stage / variant(tag))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("kind", choices=("cold", "retained", "suite", "audit", "verify"))
    cli.add_argument("controls", type=Path)
    cli.add_argument("out", type=Path)
    add_compilers(cli)
    cli.add_argument("--sample-memory", action="store_true", help="untimed Linux group PSS sampling")
    cli.add_argument("--memusage", type=Path, help="path to glibc libmemusage.so for single-worker allocation counts")
    cli.add_argument("--workers", type=int, default=0, help="zero uses the standard adaptive policy")
    cli.add_argument("--runs", type=int, default=1)
    for tag in CUTS:
        cli.add_argument("--" + tag, type=Path, help="compiler for the corresponding deletion control")
    cli.add_argument("--tags", nargs="+", choices=(*TAGS, *CUTS), default=COMPARISONS)
    options = cli.parse_args()
    for tag in CUTS:
        if tag in options.tags and not getattr(options, tag.replace("-", "_")):
            cli.error(f"{tag} needs --{tag} EXECUTABLE")
    if options.memusage and (not options.sample_memory or options.kind != "cold" or options.workers != 1):
        cli.error("--memusage requires cold --workers 1 --sample-memory")
    run(options)
