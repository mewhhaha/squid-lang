#!/usr/bin/env python3
"""Build and compare Squid AOT with Rust and C++ on identical parallel workloads.

Each case times calls inside one process with a persistent pool. Build, process
startup, file loading, and pool creation are outside those timings. Speedups
divide the reference median by the case median. Checksums are decimal strings
so JSON consumers can preserve all 64 bits.
"""

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import shlex
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
ARMS = ("squid_fast", "squid_peak", "rust", "cpp")
WORKLOADS = {
    "mandelbrot_par": 2048,
    "ecs_tick_par": 500_000,
    "thumbnail_par": 2048,
    "ripgrep_par": None,
}
LOG_BYTES = 33 * 1024 * 1024

# Blot callbacks and parallel dispatch follow tools/squid-cli/src/aot_run.rs.
AOT_DRIVER = r"""
#define _POSIX_C_SOURCE 200809L
#include <dlfcn.h>
#include <inttypes.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct {
    void *ctx;
    uint8_t *mem;
} ActiveCall;

typedef int32_t (*HostCallback)(void *, ActiveCall *, uint32_t, uint64_t, uint64_t, uint64_t *);
typedef int32_t (*WorkerCall)(const ActiveCall *, uint32_t, const uint64_t *, uint64_t *, uint8_t *);

typedef struct {
    WorkerCall call;
    const ActiveCall *active;
    uint32_t slot, len, chunks, desc;
    atomic_uint next, failed;
} Job;

typedef struct {
    pthread_mutex_t mu;
    pthread_cond_t work, done;
    pthread_t workers[63];
    unsigned background, completed, epoch;
    int stop;
    Job *job;
    WorkerCall call;
    uint32_t dispatch_import;
    unsigned dispatches;
} Pool;

static void die(const char *message) {
    fprintf(stderr, "%s\n", message);
    exit(1);
}

static void drain(Job *job) {
    for (;;) {
        uint32_t k = atomic_fetch_add_explicit(&job->next, 1, memory_order_relaxed);
        if (k >= job->chunks || atomic_load_explicit(&job->failed, memory_order_relaxed)) {
            return;
        }
        uint64_t start = (uint64_t)k * job->len / job->chunks;
        uint64_t end = (uint64_t)(k + 1) * job->len / job->chunks;
        uint64_t args[] = {k, start, end, job->desc};
        uint64_t ignored;
        uint8_t trap = 0;
        int32_t rc = job->call(job->active, job->slot, args, &ignored, &trap);
        if (rc != 0) {
            fprintf(stderr, "pure worker slot %u chunk %u failed (rc=%d, trap=%u)\n",
                    job->slot, k, rc, (unsigned)trap);
            atomic_store_explicit(&job->failed, 1, memory_order_relaxed);
            return;
        }
    }
}

static void *worker(void *arg) {
    Pool *pool = arg;
    unsigned seen = 0;
    pthread_mutex_lock(&pool->mu);
    for (;;) {
        while (!pool->stop && seen == pool->epoch) {
            pthread_cond_wait(&pool->work, &pool->mu);
        }
        if (pool->stop) {
            pthread_mutex_unlock(&pool->mu);
            return NULL;
        }
        seen = pool->epoch;
        Job *job = pool->job;
        pthread_mutex_unlock(&pool->mu);
        drain(job);
        pthread_mutex_lock(&pool->mu);
        if (++pool->completed == pool->background) {
            pthread_cond_signal(&pool->done);
        }
    }
}

static int32_t dispatch(void *user, ActiveCall *active, uint32_t import,
                        uint64_t token, uint64_t bits, uint64_t *ret) {
    (void)token;
    Pool *pool = user;
    if (import != pool->dispatch_import || !active || !active->mem) {
        return 1;
    }
    uint32_t desc = (uint32_t)bits;
    uint32_t header[3];
    memcpy(header, active->mem + desc, sizeof header);
    Job job = {
        .call = pool->call, .active = active, .slot = header[0], .len = header[1],
        .chunks = header[2], .desc = desc,
    };
    if (job.chunks != 32 || job.len < job.chunks) {
        fprintf(stderr, "unexpected dispatch of %u items in %u chunks\n", job.len, job.chunks);
        return 1;
    }
    ++pool->dispatches;
    if (pool->background > 0) {
        pthread_mutex_lock(&pool->mu);
        pool->job = &job;
        pool->completed = 0;
        ++pool->epoch;
        pthread_cond_broadcast(&pool->work);
        pthread_mutex_unlock(&pool->mu);
    }
    drain(&job);
    if (pool->background > 0) {
        pthread_mutex_lock(&pool->mu);
        while (pool->completed != pool->background) {
            pthread_cond_wait(&pool->done, &pool->mu);
        }
        pool->job = NULL;
        pthread_mutex_unlock(&pool->mu);
    }
    *ret = 0;
    return atomic_load_explicit(&job.failed, memory_order_relaxed);
}

static void *symbol(void *lib, const char *name) {
    void *address = dlsym(lib, name);
    if (!address) {
        die(dlerror());
    }
    return address;
}

static uint8_t *read_log(const char *path, size_t *len) {
    FILE *file = fopen(path, "rb");
    if (!file || fseek(file, 0, SEEK_END) != 0) {
        die("open shared log");
    }
    long size = ftell(file);
    if (size <= 0 || fseek(file, 0, SEEK_SET) != 0) {
        die("size shared log");
    }
    *len = (size_t)size;
    uint8_t *bytes = malloc(*len);
    if (!bytes || fread(bytes, 1, *len, file) != *len) {
        die("read shared log");
    }
    fclose(file);
    return bytes;
}

static double elapsed_ms(struct timespec start, struct timespec end) {
    return (end.tv_sec - start.tv_sec) * 1000.0 + (end.tv_nsec - start.tv_nsec) / 1e6;
}

int main(int argc, char **argv) {
    if (argc != 7) {
        die("usage: driver LIB WORKLOAD INPUT THREADS WARMUPS ROUNDS");
    }
    unsigned threads = strtoul(argv[4], NULL, 10);
    unsigned long warmups = strtoul(argv[5], NULL, 10);
    unsigned long rounds = strtoul(argv[6], NULL, 10);
    if (threads < 1 || threads > 64 || rounds == 0) {
        die("expected 1..64 threads and at least one timed round");
    }

    void *lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!lib) {
        die(dlerror());
    }
    void *(*make)(void *, HostCallback, uint64_t, uint8_t *) = symbol(lib, "blot_aot_new");
    void (*drop)(void *) = symbol(lib, "blot_aot_drop");
    uint32_t (*imports)(void) = symbol(lib, "blot_aot_import_count");
    int32_t (*import_name)(uint32_t, const uint8_t **, size_t *, const uint8_t **, size_t *) =
        symbol(lib, "blot_aot_import_name");
    int32_t (*call)(void *, const uint8_t *, size_t, uint64_t, uint64_t *, uint8_t *) =
        symbol(lib, "blot_aot_call_export");
    int32_t (*bind)(void *, uint32_t, const uint8_t *, size_t) = symbol(lib, "blot_aot_bind_ro_memory");
    int32_t (*unbind)(void *, uint32_t) = symbol(lib, "blot_aot_unbind_ro_memory");

    Pool pool = {
        .mu = PTHREAD_MUTEX_INITIALIZER, .work = PTHREAD_COND_INITIALIZER,
        .done = PTHREAD_COND_INITIALIZER, .background = threads - 1,
        .call = symbol(lib, "blot_aot_call_pure_worker"), .dispatch_import = UINT32_MAX,
    };
    for (uint32_t i = 0; i < imports(); ++i) {
        const uint8_t *module, *name;
        size_t module_len, name_len;
        if (import_name(i, &module, &module_len, &name, &name_len) == 0
            && module_len == 9 && memcmp(module, "squid:par", 9) == 0
            && name_len == 8 && memcmp(name, "dispatch", 8) == 0) {
            pool.dispatch_import = i;
            break;
        }
    }
    if (pool.dispatch_import == UINT32_MAX) {
        die("missing squid:par.dispatch import");
    }
    for (unsigned i = 0; i < pool.background; ++i) {
        if (pthread_create(&pool.workers[i], NULL, worker, &pool) != 0) {
            die("pthread_create failed");
        }
    }

    uint8_t trap = 0;
    void *instance = make(&pool, dispatch, 0, &trap);
    if (!instance) {
        fprintf(stderr, "blot_aot_new failed (trap=%u)\n", (unsigned)trap);
        return 1;
    }
    const char *workload = argv[2];
    size_t workload_len = strlen(workload);
    uint8_t *log_owner = NULL;
    uint64_t arg;
    if (strcmp(workload, "ripgrep_par") == 0) {
        size_t len;
        log_owner = read_log(argv[3], &len);
        const uint8_t *log = log_owner;
        if (bind(instance, 1, log, len) != 0) {
            die("blot_aot_bind_ro_memory failed");
        }
        arg = len;
    } else {
        arg = strtoul(argv[3], NULL, 10);
    }
    unsigned expected_dispatches = strcmp(workload, "ecs_tick_par") == 0 ? 9 : 1;
    static const uint8_t finish[] = "squid:finish_invocation";
    for (unsigned long i = 0; i < warmups + rounds; ++i) {
        struct timespec start, end;
        uint64_t checksum, released;
        pool.dispatches = 0;
        clock_gettime(CLOCK_MONOTONIC, &start);
        int32_t rc = call(instance, (const uint8_t *)workload, workload_len, arg, &checksum, &trap);
        if (rc == 0) {
            // Squid ABI 8 exports squid:finish_invocation rather than blot:finish_invocation.
            rc = call(instance, finish, sizeof finish - 1, 0, &released, &trap);
        }
        clock_gettime(CLOCK_MONOTONIC, &end);
        if (rc != 0) {
            fprintf(stderr, "%s failed (rc=%d, trap=%u, iteration=%lu)\n",
                    workload, rc, (unsigned)trap, i);
            return 1;
        }
        if (pool.dispatches != expected_dispatches) {
            fprintf(stderr, "%s dispatched %u jobs, expected %u\n",
                    workload, pool.dispatches, expected_dispatches);
            return 1;
        }
        printf("%" PRIu64 " %.9f\n", checksum, elapsed_ms(start, end));
    }

    if (log_owner && unbind(instance, 1) != 0) {
        die("blot_aot_unbind_ro_memory failed");
    }
    pthread_mutex_lock(&pool.mu);
    pool.stop = 1;
    pthread_cond_broadcast(&pool.work);
    pthread_mutex_unlock(&pool.mu);
    for (unsigned i = 0; i < pool.background; ++i) {
        pthread_join(pool.workers[i], NULL);
    }
    pthread_cond_destroy(&pool.done);
    pthread_cond_destroy(&pool.work);
    pthread_mutex_destroy(&pool.mu);
    drop(instance);
    dlclose(lib);
    free(log_owner);
    return 0;
}
"""


