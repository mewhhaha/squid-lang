"""Time identical Wasm in two Squid hosts, checking every U32 result."""

import argparse
from contextlib import ExitStack
import hashlib
import json
import os
from pathlib import Path
import statistics
import struct
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "build/squid"
BENCH = ROOT / "benchmarks"


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def measure(hosts, wasm, export, arg, expected, pairs):
    module = wasm.read_bytes()
    header = struct.pack("<IIQ", len(module), 0, 0)
    request = struct.pack("<II", len(export), 8) + export.encode() + struct.pack("<Q", arg)
    answer = struct.pack("<Q", expected)
    samples = [[], []]
    with ExitStack() as stack:
        workers = []
        for host in hosts:
            process = stack.enter_context(subprocess.Popen(
                [host, "squid-v2", "all-phase3-core"], stdin=subprocess.PIPE, stdout=subprocess.PIPE))
            workers.append(process)
            process.stdin.write(header + module)
        # Discard module loading, first-use lowering and process startup.
        for pair in range(-1, pairs):
            order = (0, 1)
            if pair % 2:
                order = (1, 0)
            for i in order:
                process = workers[i]
                start = time.perf_counter_ns()
                process.stdin.write(request)
                process.stdin.flush()
                status, length = struct.unpack("<IQ", process.stdout.read(12))
                reply = process.stdout.read(length)
                elapsed = time.perf_counter_ns() - start
                if status or reply != answer:
                    raise ValueError((hosts[i], wasm.name, export, arg, expected, reply))
                if pair >= 0:
                    samples[i].append(elapsed)
    for process in workers:
        if process.returncode:
            raise RuntimeError(f"Host exited with {process.returncode}")
    return samples


def fresh_processes(hosts, cmd, expected, pairs):
    samples = [[], []]
    for pair in range(-1, pairs):
        order = (0, 1)
        if pair % 2:
            order = (1, 0)
        for i in order:
            env = dict(os.environ, SQUID_GOOSE_HOST=str(hosts[i]))
            start = time.perf_counter_ns()
            reply = subprocess.check_output(cmd, env=env, timeout=60)
            elapsed = time.perf_counter_ns() - start
            if int(reply) != expected:
                raise ValueError((hosts[i], cmd, expected, reply))
            if pair >= 0:
                samples[i].append(elapsed)
    return samples


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--pairs", type=int, default=10)
    parser.add_argument("--cli-pairs", type=int, default=8)
    args = parser.parse_args()
    if min(args.pairs, args.cli_pairs) < 1:
        parser.error("pair counts must be positive")
    hosts = [args.baseline.resolve(), args.candidate.resolve()]
    fingerprints = [digest(host) for host in hosts]
    programs = {path: [("run", 7)] for path in sorted((BENCH / "idiomatic").glob("*.sq"))}
    programs[BENCH / "runtime-boundaries/registers.sq"] = [
        ("lookup", 131072), ("dot", 262144), ("recurrence", 1048576)]
    rows = []
    with tempfile.TemporaryDirectory() as temp:
        for path, cases in programs.items():
            wasm = Path(temp) / (path.stem + ".wasm")
            subprocess.run([CLI, "build", path, wasm], check=True, timeout=60, stdout=subprocess.DEVNULL)
            for export, arg in cases:
                cmd = [CLI, "run", wasm, export, str(arg)]
                expected = int(subprocess.check_output([*cmd, "--opt=peak"], timeout=90))
                if int(subprocess.check_output([*cmd, "--aot"], timeout=90)) != expected:
                    raise ValueError(f"Native backends disagree on {cmd}")
                samples = measure(hosts, wasm, export, arg, expected, args.pairs)
                before, after = [statistics.median(values) / 1e6 for values in samples]
                print(f"{path.stem} {export} {arg}  {before:.3f} → {after:.3f} ms  {before/after:.2f}×", flush=True)
                cli = fresh_processes(hosts, cmd, expected, args.cli_pairs)
                rows.append(dict(source=path.relative_to(ROOT).as_posix(), source_sha256=digest(path),
                                 wasm_sha256=digest(wasm), export=export, arg=arg, result=expected,
                                 before_ns=samples[0], after_ns=samples[1],
                                 cli_before_ns=cli[0], cli_after_ns=cli[1]))
    if fingerprints != [digest(host) for host in hosts]:
        raise RuntimeError("Host executable changed during measurement")
    report = dict(host_sha256=fingerprints, cli_sha256=digest(CLI),
                  pairs=args.pairs, cli_pairs=args.cli_pairs, runs=rows)
    args.output.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
