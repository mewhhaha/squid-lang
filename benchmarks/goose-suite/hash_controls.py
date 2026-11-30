#!/usr/bin/env python3
"""Run both table hashes in Squid and Goose, with separate untimed probe counts."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import statistics
import subprocess
import tempfile

import run_suite as suite

HASHED_LRU_COMMIT = "8f3a2e088f70bcba7c68ce7961f994a89ea22b8d"


def replace_once(source, old, new):
    if source.count(old) != 1:
        raise ValueError(f"expected one occurrence of {old!r}")
    return source.replace(old, new)


def squid_source(name, source, reference, probes, phase="complete"):
    source = replace_once(
        source,
        "const REFERENCE_HASH: Bool = true",
        f"const REFERENCE_HASH: Bool = {str(reference).lower()}",
    )
    if probes:
        source = replace_once(source, "const COUNT_PROBES: Bool = false", "const COUNT_PROBES: Bool = true")
    if phase == "build":
        source = source.split("  // Split text on spaces", 1)[0] + """  let result = rng.emit_u32 #[] text.length
  result := rng.emit_u32 self text[0].to_u32
  return rng.emit_u32 result text[text.length - 1].to_u32
"""
    elif phase == "split":
        source = source.split("  // Count in an open-addressed", 1)[0] + "  return rng.emit_u32 #[] words.length\n"
    return source


def goose_source(name, source, reference, probes, phase="complete"):
    if name == "words":
        if phase == "build":
            return source.split("    // Split:", 1)[0] + """    print(text.len);
    print(text[0]);
    print(text[text.len - 1]);
}
"""
        if phase == "split":
            return source.split("    // Count,", 1)[0] + """    print(words.len);
}
"""
        if not reference:
            source = replace_once(source, "fn main() {", """fn fnv_key(key: u8[:]) -> u64 {
    var h: u64 = 14695981039346656037;
    for byte in key { h = (h ^ byte) * 1099511628211; }
    return h;
}

