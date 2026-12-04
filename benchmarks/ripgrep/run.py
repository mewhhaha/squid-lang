#!/usr/bin/env python3
"""Measure recursive literal search with published rg and matched host controls."""

import argparse
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import random
import re
import subprocess
import tarfile
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
RG_REVISION = "669cb4c755db20b26c3af3d923c042ae224c7496"
RG_SHA256 = "54268ab4643c00a290a29b0086066d64b3f56236dd805ec64629a86f9bd29fd0"
KERNEL_SHA256 = "b1a2562be56e42afb3f8489d4c2a7ac472ac23098f1ef1c1e40da601f54625eb"
RUST = "1.99.0"
GNU_TARGET = "x86_64-unknown-linux-gnu"
MUSL_TARGET = "x86_64-unknown-linux-musl"
BLOCK = 128 * 1024
MAPPED_BLOCK = 512 * 1024
VARIANTS = ["rg-mmap", "rg-buffered", "rust", "rust-direct", "squid-copy", "squid-direct"]
STATIC_RUNNER = f"cargo-static/{GNU_TARGET}/release/squid-literal-search"
GNU_SCANNER_ARCHIVE = "libsearch_scanner.a"
MUSL_SCANNER_ARCHIVE = "libsearch_scanner-musl.a"
STATIC_VARIANTS = ["rust-static", "rust-direct-static", "rust-window-static", "squid-borrowed-static"]
X64_STATIC_RUNNER = f"cargo-x64-static/{GNU_TARGET}/release/squid-literal-search"
X64_STATIC_VARIANTS = ["rust-direct-x64-static", "squid-direct-x64-static"]


@dataclass(frozen=True)
class Case:
    name: str
    root: str
    needle: str
    threads: int
    mode: str = "count"


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def verify(path, expected):
    if digest(path) != expected:
        raise ValueError(f"Archive checksum differs from the pinned release: {path}")


def generated_logs(out):
    root = out / "events"
    root.mkdir(exist_ok=True)
    for shard in range(16):
        with (root / f"shard-{shard:02}.jsonl").open("w") as stream:
            for row in range(65536):
                ident = (shard << 16) + row
                rare = ident % 4093 == 17
                level = "error" if rare else ("warn" if row % 7 == 0 else "info")
                message = "retry exhausted" if rare else "request completed"
                stream.write(f'{{"id":{ident},"level":"{level}","component":"api-{ident % 23}",'
                             f'"message":"{message}","elapsed_us":{(ident * 31337) % 4000000}}}\n')
    return root


