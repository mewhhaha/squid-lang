"""Measure equivalent row updates with copies, nested branches and guard returns."""
import ctypes as c
from itertools import permutations
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap
import time

ROOT = Path(__file__).resolve().parents[4]
BEFORE, AFTER = map(Path, sys.argv[1:3])
VARIANTS = ("copy", "nested", "guard")
ORDER = list(permutations(VARIANTS))


def source(width, variant):
    check = "if i >= grid.length or j >= grid.length or i == j: return 0"
    read = "grid[i]"
    if variant == "copy":
        read += ".copy"
    body = f"""  let left = {read}
  grid[j][0] := seed + 3
  grid[j][1] := seed + 5
  return left[0] + left[{width - 1}] + grid[j][0] + grid[j][1]"""
    if variant == "nested":
        check = "if i < grid.length and j < grid.length and i != j:"
        body = textwrap.indent(body, "  ") + "\n  return 0"
    return f"""func edit (i: U32) -> (j: U32) -> (seed: U32): U32 =>
  let grid: #[#[{width}; U32]] = #[Array.create {width} seed, Array.create {width} (seed + 1)]
  {check}
{body}

io run (n: U32): U32 =>
  let sum = 0u32
  for k in 0..n:
    sum := self + edit (k & 1) ((k >> 1) & 1) k
  return sum
"""


def compile_guest(work, width, variant):
    src = work / f"{width}-{variant}.sq"
    src.write_text(source(width, variant))
    wasm = src.with_suffix(".wasm")
    args = ["build-project", src, wasm, "--std-root", ROOT / "std", "--prelude",
            ROOT / "std/prelude.sq", "--require-index-proofs"]
    old = subprocess.run([BEFORE, *args], capture_output=True)
    if variant == "guard":
        assert old.returncode and b"aliased_update" in old.stdout, old.stdout
    else:
        assert old.returncode == 0, old.stdout
        previous = wasm.read_bytes()
    subprocess.run([AFTER, *args], check=True, stdout=subprocess.DEVNULL)
    if variant != "guard":
        assert previous == wasm.read_bytes()
    print(width, variant, wasm.stat().st_size, "bytes", file=sys.stderr)
    lib = wasm.with_suffix(".so")
    subprocess.run([ROOT / "build/wtime-aot", wasm, "--cdylib", "--backend", "x64",
                    "-o", lib], check=True, stdout=subprocess.DEVNULL)
    return Guest(lib)


class Guest:
    def __init__(self, path):
        lib = self.lib = c.CDLL(str(path))
        lib.wtime_aot_new.argtypes = [c.c_void_p, c.c_void_p, c.c_uint64, c.POINTER(c.c_uint8)]
        lib.wtime_aot_new.restype = c.c_void_p
        lib.wtime_aot_call_export.argtypes = [c.c_void_p, c.c_char_p, c.c_size_t, c.c_uint64,
                                             c.POINTER(c.c_uint64), c.POINTER(c.c_uint8)]
        lib.wtime_aot_call_export.restype = c.c_int32
        lib.wtime_aot_drop.argtypes = [c.c_void_p]
        lib.wtime_aot_drop.restype = None
        trap = c.c_uint8()
        self.instance = lib.wtime_aot_new(None, None, 0, c.byref(trap))
        assert self.instance and not trap.value

    def batch(self, n, count):
        expected = sum(4*k + 8 + 2*(k & 1) for k in range(n) if k % 4 in (1, 2))
        value, trap = c.c_uint64(), c.c_uint8()
        call = self.lib.wtime_aot_call_export
        calls = [(b"run", n, expected), (b"squid:finish_invocation", 0, 0)]
        start = time.perf_counter_ns()
        for _ in range(count):
            for name, arg, result in calls:
                rc = call(self.instance, name, len(name), arg, c.byref(value), c.byref(trap))
                assert rc == trap.value == 0 and value.value == result, (rc, trap.value, value.value, result)
        return (time.perf_counter_ns() - start) / count / 1000


with tempfile.TemporaryDirectory() as tmp:
    print("width,round,copy_us,nested_us,guard_us", flush=True)
    for width in (2, 256, 4096):
        guests = {v: compile_guest(Path(tmp), width, v) for v in VARIANTS}
        for guest in guests.values():
            for n in (0, 1, 2, 3, 17, 256):
                guest.batch(n, 4)
        for i in range(30):
            times = {v: guests[v].batch(256, 16) for v in ORDER[i % 6]}
            print(width, i, *(round(times[v], 3) for v in VARIANTS), sep=",")
        for guest in guests.values():
            guest.lib.wtime_aot_drop(guest.instance)