def progress(message):
    print(message, file=sys.stderr, flush=True)


def run_command(command, env):
    return subprocess.run(command, cwd=ROOT, env=env, text=True, capture_output=True)


def require_success(process):
    if process.returncode:
        raise RuntimeError(
            f"{shlex.join(map(str, process.args))} exited with status {process.returncode}\n"
            f"{process.stdout}{process.stderr}"
        )


def compile_step(records, name, command, env):
    progress(f"Building {name}")
    start = time.perf_counter()
    process = run_command(command, env)
    elapsed_ms = (time.perf_counter() - start) * 1000
    require_success(process)
    records[name] = {"ms": elapsed_ms, "command": list(map(str, command))}


def compile_peak(records, aot, wasm, peak, work, env):
    base = [aot, wasm, "-o", peak, "--backend", "c", "--blot-cdylib"]
    command = [*base, "--c-opt=-O3"]
    progress("Building squid_peak")
    start = time.perf_counter()
    process = run_command(command, env)
    elapsed_ms = (time.perf_counter() - start) * 1000
    if process.returncode == 0 and peak.is_file():
        records["squid_peak_aot"] = {"ms": elapsed_ms, "command": list(map(str, command))}
        return "wtime-aot O3 cdylib", elapsed_ms

    # The current direct CLI emits a C project and only accepts O0 through O2.
    # O2 selects the source generation policy. Clang compiles that C at O3.
    if process.returncode == 0 and peak.is_dir():
        c_sources = peak.rename(work / "peak-c")
        records["squid_peak_emit_c"] = {"ms": elapsed_ms, "command": list(map(str, command))}
    else:
        if process.returncode != 2 or (
            "unrecognized argument --c-opt=-O3" not in process.stderr
            and "invalid --c-opt" not in process.stderr
        ):
            require_success(process)
            raise RuntimeError("wtime-aot did not emit a peak cdylib or C project")
        c_sources = work / "peak-c"
        progress("wtime-aot lacks --c-opt=-O3. Compiling its emitted C with Clang -O3.")
        compile_step(
            records, "squid_peak_emit_c",
            [aot, wasm, "-o", c_sources, "--backend", "c", "--blot-cdylib", "--c-opt", "O2"], env,
        )

    shards = sorted(c_sources.glob("*.c"))
    if not shards:
        raise RuntimeError(f"No generated C files in {c_sources}")
    compile_step(
        records, "squid_peak_clang",
        ["clang", "-O3", "-march=native", "-shared", "-fPIC", "-ffp-contract=off",
         "-fno-math-errno", "-fno-trapping-math", "-fvisibility=hidden", "-pthread",
         *shards, "-lm", "-o", peak],
        env,
    )
    return "wtime-aot C emission followed by Clang -O3", sum(
        records[key]["ms"] for key in ("squid_peak_emit_c", "squid_peak_clang")
    )


