#!/usr/bin/env python3
"""Compare upstream and Squid-backed SWS over loopback HTTP/1.1."""

import argparse
from contextlib import contextmanager, suppress
import ctypes
import hashlib
from http.client import HTTPConnection
import json
import os
from pathlib import Path
import random
import resource
import signal
import socket
import subprocess
import time

from prepare import HERE, REVISION, RUST, build, output, run, sha256


clock_getcpuclockid = ctypes.CDLL(None).clock_getcpuclockid
clock_getcpuclockid.argtypes = [ctypes.c_int, ctypes.POINTER(ctypes.c_int)]
clock_getcpuclockid.restype = ctypes.c_int


class Case:
    def __init__(self, path, body, status=200, method="GET", byte_range=""):
        self.path = path
        self.body = body
        self.status = status
        self.method = method
        self.byte_range = byte_range

    def plan(self, length):
        return dict(path=self.path, status=self.status, method=self.method,
                    range=self.byte_range, bytes=length)


def corpus(root):
    def file(name, size):
        payload = hashlib.shake_256(os.fsencode(name)).digest(size)
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(payload)
        return payload

    small = []
    for i in range(128):
        directory = f"assets/g{i % 8}"
        filename = f"p{i:03}.bin"
        payload = file(f"{directory}/{filename}", 1024)
        routes = [f"/{directory}/{filename}?v={i}", f"/%61{directory[1:]}/{filename}",
                  f"/{directory}/./{filename}", f"/{directory}%2f{filename}"]
        small.append(Case(routes[i % len(routes)], payload))

    mixed = small[:96]
    for i in range(24):
        name = f"downloads/part{i:02}.bin"
        payload = file(name, 65536)
        mixed.append(Case("/" + name, payload))
        if i < 16:
            start = i * 256
            mixed.append(Case("/" + name, payload[start:start + 4096], 206,
                              byte_range=f"bytes={start}-{start + 4095}"))
    for i in range(8):
        mixed.append(Case(small[i].path, b"", method="HEAD"))
        mixed.append(Case(f"/missing/{i}.bin", None, 404))

    index = file("index.html", 768)
    controls = [Case("/", index), Case("/%2e%2e/index.html", index),
                Case("/%ff.bin", file(os.fsdecode(b"\xff.bin"), 512))]
    random.Random(373).shuffle(small)
    random.Random(530).shuffle(mixed)
    return {"small": small, "mixed": mixed, "controls": controls}


def request(port, case):
    connection = HTTPConnection("127.0.0.1", port, timeout=3)
    try:
        headers = {"Range": case.byte_range} if case.byte_range else {}
        connection.request(case.method, case.path, headers=headers)
        response = connection.getresponse()
        body = response.read()
        stable_headers = sorted((key.lower(), value) for key, value in response.getheaders()
                                if key.lower() != "date")
        if response.status != case.status or (case.body is not None and body != case.body):
            raise ValueError(f"{case.method} {case.path}: unexpected HTTP {response.status}, {len(body)} bytes")
        return dict(length=len(body), sha256=hashlib.sha256(body).hexdigest(), headers=stable_headers)
    finally:
        connection.close()


@contextmanager
def server(binary, module, root, cpus, log, *, manifest=None, config=None, ferron=None,
           immutable_misses=False):
    with socket.socket() as listener, log.open("w+") as transcript:
        listener.bind(("127.0.0.1", 0))
        listener.listen(socket.SOMAXCONN)
        port = listener.getsockname()[1]
        fd = listener.fileno()
        env = {k: v for k, v in os.environ.items() if not k.startswith(("SERVER_", "LISTEN_"))
               and k not in {"SQUID_HTTP_MODULE", "HTTP_ASSET_MANIFEST", "HTTP_IMMUTABLE_MISSES"}}
        if module is not None:
            env["SQUID_HTTP_MODULE"] = str(module)
        if manifest is not None:
            env["HTTP_ASSET_MANIFEST"] = str(manifest)
        if immutable_misses:
            env["HTTP_IMMUTABLE_MISSES"] = "1"
        args = ["taskset", "-c", cpus, str(binary)]
        if ferron:
            listener.close()
            pass_fds = ()
            ferron_config = log.with_suffix(".conf")
            cache = '    cache\n    file_cache_control "public, max-age=3600"\n' if ferron == "cache" else ""
            ferron_config.write_text(
                '{\n    tcp {\n        listen "127.0.0.1"\n    }\n}\n'
                f'*:{port} {{\n'
                f'    root {json.dumps(str(root))}\n'
                '    compressed false\n' + cache + '}\n'
            )
            args += ["run", "--config", str(ferron_config)]
        else:
            # SWS socket activation reserves the selected loopback port until startup.
            pass_fds = (fd,)
            env.update(LISTEN_FDS="1", LISTEN_FDS_FIRST_FD=str(fd))
            args += ["--root", str(root), "--fd", "0", "--log-level", "error", "--max-blocking-threads", "32"]
            if config is not None:
                args += ["--config-file", str(config)]
        child = subprocess.Popen(args, pass_fds=pass_fds, env=env, cwd=root.parent,
                                 stdout=transcript, stderr=subprocess.STDOUT, start_new_session=True)
        listener.close()
        try:
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline and child.poll() is None:
                try:
                    request(port, Case("/", None))
                    break
                except (OSError, ValueError):
                    time.sleep(0.025)
            else:
                raise RuntimeError(f"Server did not become ready. See {log}")
            yield child, port
        finally:
            with suppress(ProcessLookupError):
                os.killpg(child.pid, signal.SIGTERM)
            try:
                child.wait(timeout=5)
            finally:
                with suppress(ProcessLookupError):
                    os.killpg(child.pid, signal.SIGKILL)
                child.wait()


