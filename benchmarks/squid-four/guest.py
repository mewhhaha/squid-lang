"""Build and compare full Squid-TS guests. Use the pinned client's own clock and preflight checks."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

import heap_meter
from measure import cpu_ticks, digest, order, scheduling, write_json
from common import check_client

AOT = ["--cdylib", "--backend", "x64", "--guard-pages", "--native-stack-mib", "1024", "--whole-program"]
PROJECTS = ["tiny", "zod", "trpc-server", "preview", "rxjs", "typeorm", "playwright", "training", "unions/intact", "unions/narrowed", "unions/nullable",
            "channels/attached", "channels/constrained", "channels/direct", "channels/nested"]


def tree(root):
    paths = sorted(p for p in root.rglob("*") if p.is_file())
    return dict(files=len(paths), extensions=Counter(p.suffix for p in paths),
                bytes=sum(p.stat().st_size for p in paths),
                sha256=digest(b"".join(str(p.relative_to(root)).encode() + b"\0" +
                                       bytes.fromhex(digest(p.read_bytes())) for p in paths)))


def identity(root):
    doc = json.loads((root / "built.json").read_text())
    for name, expected in doc["binaries"].items():
        assert digest((root / "build" / name).read_bytes()) == expected, (root, name)
    return doc


def check_meter(root):
    base = identity(root)
    probe = identity(root / "extra/meter")
    assert probe["meter"] and not base["meter"] and probe["input"] == base["binaries"]["tsc.wasm"]
    for name in ("library.bin", "library.proofs"):
        assert probe["binaries"][name] == base["binaries"][name], (root, name)


def prepare_training(ts, base):
    """Paths are inputs too. The guest allocates strings containing its cwd."""
    project = base / "_training"
    source = ts / "tests/inputs"
    target = project / "tests/inputs"
    if not project.exists():
        project.mkdir(parents=True)
        shutil.copytree(source, target)
        (project / "build").mkdir()
    assert tree(target) == tree(source)


def training_project(guest):
    project = guest.parent / "_training"
    output = project / "build/training"
    if output.exists():
        shutil.rmtree(output)
    return project


def build(ts, wasm, root, meter=False, untrained=False):
    """Match tools/build.sh. Compile a separate, untimed host for heap counts."""
    build = root / "build"
    result = root / "built.json"
    h = digest(wasm.read_bytes())
    if result.exists():
        doc = identity(root)
        assert doc["input"] == h and doc["meter"] == meter
        assert doc.get("untrained", False) == untrained
        if not meter and not untrained:
            assert doc["training_path_sha256"] == digest(os.fsencode(root.parent / "_training"))
        return doc
    build.mkdir(parents=True, exist_ok=True)
    shutil.copytree(ts / "lib", root / "lib", dirs_exist_ok=True)
    host = ts / "tools/tsc.c"
    if meter:
        heap_meter.host(host, build / "host.c")
        host = build / "host.c"
        heap_meter.instrument(wasm, build / "tsc.wasm")
    else:
        shutil.copyfile(wasm, build / "tsc.wasm")
    exe = build / "tsc"
    subprocess.run([os.environ.get("CC", "cc"), "-O2", "-Wall", host, "-o", exe], check=True)

    def aot(*extra):
        subprocess.run(["wtime-aot", "build/tsc.wasm", "-o", "build/tsc.so", *AOT, *extra], cwd=root, check=True)

    if meter:
        aot()
        for filename in ("library.bin", "library.proofs"):
            shutil.copyfile(root.parent.parent / "build" / filename, build / filename)
    else:
        counts = build / "tsc.counts"
        for name in ("library.bin", "library.proofs", "tsc.counts"):
            (build / name).unlink(missing_ok=True)
        if untrained:
            aot()
        else:
            aot("--count-blocks", counts)
            project = training_project(root)
            trained = subprocess.run([exe, "-p", "tests/inputs/training.json"], cwd=project, capture_output=True)
            assert trained.returncode in (1, 2) and b"error TS2322:" in trained.stdout and not trained.stderr, trained.stderr
            assert (project / "build/training").is_dir()
            aot("--block-counts", counts)
            counts.unlink()
            shutil.rmtree(project / "build/training")
        subprocess.run([exe, "--make-library"], cwd=root, check=True)
    doc = dict(input=h, meter=meter, aot=AOT, host=digest(host.read_bytes()),
               binaries={p: digest((build / p).read_bytes()) for p in
                         ("tsc", "tsc.wasm", "tsc.so", "library.bin", "library.proofs")})
    if untrained:
        doc["untrained"] = True
    elif not meter:
        doc["training_path_sha256"] = digest(os.fsencode(project))
    write_json(result, doc)
    return doc


def project_command(bench, guest, root, name, single):
    cmd = [guest / "build/tsc"]
    if single:
        cmd += ["--processes", "1", "--singleThreaded"]
    if name == "training":
        # On the pinned main compiler the threaded checker also reports
        # TS2430 in computed-names.ts. Compare within each scheduling mode.
        cmd += ["-p", "tests/inputs/training.json", "--sourceMap", "--pretty", "false"]
        return cmd, training_project(guest), 6098 if single else 6099
    if name in bench.RATTLE:
        folder, config, errors = bench.RATTLE[name]
        # With the guest's own standard library this pin accepts sentry.
        # Check both the count and the entire reply against the control.
        if name == "sentry":
            errors = 0
        cwd = root / folder
        if folder.startswith("t3code/apps/"):
            for extra in ("../../scripts", "../../vite.config.ts"):
                if (cwd / extra).exists():
                    cmd += ["--root", extra]
    else:
        if name not in PROJECTS:
            raise ValueError(f"Unknown project {name}")
        cwd = root / name
        config = "tsconfig.bench.json" if name in ("zod", "rxjs") else "tsconfig.json"
        errors = int(name == "rxjs")
    cmd += ["-p", config, "--noEmit", "--noCheck", "false", "--incremental", "false", "--pretty", "false"]
    if name == "preview" or name.startswith("t3-"):
        cmd += ["--composite", "false"]
    return cmd, cwd, errors


def metered(cmd, cwd, expected):
    exe, *rest = cmd
    path = exe.parents[1] / "extra/meter/build/tsc"
    result = subprocess.run([path, *rest], cwd=cwd, capture_output=True, timeout=300)
    assert (result.returncode, result.stdout) == expected, (result.stderr[:400], result.stdout[:150])
    counts = {k: int(v) for k, v in re.findall(r"^meter (\w+) (\d+)$", result.stderr.decode(), re.M)}
    assert set(counts) == set(heap_meter.METRICS) and len(result.stderr.splitlines()) == len(counts)
    return counts


def check_answers(bench, projects, guests, single, meter, pss_runs):
    answers = {}
    detail = {}
    for name in projects:
        first = None
        detail[name] = {}
        for tag, root in guests.items():
            cmd, cwd, errors = project_command(bench, root, projects[name], name, single)
            observed = {}
            if name == "training":
                raw, _ = bench.run(cmd, cwd, 300, observe=observed)
                assert raw[0] == 1 and len(re.findall(rb"error TS[0-9]+:", raw[1])) == errors
                outputs = tree(cwd / "build/training")
                assert outputs["files"] == 718
                data = dict(code=raw[0], errors=errors, diagnostic_sha256=digest(raw[1]), outputs=outputs,
                            inputs=tree(cwd / "tests/inputs"))
            else:
                check = bench.preflight(cmd, cwd, 300, errors, observe=observed)
                raw = check.raw
                config = cwd / cmd[cmd.index("-p") + 1]
                data = dict(code=raw[0], diagnostic_sha256=digest(check.diagnostics),
                            files_sha256=bench.source_list_digest(check.files, cwd),
                            config_sha256=digest(config.read_bytes()),
                            inputs_sha256=bench.input_digest(check.files, cwd, check.libraries), counts=check.counts)
            if first is None:
                first = data
                answers[name] = raw
            else:
                assert data == first and raw == answers[name], (tag, name, first, data)
            samples = [observed]
            for _ in range(1, pss_runs):
                cmd, cwd, _ = project_command(bench, root, projects[name], name, single)
                extra = {}
                repeated, _ = bench.run(cmd, cwd, 300, observe=extra)
                assert repeated == raw
                if name == "training":
                    assert tree(cwd / "build/training") == outputs
                samples.append(extra)
            detail[name][tag] = {**data, "memory": samples, "args": cmd[1:]}
            if meter:
                cmd, cwd, _ = project_command(bench, root, projects[name], name, single)
                detail[name][tag]["heap"] = metered(cmd, cwd, raw)
                if name == "training":
                    assert tree(cwd / "build/training") == outputs
            print("preflight", name, tag, data.get("counts", {}).get("Files", "emit"), flush=True)
    return answers, detail


def run(args, bench, guests):
    projects = dict.fromkeys(args.projects, args.inputs.resolve())
    configs = list(guests)
    binaries = {tag: identity(root) for tag, root in guests.items()}
    if len({bool(record.get("untrained")) for record in binaries.values()}) != 1:
        raise ValueError("use the same training policy for the entire comparison")
    answers, info = check_answers(bench, projects, guests, args.single, args.meter, args.pss_runs)
    manifest = dict(rounds=args.runs, tags=configs, projects=list(projects), single=args.single, meter=args.meter,
                    pss_runs=args.pss_runs,
                    guests=binaries,
                    checks={name: {tag: {k: v for k, v in data.items() if k != "memory"}
                                   for tag, data in by_tag.items()} for name, by_tag in info.items()})
    old, raw = args.out / "manifest.json", args.out / "samples.jsonl"
    if old.exists():
        assert json.loads(old.read_text()) == manifest, "choose a new output directory"
    else:
        write_json(old, manifest)
        write_json(args.out / "answers.json", info)
    done = set()
    if raw.exists():
        for line in raw.read_text().splitlines():
            item = json.loads(line)
            done.add((item["round"], item["project"], item["tag"]))
    with raw.open("a") as samples:
        for i in range(-1, args.runs):
            for name in projects:
                for tag in order(configs, i):
                    if (i, name, tag) in done:
                        continue
                    cmd, cwd, _ = project_command(bench, guests[tag], projects[name], name, args.single)
                    before = cpu_ticks()
                    answer, (wall, cpu, rss) = bench.run(cmd, cwd, 300)
                    host = scheduling(before)
                    if answer != answers[name]:
                        raise ValueError((tag, name, bench.difference(answers[name], answer)))
                    if name == "training":
                        assert tree(cwd / "build/training") == info[name][tag]["outputs"]
                    record = dict(round=i, project=name, tag=tag, wall_ms=wall, cpu_ms=cpu, rss_kib=rss, host=host)
                    samples.write(json.dumps(record) + "\n")
                    samples.flush()
            print("completed round", i, flush=True)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("task", choices=("build", "check", "time"))
    cli.add_argument("ts", type=Path)
    cli.add_argument("root", type=Path)
    cli.add_argument("out", type=Path)
    cli.add_argument("--tags", nargs="+", required=True)
    cli.add_argument("--inputs", type=Path)
    cli.add_argument("--projects", nargs="+", default=PROJECTS, help="names from PROJECTS or bench.RATTLE")
    cli.add_argument("--runs", type=int, default=16)
    cli.add_argument("--pss-runs", type=int, default=3, help="untimed group-memory samples per target")
    cli.add_argument("--single", action="store_true")
    cli.add_argument("--meter", action="store_true")
    cli.add_argument("--untrained", action="store_true", help="build without profiling for the separate capacity study")
    args = cli.parse_args()
    if args.untrained and args.task != "build":
        cli.error("--untrained applies at build time")
    if args.pss_runs < 1:
        cli.error("--pss-runs must be positive")
    if args.task == "time" and (not args.inputs or (args.meter and not args.single)):
        cli.error("supply --inputs for timings and use --single for heap accounting")
    args.out = args.out.resolve()
    args.out.mkdir(exist_ok=True, parents=True)
    ts = args.ts.resolve()
    check_client(ts)
    sys.path.insert(0, str(ts / "tools"))
    import bench

    bench.adopt_workers()
    guests = {tag: args.root.resolve() / tag for tag in args.tags}
    if args.task != "time" or "training" in args.projects:
        prepare_training(ts, args.root.resolve())
    if args.meter and args.task != "build":
        for root in guests.values():
            check_meter(root)
    if args.task == "build":
        for tag, root in guests.items():
            wasm = args.out / tag / "tsc.wasm"
            print("build", tag, flush=True)
            build(ts, wasm, root, untrained=args.untrained)
            if args.meter:
                build(ts, wasm, root / "extra/meter", True)
    elif args.task == "time":
        run(args, bench, guests)
    else:
        from end_to_end import verify
        write_json(args.out / "end-to-end.json", verify(bench, guests, args.meter, tree, metered, training_project))