def artifact(path):
    with path.open("rb") as file:
        digest = hashlib.sha256()
        for block in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(block)
        return {"sha256": digest.hexdigest(), "bytes": os.fstat(file.fileno()).st_size}


def generate_log(path):
    """Write complete varied-length lines and return their expected match count."""
    remaining = LOG_BYTES
    matches = 0
    index = 0
    with path.open("wb") as file:
        while remaining:
            level = b"ERROR: retry ERROR: failed" if index % 17 == 0 else b"INFO: completed"
            padding = b"." * (index % 37)
            line = b"event=%08d service=benchmark " % index + level + b" " + padding + b"\n"
            if len(line) > remaining:
                file.write(b"." * (remaining - 1) + b"\n")
                break
            file.write(line)
            matches += index % 17 == 0
            remaining -= len(line)
            index += 1
    return matches


def read_samples(command, env, warmups, rounds, label, expected):
    process = run_command(command, env)
    require_success(process)
    lines = process.stdout.splitlines()
    if len(lines) != warmups + rounds:
        raise RuntimeError(f"{label}: expected {warmups + rounds} output rows, got {lines!r}")

    samples = []
    for index, line in enumerate(lines):
        try:
            checksum_text, ms_text = line.split()
            checksum = int(checksum_text)
            ms = float(ms_text)
        except ValueError as error:
            raise RuntimeError(f"{label}: invalid sample {line!r}") from error
        if not (0 <= checksum < 2**64 and math.isfinite(ms) and ms > 0):
            raise RuntimeError(f"{label}: invalid sample {line!r}")
        if expected is None:
            expected = checksum
        if checksum != expected:
            phase = f"warmup {index + 1}" if index < warmups else f"round {index - warmups + 1}"
            raise RuntimeError(f"CHECKSUM MISMATCH for {label}, {phase}: {checksum} != {expected}")
        if index >= warmups:
            samples.append(ms)
    return {
        "checksum_u64": str(expected),
        "runs_ms": samples,
        "median_ms": statistics.median(samples),
        "min_ms": min(samples),
    }, expected