def edges(out):
    root = out / "edges"
    root.mkdir(exist_ok=True)
    long = (b"ab" * 127) + b"z"
    (root / "first-window-boundary.log").write_bytes(b"x" * (4096 - 3) + b"marker\n")
    (root / "boundary.log").write_bytes(b"x" * (BLOCK - 3) + b"marker\nlast marker marker")
    (root / "long-line.log").write_bytes(b"marker" + b" " * (2 * BLOCK) + b"marker\r\nlast")
    (root / "long-literal.log").write_bytes(b"x" * (BLOCK - 90) + long + b"\n" + long)
    (root / "candidate-mask.log").write_bytes(b"m0000r m0000r marker marker" + b"x" * 40 + b"\n")
    # A hit at the expected offset can belong to the following line.
    shifted_lines = (b"a" * 12 + b"marker\n") * 4 + b"marker\naaaaamarker\n"
    (root / "shifted-lines.log").write_bytes(shifted_lines * 100 + b"marker")
    (root / "newline-boundary.log").write_bytes(b"x" * (BLOCK - 6) + b"marker\nmarker\r\n")
    (root / "utf8.log").write_bytes("🌊 marker\r\n🌊 🌊\nlast".encode())
    (root / "binary.log").write_bytes(b"\0marker\0\xff\n\0")
    (root / "empty.log").write_bytes(b"")
    rng = random.Random(552)
    for length in range(1, 128):
        (root / f"sample-{length:03}").write_bytes(bytes(rng.choice(b"xa\n\r\0") for _ in range(length)))
    cases = [Case(f"edge-{i}-{mode}", "edges", needle, 2, mode)
             for i, needle in enumerate(["marker", "a", "🌊", long.decode(), "no such match"])
             for mode in ("count", "files")]

    prediction = out / "prediction-edges"
    prediction.mkdir(exist_ok=True)
    # A six-byte prefix can end a short line. A seven-byte prefix can
    # hold a complete matching line, so the second hit cannot skip it.
    (prediction / "short-prefix.log").write_bytes(b"xxxxxxmarker\nxxxxx\nmarker\r\n" * 512 + b"marker")
    (prediction / "long-prefix.log").write_bytes(b"xxxxxxxmarker\nmarker\nmarker\n" * 512)
    cases.extend(Case(f"prediction-{mode}", prediction.name, "marker", 2, mode)
                 for mode in ("count", "files"))

    stream_tail = out / "stream-tail"
    stream_tail.mkdir(exist_ok=True)
    # This file is exactly one full read, including lookahead. Its newline
    # belongs to the final window even if the refill finds EOF immediately.
    (stream_tail / "exact.log").write_bytes(b"marker" + b"x" * (BLOCK - 6) + b"\nlast")
    (stream_tail / "split.log").write_bytes(b"x" * (BLOCK - 1) + b"marker\nmarker")
    cases.append(Case("stream-tail-count", stream_tail.name, "marker", 2))
    mapped = out / "mapped-edges"
    mapped.mkdir(exist_ok=True)
    # One literal spans the first window. The following matched line spans the second.
    prefix = b"x" * (MAPPED_BLOCK - 3) + b"marker\nmarker"
    (mapped / "split.log").write_bytes(prefix.ljust(2 * MAPPED_BLOCK + 5, b"x") + b"marker\nmarker")
    cases.append(Case("mapped-tail-count", mapped.name, "marker", 2))
    switch = out / "rare-filter-edges"
    switch.mkdir(exist_ok=True)
    # The false starts trigger the filter switch before a split literal.
    prefix = b"x" * 4096 + b"m-----" * 20
    split = prefix.ljust(MAPPED_BLOCK - 3, b"x") + b"marker"
    (switch / "switch.log").write_bytes(split.ljust(2 * MAPPED_BLOCK + 3, b"x") + b"marker\nmarker")
    cases.append(Case("rare-filter-switch-count", switch.name, "marker", 1))
    directory = out / "directory-edges"
    nested = directory / "nested"
    nested.mkdir(parents=True, exist_ok=True)
    target = nested / os.fsdecode(b"file-\xff")
    target.write_bytes(b"marker\nmarker")
    for link, destination in ((directory / "file-link", target.relative_to(directory)),
                              (directory / "dir-link", nested.name),
                              (nested / "parent-link", "..")):
        if not link.is_symlink():
            link.symlink_to(destination)
    cases.extend(Case(f"directory-{mode}", directory.name, "marker", 2, mode)
                 for mode in ("count", "files"))
    return cases


def command(case, variant, out, static_target=GNU_TARGET):
    if variant.startswith("rg-"):
        return [out / "rg", "--no-config", "--encoding", "none", "--fixed-strings", "--text",
                "--hidden", "--no-ignore", "--color", "never", "--with-filename", "--null",
                "--mmap" if variant == "rg-mmap" else "--no-mmap", "--threads", str(case.threads),
                "--count" if case.mode == "count" else "--files-with-matches", "--", case.needle, case.root]
    if variant in STATIC_VARIANTS:
        runner = STATIC_RUNNER.replace(GNU_TARGET, static_target)
        return [out / runner, variant.removesuffix("-static"), str(case.threads),
                case.mode, "-", case.needle, case.root]
    if variant in X64_STATIC_VARIANTS:
        runner = X64_STATIC_RUNNER.replace(GNU_TARGET, static_target)
        return [out / runner, variant.removesuffix("-x64-static"), str(case.threads),
                case.mode, "-", case.needle, case.root]
    module = "scan-borrowed.so" if variant == "squid-borrowed" else "scan.so"
    return [out / "cargo/release/squid-literal-search", variant, str(case.threads),
            case.mode, out / module, case.needle, case.root]