fn main() {""")
            source = replace_once(source, "var idx = hash(key) & mask;", "var idx = fnv_key(key) & mask;")
        if probes:
            source = replace_once(source, "var distinct = 0;", "var distinct = 0;\n    var probes: u64 = 0;")
            source = replace_once(source, "idx = (idx + 1) & mask;", "probes++;\n            idx = (idx + 1) & mask;")
            source = replace_once(source, "print(total);", "print(total);\n    print(probes);")
        return source

    if not reference:
        source = replace_once(
            source,
            "(key as u64 * 0x9E3779B97F4A7C15 >> 24) & mask",
            "(((key as u64 * 0x9E3779B1) & 0xFFFFFFFF) ^ (key as u64 >> 16)) & mask",
        )
    if probes:
        source = replace_once(source, "var removes = 0;", "var removes = 0;\n    var probes: u64 = 0;")
        for line, index, key in [
            ("let at = find(key);", "at", "key"),
            ("let lat = find(lru.key);", "lat", "lru.key"),
            ("ins = find(key);", "ins", "key"),
        ]:
            source = replace_once(
                source, line, f"{line}\n        probes += (({index} + nslots - home({key})) as u64) & mask;"
            )
        source = replace_once(source, "print(vals);", "print(vals);\n    print(probes);")
    return source


def run(argv):
    result = suite.run_measured([str(arg) for arg in argv])
    if result["code"]:
        raise RuntimeError(f"{argv}: {result['err']}")
    return result["out"].splitlines(), result["ms"]


def build_variants(work, bench, n, wtime, runner, baseline_aot, words_phases):
    name = bench["name"]
    squid_file = bench["squid"][0]["file"]
    goose_file = bench["goose"][0]["file"]
    squid_original = suite.SQUID_SRC_DIR / squid_file
    goose_original = suite.GOOSE_BENCH_DIR / "goose" / goose_file
    source_root = work / "sources"
    squid_src = source_root / "squid"
    goose_src = source_root / "goose"
    for path in (squid_src, goose_src):
        path.mkdir(parents=True, exist_ok=True)
    (squid_src / "rng.sq").write_bytes((squid_original.parent / "rng.sq").read_bytes())
    (goose_src / "rng.goose").write_bytes((goose_original.parent / "rng.goose").read_bytes())
    if name == "lru":
        # Compare hashes on the archived open-addressed implementation.
        # The dense-key benchmark now indexes the key domain directly.
        archived = squid_original.relative_to(suite.ROOT).as_posix()
        squid_text = subprocess.check_output(
            ["git", "show", f"{HASHED_LRU_COMMIT}:{archived}"], cwd=suite.ROOT, text=True,
        )
    else:
        squid_text = squid_original.read_text()
    goose_text = goose_original.read_text()
    commands = {}
    probe_commands = {}
    previous_squid_src, previous_goose_src = suite.SQUID_SRC_DIR, suite.GOOSE_BENCH_DIR
    suite.SQUID_SRC_DIR, suite.GOOSE_BENCH_DIR = squid_src, source_root
    phases = {}

    def build(tag, reference, probes, phase="complete"):
        (squid_src / squid_file).write_text(squid_source(name, squid_text, reference, probes, phase))
        (goose_src / goose_file).write_text(goose_source(name, goose_text, reference, probes, phase))
        squid = suite.build_squid(suite.SQUIDC_DEFAULT, wtime, work, squid_file, n, tag)
        goose = suite.build_goose(suite.GOOSE_EXE_DEFAULT, work, goose_file, n, tag)
        for lang, result in (("squid", squid), ("goose", goose)):
            if not result["ok"]:
                raise RuntimeError(f"{tag} {lang}: {result['error']}")
        return {"squid": [runner, squid["so"]], "goose": [goose["exe"]]}

    try:
        for reference in (False, True):
            hash_name = "reference" if reference else "original-squid"
            for probes in (False, True):
                suffix = "-probes" if probes else ""
                tag = f"{name}-{hash_name}{suffix}"
                variants = build(tag, reference, probes)
                for lang, argv in variants.items():
                    (probe_commands if probes else commands)[f"{lang}/{hash_name}"] = argv
                if baseline_aot and not probes:
                    wasm = variants["squid"][-1].with_suffix(".wasm")
                    so = work / f"{tag}-baseline.so"
                    run([baseline_aot, "--backend", "x64", "--target-cpu", "native",
                         "--guard-pages", "--blot-cdylib", wasm, "-o", so])
                    commands[f"squid-baseline/{hash_name}"] = [runner, so]
        if name == "words" and words_phases:
            for phase in ("build", "split"):
                phases[phase] = build(f"{name}-{phase}", False, False, phase)
    finally:
        suite.SQUID_SRC_DIR, suite.GOOSE_BENCH_DIR = previous_squid_src, previous_goose_src
    return commands, probe_commands, phases


def measure(commands, probe_commands, reps):
    stdout, _ = run(next(iter(commands.values())))
    probes = {}
    for label, argv in probe_commands.items():
        output, _ = run(argv)
        if len(output) != len(stdout) + 1 or output[:-1] != stdout:
            raise ValueError(f"{label}: probe run changed output {output!r}")
        probes[label] = int(output[-1])
    if probes:
        for hash_name in ("original-squid", "reference"):
            if probes[f"squid/{hash_name}"] != probes[f"goose/{hash_name}"]:
                raise ValueError(f"{hash_name}: probe totals differ {probes}")

    samples = {label: [] for label in commands}
    for rep in range(-1, reps):
        order = list(commands)
        offset = rep % len(order)
        order = order[offset:] + order[:offset]
        if (rep // len(order)) % 2:
            order.reverse()
        for label in order:
            output, cpu_ms = run(commands[label])
            if output != stdout:
                raise ValueError(f"{label}: output differs {output!r}")
            if rep >= 0:
                samples[label].append(cpu_ms)
    return {
        "stdout": stdout,
        "extra_lookup_probes": probes,
        "samples_cpu_ms": samples,
        "median_cpu_ms": {label: statistics.median(times) for label, times in samples.items()},
        "executable_sha256": {
            label: hashlib.sha256(argv[-1].read_bytes()).hexdigest() for label, argv in commands.items()
        },
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--size", choices=suite.SIZE_NAMES, default="medium")
    parser.add_argument("--cpu", type=int, default=2)
    parser.add_argument("--reps", type=int, default=16)
    parser.add_argument("--baseline-aot", type=Path)
    parser.add_argument("--words-phases", action="store_true", help="also measure cumulative build and split controls")
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()
    if args.reps < 1:
        parser.error("--reps must be positive")
    os.sched_setaffinity(0, {args.cpu})
    wtime = suite.resolve_wtime_aot()
    evidence = {
        "size": args.size,
        "cpu": args.cpu,
        "repetitions": args.reps,
        "squidc_sha256": hashlib.sha256(suite.SQUIDC_DEFAULT.read_bytes()).hexdigest(),
        "wtime_aot_sha256": hashlib.sha256(wtime.read_bytes()).hexdigest(),
        "benchmarks": {},
    }
    if args.baseline_aot:
        evidence["baseline_aot_sha256"] = hashlib.sha256(args.baseline_aot.read_bytes()).hexdigest()
    with tempfile.TemporaryDirectory(prefix="squid-hash-controls-") as tmp:
        work = Path(tmp)
        suite._MEASURE_BIN = suite.build_measure_proc(work)
        runner = suite.build_squid_runner(work)
        for bench in suite.BENCHMARKS:
            name = bench["name"]
            if name in ("lru", "words"):
                n = bench["sizes"][suite.SIZE_NAMES.index(args.size)]
                commands, probes, phases = build_variants(
                    work, bench, n, wtime, runner, args.baseline_aot, args.words_phases,
                )
                result = {"input": n, **measure(commands, probes, args.reps)}
                if name == "lru":
                    result["squid_source_revision"] = HASHED_LRU_COMMIT
                if phases:
                    result["cumulative_phases"] = {
                        phase: measure(variants, {}, args.reps) for phase, variants in phases.items()
                    }
                evidence["benchmarks"][name] = result
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(evidence, indent=2) + "\n")


if __name__ == "__main__":
    main()