def benchmark(args, work):
    env = dict(os.environ, TMPDIR=str(work), LC_ALL="C")
    build = {}
    wasm = work / "par_macro_bench.wasm"
    binaries = {
        "squid_fast": work / "squid-fast.so",
        "squid_peak": work / "squid-peak.so",
        "rust": work / "rust-bench",
        "cpp": work / "cpp-bench",
    }
    sources = {"squid": HERE / "par_macro_bench.sq",
               "rust": HERE / "par_macro_bench_rust.rs",
               "cpp": HERE / "par_macro_bench_cpp.cpp"}
    compile_step(
        build, "squid_wasm",
        [args.squidc, "build-project", sources["squid"], wasm,
         "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq"],
        env,
    )
    compile_step(
        build, "squid_fast_aot",
        [args.wtime_aot, wasm, "-o", binaries["squid_fast"], "--backend", "x64",
         "--blot-cdylib", "--guard-pages"],
        env,
    )
    peak_method, peak_ms = compile_peak(build, args.wtime_aot, wasm, binaries["squid_peak"], work, env)
    compile_step(
        build, "rust",
        ["rustc", "+1.99.0", "-C", "opt-level=3", "-C", "target-cpu=native", "-C", "lto=thin",
         sources["rust"], "-o", binaries["rust"]],
        env,
    )
    compile_step(
        build, "cpp",
        ["clang++", "-std=c++20", "-O3", "-march=native", "-pthread",
         sources["cpp"], "-o", binaries["cpp"]],
        env,
    )
    driver_c = work / "squid-driver.c"
    driver = work / "squid-driver"
    driver_c.write_text(AOT_DRIVER)
    compile_step(
        build, "squid_driver",
        ["clang", "-std=c11", "-O3", "-march=native", "-pthread", driver_c, "-ldl", "-o", driver],
        env,
    )

    log = work / "shared.log"
    log_matches = generate_log(log)
    warmups = 1
    rounds = 1 if args.verify_only else args.rounds
    threads = (1, 4, 8) if args.verify_only else args.threads
    workloads = {}
    for workload, input_size in WORKLOADS.items():
        progress(f"Running {workload} at {', '.join(map(str, threads))} threads")
        expected = log_matches if input_size is None else None
        by_arm = {arm: {} for arm in ARMS}
        for thread_count in threads:
            for arm in ARMS:
                command = [binaries[arm]] if arm in ("rust", "cpp") else [driver, binaries[arm]]
                command.extend([
                    workload, str(log if input_size is None else input_size),
                    str(thread_count), str(warmups), str(rounds),
                ])
                label = f"{workload}/{arm}/{thread_count} threads"
                by_arm[arm][thread_count], expected = read_samples(
                    command, env, warmups, rounds, label, expected,
                )
        for arm, runs in by_arm.items():
            for thread_count, result in runs.items():
                median = result["median_ms"]
                result["speedup_vs_1_thread"] = runs[1]["median_ms"] / median if 1 in runs else None
                result["speedup_vs_other_arms"] = {
                    other: by_arm[other][thread_count]["median_ms"] / median
                    for other in ARMS if other != arm
                }
        workloads[workload] = {"input": input_size if input_size is not None else "shared_log",
                               "checksum_u64": str(expected), "arms": by_arm}
        progress(f"  U64 checksum {expected}")

    paths = {**binaries, "squid_wasm": wasm, "squid_driver": driver, "shared_log": log,
             "squidc": args.squidc, "wtime_aot": args.wtime_aot,
             **{f"{arm}_source": source for arm, source in sources.items()}}
    return {
        "schema_version": 1,
        "mode": "verify-only" if args.verify_only else "benchmark",
        "checksums_match": True,
        "warmups": warmups,
        "rounds": rounds,
        "threads": list(threads),
        "machine": {"system": platform.system(), "architecture": platform.machine(),
                    "logical_cpus_available": len(os.sched_getaffinity(0))},
        "cold_compile_ms": {
            "squid_fast": build["squid_wasm"]["ms"] + build["squid_fast_aot"]["ms"],
            "squid_peak": build["squid_wasm"]["ms"] + peak_ms,
            "rust": build["rust"]["ms"],
            "cpp": build["cpp"]["ms"],
        },
        "build_steps": build,
        "squid_peak_build_method": peak_method,
        "artifacts": {name: artifact(path) for name, path in paths.items()},
        "workloads": workloads,
    }


