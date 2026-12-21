"""Run the same prepared-physics Wasm in two Goose hosts and swap CPUs."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import os
from pathlib import Path
import subprocess
import time

ROOT = Path(__file__).resolve().parents[4]


def run(host, cpu, wasm):
    env = dict(os.environ, SQUID_GOOSE_HOST=str(host.resolve()))
    start = time.monotonic_ns()
    report = subprocess.check_output(["taskset", "-c", str(cpu), ROOT / "build/squid", "run",
                                      wasm, "__squid_test_1"], text=True, env=env, timeout=300)
    elapsed = (time.monotonic_ns() - start) // 1000
    if report.strip() != "#[1112822612, 1, 71, 0]":
        raise RuntimeError(report)
    return elapsed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("wasm", type=Path)
    parser.add_argument("--cpus", nargs=2, type=int, default=[0, 1])
    args = parser.parse_args()
    hosts = [args.baseline, ROOT / "build/squid-host-goose"]
    print("wasm,host,cpu,wall_us")
    digest = sha256(args.wasm.read_bytes()).hexdigest()
    with ThreadPoolExecutor(2) as pool:
        for cpus in [args.cpus, args.cpus[::-1]]:
            jobs = [pool.submit(run, h, c, args.wasm) for h, c in zip(hosts, cpus)]
            for host, cpu, job in zip(hosts, cpus, jobs):
                print(digest, sha256(host.read_bytes()).hexdigest(), cpu, job.result(), sep=",", flush=True)


if __name__ == "__main__":
    main()