def run_trial(case, variant, out, cpus, *, static_window_kib=512, static_target=GNU_TARGET):
    metrics = out / f"metrics-{os.getpid()}.txt"
    mask = ",".join(map(str, cpus[:case.threads]))
    # A fresh native wrapper keeps the Python launcher's RSS out of wait4.
    args = (command(case, variant, out) if static_target == GNU_TARGET
            else command(case, variant, out, static_target))
    argv = ["taskset", "-c", mask, out / "measure_proc", metrics, *args]
    with tempfile.TemporaryFile() as stdout, tempfile.TemporaryFile() as stderr:
        env = os.environ.copy()
        env.pop("SQUID_MAPPED_WINDOW_KIB", None)
        if variant in STATIC_VARIANTS:
            env["SQUID_MAPPED_WINDOW_KIB"] = str(static_window_kib)
        child = subprocess.run(argv, cwd=out, stdout=stdout, stderr=stderr, env=env)
        returncode = child.returncode
        try:
            if returncode not in (0, 1) or not metrics.is_file():
                stderr.seek(0)
                raise RuntimeError(f"{case.name}/{variant} failed ({returncode}): {stderr.read()!r}")
            wall_ms, cpu_ms, rss_bytes = metrics.read_text().split()
        finally:
            metrics.unlink(missing_ok=True)
        stdout.seek(0)
        data = stdout.read()
    if case.mode == "count":
        rows = re.findall(rb"[^\0]+\0[0-9]+\n", data)
        if b"".join(rows) != data:
            raise ValueError("Unexpected count output")
        count = sum(int(row.rsplit(b"\0", 1)[1]) for row in rows)
    else:
        rows = data.split(b"\0")[:-1]
        if data and not data.endswith(b"\0"):
            raise ValueError("Unexpected file listing output")
        count = len(rows)
    assert bool(rows) == (returncode == 0)
    output = hashlib.sha256(b"\0".join(sorted(rows))).hexdigest()
    return dict(wall_ms=float(wall_ms), cpu_ms=float(cpu_ms), rss_kib=int(rss_bytes) // 1024,
                files=len(rows), matches=count, output_sha256=output)


def parity(reference, sample, name):
    keys = ["files", "matches", "output_sha256"]
    if any(reference[key] != sample[key] for key in keys):
        raise ValueError(f"Output differs for {name}: {reference} vs {sample}")


def cdylib_flag(aot):
    help_text = subprocess.run([aot, "--help"], stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, text=True, check=False).stdout
    for flag in ("--cdylib", "--blot-cdylib"):
        if f"{flag}]" in help_text or f"{flag} " in help_text:
            return flag
    raise ValueError(f"{aot} does not advertise an AOT shared-library mode")


def build_static_runner(out, target_dir, env, *, target=GNU_TARGET, musl_cc=None, **scanner):
    flags = ["-Ctarget-feature=+crt-static", "-Clinker=clang", "-Clink-arg=-fuse-ld=lld"]
    if musl_cc is not None:
        flags = ["-Clink-self-contained=no", "-Crelocation-model=pic", f"-Clinker={musl_cc}",
                 "-Clink-arg=-pie"]
    subprocess.run(
        ["cargo", f"+{RUST}", "build", "--release", "--locked", "--manifest-path", HERE / "Cargo.toml",
         "--target", target, "--target-dir", out / target_dir],
        check=True, env={**env, "CARGO_ENCODED_RUSTFLAGS": "\x1f".join(flags), **scanner},
    )
    return flags