def validate(out, builds, module, root, cpus, workloads):
    def probe(port):
        return {name: [request(port, case) for case in cases] for name, cases in workloads.items()}

    with server(builds["rust"], module, root, cpus, out / "verify-rust.log") as (_, port):
        stable = probe(port)
    with server(builds["squid"], module, root, cpus, out / "verify-squid.log") as (_, port):
        actual = probe(port)
    for name, cases in workloads.items():
        for case, expected, observed in zip(cases, stable[name], actual[name], strict=True):
            if expected != observed:
                raise ValueError(f"HTTP parity failure for {case.method} {case.path}: {expected!r} vs {observed!r}")
        plan = [case.plan(response["length"]) for case, response in zip(cases, stable[name], strict=True)]
        (out / f"{name}.json").write_text(json.dumps(plan))
    total = sum(len(cases) for cases in workloads.values())
    print(f"HTTP parity for {total} responses including bodies and stable HTTP headers", flush=True)
    return total


def server_cpu_clock(pid):
    clock = ctypes.c_int()
    error = clock_getcpuclockid(pid, ctypes.byref(clock))
    if error:
        raise OSError(error, os.strerror(error))
    return clock.value


def peak_rss_kib(pid):
    status = Path(f"/proc/{pid}/status").read_text().splitlines()
    return int(next(line.split()[1] for line in status if line.startswith("VmHWM:")))


def trial(out, binary, module, root, case, profile, clients, requests, args, **server_options):
    def load(port, count):
        return json.loads(output("taskset", "-c", args.client_cpus, out / "http-load",
                                 "-base", f"http://127.0.0.1:{port}", "-plan", out / f"{profile}.json",
                                 "-workers", str(clients), "-count", str(count), timeout=120))

    with server(binary, module, root, args.server_cpus, out / f"{case}.log",
                **server_options) as (child, port):
        load(port, max(clients, min(requests // 5, 10000)))
        cpu_clock = server_cpu_clock(child.pid)
        cpu_before = time.clock_gettime_ns(cpu_clock)
        usage_before = resource.getrusage(resource.RUSAGE_CHILDREN)
        measured = load(port, requests)
        cpu_ns = time.clock_gettime_ns(cpu_clock) - cpu_before
        usage_after = resource.getrusage(resource.RUSAGE_CHILDREN)
        measured.update(server_cpu_us_per_request=cpu_ns / (1000 * requests),
                        peak_server_rss_kib=peak_rss_kib(child.pid),
                        client_cpu_seconds=(usage_after.ru_utime - usage_before.ru_utime
                                            + usage_after.ru_stime - usage_before.ru_stime))
        return measured


def cores(cpus):
    allowed = os.sched_getaffinity(0)
    ids = {int(cpu) for cpu in cpus.split(",")}
    if not ids <= allowed:
        raise ValueError(f"CPUs must be available in the current affinity mask: {allowed}")
    return {Path(f"/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list").read_text().strip()
            for cpu in ids}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True, help="scratch directory and results")
    parser.add_argument("--toolchain", type=Path, required=True, help="extracted Squid 0.8.0 Linux x64 archive")
    parser.add_argument("--server-cpus", required=True, help="comma-separated server CPU IDs")
    parser.add_argument("--client-cpus", required=True, help="comma-separated load-driver CPU IDs")
    parser.add_argument("--rounds", default=7, type=int)
    parser.add_argument("--serial-requests", default=20000, type=int)
    parser.add_argument("--parallel-requests", default=120000, type=int)
    parser.add_argument("--skip-build", action="store_true", help="reuse binaries already built in --out")
    args = parser.parse_args()
    if args.rounds < 1 or args.serial_requests < 1 or args.parallel_requests < 32:
        parser.error("expected positive rounds and a request count at least as large as the client count")
    if cores(args.server_cpus) & cores(args.client_cpus):
        parser.error("server and load driver need disjoint physical cores")
    out = args.out.resolve()
    toolchain = args.toolchain.resolve()
    if args.skip_build:
        builds = {"rust": out / "server-rust", "squid": out / "server-squid"}
        module = out / "normalize.so"
    else:
        builds, module = build(out, toolchain)
        run("go", "build", "-trimpath", "-o", out / "http-load", HERE / "load.go")
    root = out / "docroot"
    workloads = corpus(root)
    verified = validate(out, builds, module, root, args.server_cpus, workloads)
    suite = [("small", 1, args.serial_requests), ("small", 32, args.parallel_requests),
             ("mixed", 32, args.parallel_requests)]
    result = dict(revision=REVISION, rust_version=output("rustc", f"+{RUST}", "--version"),
                  squid_version=output(toolchain / "bin/squid", "--version"), go_version=output("go", "version"),
                  kernel=output("uname", "-sr"), server_cpus=args.server_cpus, client_cpus=args.client_cpus,
                  verified_http_responses=verified, sha256={name: sha256(path) for name, path in
                  {**builds, "aot_guest": module, "wasm": out / "normalize.wasm",
                   "squid_compiler": toolchain / "bin/squidc", "aot_compiler": toolchain / "bin/wtime-aot",
                   "load_driver": out / "http-load"}.items()}, trials=[])
    for profile, clients, requests in suite:
        for round_index in range(args.rounds):
            order = ["rust", "squid"] if round_index % 2 == 0 else ["squid", "rust"]
            for variant in order:
                case = f"{profile}-{clients}-{round_index + 1}-{variant}"
                measured = trial(out, builds[variant], module, root, case, profile, clients, requests, args)
                result["trials"].append(dict(profile=profile, clients=clients, round=round_index + 1,
                                              variant=variant, **measured))
                print(f"{case}: {measured['requests_per_second']:.0f} req/s, p99 {measured['p99_us']:.1f} us", flush=True)
    (out / "results.json").write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