def thread_counts(value):
    try:
        counts = tuple(int(item) for item in value.split(","))
    except ValueError as error:
        raise argparse.ArgumentTypeError("expected comma-separated thread counts") from error
    if any(not 1 <= count <= 64 for count in counts) or len(set(counts)) != len(counts):
        raise argparse.ArgumentTypeError("expected distinct thread counts from 1 to 64")
    return counts


def write_report(path, payload):
    with tempfile.TemporaryDirectory(prefix=".par-macro-report-", dir=path.parent) as scratch:
        temporary = Path(scratch) / "report.json"
        temporary.write_text(payload)
        temporary.replace(path)


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("--squidc", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--wtime-aot", type=Path,
                        default=ROOT.parent / "wtime/tools/wtime-aot/target/release/wtime-aot")
    parser.add_argument("--verify-only", action="store_true",
                        help="force one warmup and one run at 1, 4, and 8 threads")
    parser.add_argument("--rounds", type=int, default=7, help="timed iterations per case (default: 7)")
    parser.add_argument("--threads", type=thread_counts, default=(1, 4, 8), help="comma-separated counts (default: 1,4,8)")
    parser.add_argument("--out", type=Path, help="JSON file (default: stdout)")
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be positive")
    for option in ("squidc", "wtime_aot"):
        value = getattr(args, option)
        path = value if value.is_file() else shutil.which(os.fspath(value)) or value
        path = Path(path).resolve()
        if not path.is_file() or not os.access(path, os.X_OK):
            parser.error(f"--{option.replace('_', '-')} is not executable: {path}")
        setattr(args, option, path)

    try:
        with tempfile.TemporaryDirectory(prefix=".par-macro-", dir=HERE) as scratch:
            report = benchmark(args, Path(scratch))
        payload = json.dumps(report, indent=2, allow_nan=False) + "\n"
        if args.out:
            write_report(args.out, payload)
            progress(f"Wrote {args.out}")
        else:
            sys.stdout.write(payload)
    except (OSError, RuntimeError) as error:
        parser.exit(1, f"par macro benchmark failed: {error}\n")


if __name__ == "__main__":
    main()
