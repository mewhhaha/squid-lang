"""Run parallel sparks whose workers make arrays, on the packaged host and on threads that this file starts."""

from concurrent.futures import ThreadPoolExecutor
import ctypes
import os
from pathlib import Path
import platform
import subprocess
import tempfile
import unittest

from support import HERE, ROOT, cli

FIXTURE = HERE / "compiler/parallel_workers_make_arrays.sq"
# What each entry returns for 6 and for 40.
RESULTS = {
    "records": (2260991054, 15949161),
    "nested_lists": (3317638280, 963390588),
    "trees": (39985169, 2699833532),
    "nested_par": (1227719524, 2061290688),
    "reduce": (715090347, 659258522),
    "grid": (3514238723, 1798321012),
    "frozen": (3415317528, 2171157721),
    "again": (3572078952, 3776734948),
    "lists": (42971534, 3236997318),
    "wides": (167749, 2894217356),
    "checked": (296759048, 4289967152),
    "maybe": (4380, 4092868779),
    "joined": (2647136057, 738402935),
    "slots": (1941081385, 2590729232),
    "mixed": (3001350180, 998796592),
    "constants": (1044508110, 3720333438),
    "seqs": (2055087828, 3582300281),
}
# What the entries that do more than add up results return for 0.
EMPTY = {"again": "3591988044", "joined": "31", "constants": "2306705216", "seqs": "3726205157"}
HOST = ctypes.CFUNCTYPE(ctypes.c_int32, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint32, ctypes.c_uint64,
                        ctypes.c_uint64, ctypes.POINTER(ctypes.c_uint64))


class Program:
    """A library of wtime-aot, called more than once, with each chunk of a spark on some thread."""

    def __init__(self, path, threads):
        self.library = ctypes.CDLL(str(path))
        self.library.wtime_aot_new.restype = ctypes.c_void_p
        self.threads = ThreadPoolExecutor(threads)
        self.chunks = 0
        self.parts = []
        self.dispatch = HOST(self.run_chunks)
        self.instance = ctypes.c_void_p(self.library.wtime_aot_new(
            None, self.dispatch, ctypes.c_uint64(0), ctypes.byref(ctypes.c_uint8())))
        assert self.instance.value

    def run_chunks(self, _context, call, _import, _token, packet, result):
        memory, size = ctypes.POINTER(ctypes.c_uint32)(), ctypes.c_size_t()
        self.library.wtime_aot_active_mem_data(ctypes.c_void_p(call), ctypes.byref(memory), ctypes.byref(size))
        packet &= 0xffffffff
        worker, total, chunks = memory[packet // 4:packet // 4 + 3]
        self.chunks += chunks
        if chunks > 1:
            # par_slots through par_memory_bytes in direct/runtime.goose.
            self.parts.append((chunks, *memory[784 // 4:800 // 4]))

        def run(chunk):
            args = (ctypes.c_uint64 * 4)(chunk, chunk * total // chunks, (chunk + 1) * total // chunks, packet)
            return self.library.wtime_aot_call_pure_worker(ctypes.c_void_p(call), ctypes.c_uint32(worker), args,
                                                           ctypes.byref(ctypes.c_uint64()), ctypes.byref(ctypes.c_uint8()))

        failed = any(list(self.threads.map(run, range(chunks))))
        result[0] = 0
        return int(failed)

    def call(self, name, value):
        """The result, or None after a trap."""
        result, trap = ctypes.c_uint64(), ctypes.c_uint8()
        failed = self.library.wtime_aot_call_export(self.instance, name.encode(), ctypes.c_size_t(len(name)),
                                                    ctypes.c_uint64(value), ctypes.byref(result), ctypes.byref(trap))
        self.library.wtime_aot_call_finish_invocation(self.instance, ctypes.byref(ctypes.c_int32()), ctypes.byref(trap))
        return None if failed else result.value & 0xffffffff

    def close(self):
        self.threads.shutdown()
        self.library.wtime_aot_drop(self.instance)


class ParallelWorkers(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.work = Path(directory.name)

    def build(self, *flags):
        wasm = self.work / ("workers" + "".join(flags) + ".wasm")
        cli("build", FIXTURE, wasm, "--no-cache", *flags)
        return wasm

    def test_in_place(self):
        wasm = self.build()
        for name, results in RESULTS.items():
            with self.subTest(name=name):
                self.assertEqual(tuple(int(cli("run", wasm, name, n)) for n in ("6", "40")), results)
                self.assertEqual(cli("run", wasm, name, "0"), EMPTY.get(name, "0"))

    def test_packaged_host(self):
        wasm = self.build()
        for threads in ("1", "4"):
            for name in ("records", "joined"):
                with self.subTest(name=name, threads=threads):
                    run = subprocess.run([ROOT / "build/squid", "run", "--aot", wasm, name, "40"], capture_output=True,
                                         text=True, timeout=60, env={**os.environ, "SQUID_THREADS": threads})
                    self.assertEqual((run.returncode, run.stdout.strip()), (0, str(RESULTS[name][1])), run.stderr)

    @unittest.skipUnless(platform.system() == "Linux" and platform.machine() == "x86_64", "loads native x64 code")
    def test_threads(self):
        # From 512 MB on, the owner table is one flat array.
        for flags in ((), ("--heap-mb", "1024")):
            wasm = self.build(*flags)
            library = wasm.with_suffix(".so")
            subprocess.run([ROOT / "build/wtime-aot", wasm, "-o", library, "--cdylib", "--backend", "x64", "--guard-pages"],
                           check=True, timeout=120)
            program = Program(library, 4)
            self.addCleanup(program.close)
            for turn in range(2):
                for name, results in RESULTS.items():
                    with self.subTest(name=name, turn=turn, flags=flags):
                        before = program.chunks
                        self.assertEqual((program.call(name, 6), program.call(name, 40)), results)
                        self.assertGreaterEqual(program.chunks - before, 8)
                # The caller retains arrays between the twenty sparks. Each
                # worker should usually land on the same pages anyway.
                program.parts.clear()
                self.assertEqual(program.call("again", 40), RESULTS["again"][1])
                self.assertEqual(len(program.parts), 20)
                self.assertLess(len(set(program.parts)), 4)
                for chunks, slots, block, first, size in program.parts:
                    self.assertEqual((slots | block) % 4096, 0)
                    self.assertGreaterEqual(block, 4096)
                    self.assertGreaterEqual(size, 16 << 20)
                    self.assertEqual(first + chunks * size, 0xffff0000)
                # A worker that fails ends the call. The next call has all the memory again.
                self.assertIsNone(program.call("bad", 40))
                self.assertEqual(program.call("bad", 4), 4)
                self.assertIsNone(program.call("bad", 40))


if __name__ == "__main__":
    unittest.main()
