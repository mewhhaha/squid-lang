"""Count retired user instructions in fresh compiler process trees on x86-64 Linux."""
import argparse
import ctypes
from hashlib import sha256
import json
import os
from pathlib import Path
import platform
import struct
import sys

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-13-gdev-syntax")
from cold import digest, measure


def compiler_counter():
    # perf_event_attr v0, PERF_TYPE_HARDWARE, PERF_COUNT_HW_INSTRUCTIONS.
    # Start disabled in Python. Enable on exec in the child, inheriting
    # across all compiler workers. Exclude kernel and hypervisor activity.
    if sys.platform != "linux" or platform.machine() != "x86_64":
        raise RuntimeError("The perf_event_open syscall number here is for x86-64 Linux")
    disabled, inherit, exclude_kernel, exclude_hv, enable_on_exec = 1, 2, 32, 64, 4096
    flags = disabled | inherit | exclude_kernel | exclude_hv | enable_on_exec
    attr = struct.pack("IIQQQQQ", 0, 64, 1, 0, 0, 0, flags).ljust(64, b"\0")
    libc = ctypes.CDLL(None, use_errno=True)
    fd = libc.syscall(298, attr, 0, -1, -1, 8)  # PERF_FLAG_FD_CLOEXEC
    if fd < 0:
        raise OSError(ctypes.get_errno(), os.strerror(ctypes.get_errno()))
    return os.fdopen(fd, "rb", buffering=0)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--root", type=Path, default=Path(".."))
    parser.add_argument("--pairs", type=int, default=16)
    args = parser.parse_args()
    binaries = dict(baseline=args.baseline, candidate=args.candidate)
    inputs = digest(args.root)
    hashes = {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    print(json.dumps(dict(inputs=inputs, binaries=hashes)), flush=True)
    for pair in range(args.pairs):
        for tag in list(binaries)[::(-1)**pair]:
            with compiler_counter() as counter:
                assert struct.unpack("Q", counter.read(8))[0] == 0
                row = measure(binaries[tag], args.root, False, False)
                instructions, = struct.unpack("Q", counter.read(8))
            assert instructions > 0
            print(json.dumps(dict(pair=pair, tag=tag, instructions=instructions, **row)), flush=True)
    assert inputs == digest(args.root)
    assert hashes == {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    print(json.dumps(dict(inputs=inputs)))


if __name__ == "__main__":
    main()
