"""Compare the same bitmap queries on V8 and Goose wtime's native backend."""

import ctypes as ct
import json
import os
import subprocess
import sys
import time
from pathlib import Path
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
VERSIONS = ["binary", "four_way", "estimate"]


def inputs(rows, layout, queries):
    # Match the permutation and checksum in bitmap.mjs. All blocks are dense.
    data = (ct.c_uint32 * (rows + 3))()
    data[:3] = [queries, 1, 1]
    hits = []
    for block in range(rows // 512):
        count = {
            "uniform": 128,
            "jitter": 127 if block % 2 else 129,
            "skew": 176 if block % 128 < 64 else 80,
        }[layout]
        for i in range(block * 512, (block + 1) * 512):
            rank = (i * 173 + block * 11) % 512
            score = 2 * rank + int(rank < count)
            data[i + 3] = score
            if score & 1:
                hits.append(9 * i + 1 + score)
    expected = len(hits)
    for i in range(queries):
        expected += hits[((i * 2654435761) & 0xFFFFFFFF) % len(hits)]
    return data, expected & 0xFFFFFFFF


def compile_native(module, output):
    aot = os.environ.get("WTIME_AOT_BIN", HERE.parents[2] / "wtime/build/wtime-aot")
    subprocess.run([aot, module, "--backend", "x64", "--cdylib", "-o", output], check=True)
    lib = ct.CDLL(output)
    ptr, byte, word = ct.c_void_p, ct.c_uint8, ct.c_uint64
    lib.wtime_aot_new.argtypes = [ptr, ptr, word, ct.POINTER(byte)]
    lib.wtime_aot_new.restype = ptr
    lib.wtime_aot_bind_ro_memory.argtypes = [ptr, ct.c_uint32, ptr, ct.c_size_t]
    lib.wtime_aot_call_export.argtypes = [
        ptr, ct.c_char_p, ct.c_size_t, word, ct.POINTER(word), ct.POINTER(byte)
    ]
    lib.wtime_aot_drop.argtypes = [ptr]
    lib.wtime_aot_drop.restype = None
    return lib


def invoke(lib, guest, name, arg):
    result, trap = ct.c_uint64(), ct.c_uint8()
    status = lib.wtime_aot_call_export(guest, name, len(name), arg, ct.byref(result), ct.byref(trap))
    if status:
        raise RuntimeError((name, status, trap.value))
    return result.value & 0xFFFFFFFF


def native(libs, data, expected):
    guests, samples = [], []
    try:
        for lib in libs:
            trap = ct.c_uint8()
            guest = lib.wtime_aot_new(None, None, 0, ct.byref(trap))
            if not guest:
                raise RuntimeError(f"wtime initialization failed with trap {trap.value}")
            guests.append(guest)
            if lib.wtime_aot_bind_ro_memory(guest, 1, data, ct.sizeof(data)):
                raise RuntimeError("could not bind scores")
        for r in range(36):
            row = [None] * len(libs)
            for j in range(len(libs)):
                i = (j + r) % len(libs)
                lib, guest = libs[i], guests[i]
                start = time.thread_time_ns()
                result = invoke(lib, guest, b"adaptive", len(data))
                invoke(lib, guest, b"squid:finish_invocation", 0)
                row[i] = time.thread_time_ns() - start
                if result != expected:
                    raise ValueError((VERSIONS[i], result, expected))
            samples.append(row)
        return samples
    finally:
        for lib, guest in zip(libs, guests):
            lib.wtime_aot_drop(guest)


def run(tmp, modules):
    libs = [compile_native(module, tmp / f"{name}.so") for module, name in zip(modules, VERSIONS)]
    path = tmp / "scores.bin"
    cmd = ["node", "--no-liftoff", "--no-wasm-lazy-compilation", HERE / "uniform.mjs", path]
    for layout, rows in [("uniform", 65536), ("uniform", 1048576),
                         ("jitter", 1048576), ("skew", 1048576)]:
        for queries in [0, 32768 if rows == 65536 else 65536]:
            data, expected = inputs(rows, layout, queries)
            path.write_bytes(bytes(data))
            for backend in ("v8", "wtime"):
                if backend == "wtime":
                    calls = 1
                    samples = native(libs, data, expected)
                else:
                    calls = (6 if queries else 48) if rows == 65536 else (2 if queries else 4)
                    args = [*cmd, str(calls), str(expected), *modules]
                    samples = json.loads(subprocess.check_output(args))
                print(json.dumps(dict(backend=backend, layout=layout, rows=rows, queries=queries,
                                      versions=VERSIONS, checksum=expected, calls=calls,
                                      cpu_ns=samples[6:])), flush=True)


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit("usage: uniform.py binary.wasm four-way.wasm estimate.wasm")
    with TemporaryDirectory() as folder:
        run(Path(folder), sys.argv[1:])