def prepare(args, out, target=GNU_TARGET):
    verify(args.ripgrep_archive, RG_SHA256)
    verify(args.kernel_archive, KERNEL_SHA256)
    executable = out / "rg"
    with tarfile.open(args.ripgrep_archive) as archive:
        executable.write_bytes(archive.extractfile("ripgrep-16.0.0-x86_64-unknown-linux-musl/rg").read())
    executable.chmod(0o755)
    subprocess.run(["tar", "-xJf", args.kernel_archive, "-C", out, "--wildcards",
                    "linux-6.12/net/*.[ch]", "linux-6.12/drivers/net/*.[ch]", "linux-6.12/fs/*.[ch]"], check=True)
    generated_logs(out)
    compiler = args.compiler.resolve()
    aot = args.aot.resolve() if args.aot else args.toolchain.resolve() / "bin/wtime-aot"
    env = {k: v for k, v in os.environ.items() if k not in {
        "SQUID_HOME", "SQUIDC_BIN", "WTIME_AOT_BIN", "SQUID_SEARCH_SCANNER_ARCHIVE", "SQUID_SEARCH_X64_OBJECT",
    }}
    std = ROOT / "std"
    subprocess.run([compiler, "build-project", HERE / "scan.sq", out / "scan.wasm",
                    "--std-root", std, "--prelude", std / "prelude.sq"], check=True, env=env)
    aot_flags = ["--backend", "x64", "--guard-pages", cdylib_flag(aot)]
    if args.target_cpu:
        aot_flags.extend(("--target-cpu", args.target_cpu))
    subprocess.run([aot, *aot_flags, out / "scan.wasm", "-o", out / "scan.so"], check=True)
    subprocess.run(["cargo", f"+{RUST}", "build", "--release", "--locked", "--manifest-path", HERE / "Cargo.toml"],
                   check=True, env={**env, "CARGO_TARGET_DIR": str(out / "cargo")})
    # Keep launcher memory out of small children's wait4 peak as far as possible.
    timer_driver = ["clang"]
    timer_flags = ["-O2", "-fuse-ld=lld", "-static-pie"]
    if target == MUSL_TARGET:
        timer_driver = ["zig", "cc", "-target", "x86_64-linux-musl"]
        timer_flags = ["-O2", "-static-pie"]
    subprocess.run([*timer_driver, *timer_flags, HERE.parent / "goose-suite/measure_proc.c",
                    "-o", out / "measure_proc"], check=True)
    toolchain = {"compiler_sha256": digest(compiler), "aot_sha256": digest(aot),
                 "aot_flags": aot_flags, "timer_driver": timer_driver, "timer_flags": timer_flags}
    musl_cc = None
    if target == MUSL_TARGET:
        toolchain["zig"] = subprocess.check_output(["zig", "version"], env=env, text=True).strip()
        musl_cc = out / "musl-cc"
        musl_cc.write_text('#!/bin/sh\nexec zig cc -target x86_64-linux-musl "$@"\n')
        musl_cc.chmod(0o755)
    if args.x64_static_host:
        obj = out / "scan.o"
        flags = [*aot_flags, "--object-prefix", "squid_search"]
        subprocess.run([aot, *flags, out / "scan.wasm", "-o", obj], check=True, env=env)
        rustflags = build_static_runner(out, "cargo-x64-static", env, target=target, musl_cc=musl_cc,
                                        SQUID_SEARCH_X64_OBJECT=str(obj))
        toolchain.update(x64_static_object_flags=flags, x64_static_rustflags=rustflags)
    if args.borrowed_aot:
        borrowed_aot = args.borrowed_aot.resolve()
        borrowed_wasm = out / "scan-borrowed.wasm"
        subprocess.run([compiler, "build-project", HERE / "scan_borrowed.sq", borrowed_wasm,
                        "--std-root", std, "--prelude", std / "prelude.sq"], check=True, env=env)
        cpu = args.target_cpu or "native"
        flags = ["--backend", "c", cdylib_flag(borrowed_aot), "--target-cpu", cpu]
        if args.static_host and flags[2] != "--cdylib":
            raise ValueError("--static-host requires Wtime with the current C launcher symbols")
        c_flags = ["-O3", "-flto=thin", "-fuse-ld=lld", f"-march={cpu}", "-fPIC", "-ffp-contract=off"]
        link_flags = [*c_flags, "-shared"]
        if args.static_host:
            link_flags.append("-Wl,-Bsymbolic-functions")
        else:
            link_flags.extend(("-fno-math-errno", "-fno-trapping-math", "-fvisibility=hidden"))
        with tempfile.TemporaryDirectory(prefix="borrowed-c-", dir=out) as temporary:
            generated = Path(temporary) / "generated"
            subprocess.run([borrowed_aot, *flags, borrowed_wasm, "-o", generated], check=True, env=env)
            sources = sorted(generated.glob("*.c"))
            subprocess.run(["clang", *link_flags, *sources, "-o", out / "scan-borrowed.so"],
                           check=True, env=env)
            if args.static_host:
                archive_name = GNU_SCANNER_ARCHIVE if musl_cc is None else MUSL_SCANNER_ARCHIVE
                archive = Path(temporary) / archive_name
                if musl_cc is None:
                    objects = [Path(temporary) / "scanner.o"]
                    object_flags = [*c_flags, "-nostdlib", "-no-pie", "-Wl,-r"]
                    subprocess.run(["clang", *object_flags, *sources, "-o", objects[0]], check=True, env=env)
                else:
                    zig_cpu = cpu.replace("x86-64", "x86_64").replace("x86_64-v", "x86_64_v")
                    # musl's calloc can fault in the full reserved Wasm memory.
                    # Use Wtime's demand-zero mapping for the linked archive.
                    object_flags = ["-O3", f"-march={zig_cpu}", "-fPIC", "-ffp-contract=off",
                                    "-DWT_LINEAR_MEMORY_NO_THP=1", "-c"]
                    objects = [Path(temporary) / f"{source.stem}.o" for source in sources]
                    for source, obj in zip(sources, objects, strict=True):
                        subprocess.run([musl_cc, *object_flags, source, "-o", obj], check=True, env=env)
                subprocess.run(["llvm-ar", "rcs", archive, *objects], check=True, env=env)
                archive = archive.replace(out / archive_name)
                rustflags = build_static_runner(out, "cargo-static", env, target=target, musl_cc=musl_cc,
                                                SQUID_SEARCH_SCANNER_ARCHIVE=str(archive))
                toolchain.update(static_object_flags=object_flags, static_rustflags=rustflags)
        toolchain.update(borrowed_aot_sha256=digest(borrowed_aot), borrowed_aot_flags=flags,
                         borrowed_link_flags=link_flags,
                         clang=subprocess.check_output(["clang", "--version"], env=env, text=True).splitlines()[0])
    return toolchain


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True, help="scratch and result directory")
    parser.add_argument("--toolchain", type=Path, help="extracted Linux x64 bundle with wtime-aot")
    parser.add_argument("--aot", type=Path, help="use this wtime-aot executable")
    parser.add_argument("--borrowed-aot", type=Path, help="add the borrowed Squid and windowed Rust arms")
    parser.add_argument("--static-host", action="store_true", help="add the linked borrowed scanner and Rust arms")
    parser.add_argument("--x64-static-host", action="store_true", help="add the linked native x64 scanner and Rust arms")
    parser.add_argument("--static-musl", action="store_true", help="use Zig and musl for the static runners")
    parser.add_argument("--static-window-kib", type=int, default=512, help="mapped input window of the static arms")
    parser.add_argument("--target-cpu", help="pass an explicit CPU target to wtime-aot")
    parser.add_argument("--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--ripgrep-archive", type=Path, required=True)
    parser.add_argument("--kernel-archive", type=Path, required=True)
    parser.add_argument("--cpus", required=True, help="four CPU IDs on distinct physical cores")
    parser.add_argument("--rounds", type=int, default=7)
    parser.add_argument("--skip-build", action="store_true", help="reuse inputs and build products from --out")
    args = parser.parse_args()
    if not args.skip_build and not (args.aot or args.toolchain):
        parser.error("building requires --toolchain or --aot")
    if args.static_host and not (args.skip_build or args.borrowed_aot):
        parser.error("--static-host requires a current --borrowed-aot when building")
    if args.static_musl and not (args.static_host or args.x64_static_host):
        parser.error("--static-musl requires --static-host or --x64-static-host")
    target = MUSL_TARGET if args.static_musl else GNU_TARGET
    if args.static_window_kib < 1 or args.static_window_kib * 1024 % os.sysconf("SC_PAGE_SIZE"):
        parser.error("--static-window-kib must specify a positive whole number of pages")
    cpus = [int(cpu) for cpu in args.cpus.split(",")]
    if args.rounds < 1 or len(cpus) != 4 or not set(cpus) <= os.sched_getaffinity(0):
        parser.error("expected positive rounds and four available CPUs")
    cores = {Path(f"/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list").read_text() for cpu in cpus}
    if len(cores) != 4:
        parser.error("choose four distinct physical cores")
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    toolchain = None if args.skip_build else prepare(args, out, target)
    borrowed = args.borrowed_aot or args.static_host
    variants = [*VARIANTS, "rust-window", "squid-borrowed"] if borrowed else VARIANTS
    artifacts = ["rg", "scan.wasm", "scan.so", "measure_proc", "cargo/release/squid-literal-search"]
    if borrowed:
        artifacts.extend(("scan-borrowed.wasm", "scan-borrowed.so"))
    if args.static_host:
        variants.extend(STATIC_VARIANTS)
        archive_name = MUSL_SCANNER_ARCHIVE if args.static_musl else GNU_SCANNER_ARCHIVE
        artifacts.extend((STATIC_RUNNER.replace(GNU_TARGET, target), archive_name))
    if args.x64_static_host:
        variants.extend(X64_STATIC_VARIANTS)
        artifacts.extend((X64_STATIC_RUNNER.replace(GNU_TARGET, target), "scan.o"))

    def trial(case, variant):
        return run_trial(case, variant, out, cpus, static_window_kib=args.static_window_kib,
                         static_target=target)

    edge_cases = edges(out)
    for case in edge_cases:
        reference = trial(case, "rg-mmap")
        for variant in variants[1:]:
            parity(reference, trial(case, variant), f"{case.name}/{variant}")
    print(f"Passed {len(edge_cases)} differential edge cases across all {len(variants)} variants", flush=True)

    cases = [Case("source-sparse-1", "linux-6.12", "NETDEV_TX_BUSY", 1),
             Case("source-sparse-4", "linux-6.12", "NETDEV_TX_BUSY", 4),
             Case("source-dense-4", "linux-6.12", "return", 4),
             Case("source-file-list-4", "linux-6.12", "return", 4, "files"),
             Case("logs-sparse-4", "events", "retry exhausted", 4),
             Case("logs-dense-4", "events", '"level":"info"', 4)]
    corpora = {}
    for name in sorted({case.root for case in cases}):
        paths = [path for path in (out / name).rglob("*") if path.is_file()]
        corpora[name] = dict(files=len(paths), bytes=sum(path.stat().st_size for path in paths))
    result = dict(ripgrep_revision=RG_REVISION, ripgrep_archive_sha256=RG_SHA256,
                  kernel_archive_sha256=KERNEL_SHA256, cpus=cpus, block_bytes=BLOCK, corpora=corpora,
                  build_toolchain=toolchain,
                  rust_version=subprocess.check_output(["rustc", f"+{RUST}", "--version"], text=True).strip(),
                  artifacts={name: digest(out / name) for name in artifacts},
                  cases=[case.__dict__ for case in cases], trials=[])
    if args.static_host:
        result["static_mapped_window_bytes"] = args.static_window_kib * 1024
    if args.static_host or args.x64_static_host:
        result["static_target"] = target
    for case in cases:
        reference = trial(case, "rg-mmap")
        for variant in variants[1:]:
            parity(reference, trial(case, variant), f"{case.name}/{variant} warm-up")
        for index in range(args.rounds):
            rotation = index % len(variants)
            order = variants[rotation:] + variants[:rotation]
            if index % 2:
                order.reverse()
            for variant in order:
                sample = trial(case, variant)
                parity(reference, sample, f"{case.name}/{variant}")
                result["trials"].append(dict(case=case.name, round=index + 1, variant=variant, **sample))
            print(f"{case.name} round {index+1}/{args.rounds} verified", flush=True)
    (out / "results.json").write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
