"""Run parallel sparks whose workers make arrays, on the packaged host and on threads that this file starts."""

from concurrent.futures import ThreadPoolExecutor
import ctypes
import os
from pathlib import Path
import platform
import re
import subprocess
import tempfile
import unittest

from support import COMPILER, HERE, ROOT, ProjectClient, cli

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

    def _compile_with_report(self, source, name, *extra):
        src = self.work / f"{name}.sq"
        wasm = self.work / f"{name}.wasm"
        src.write_text(source)
        proc = subprocess.run(
            [COMPILER, "build-project", str(src), str(wasm),
             "--std-root", str(ROOT / "std"), "--prelude", str(ROOT / "std/prelude.sq"),
             "--report-alloc", *extra],
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn('"success":true', proc.stdout, proc.stdout + proc.stderr)
        reports = re.findall(r"par-row-fusion: unit=\d+ offset=(\d+) mode=(\S+) reason=(\S+)", proc.stderr)
        return src, wasm, [(int(off), mode, reason) for off, mode, reason in reports]

    def _compile_with_dps_report(self, source, name, *extra):
        src = self.work / f"{name}.sq"
        wasm = self.work / f"{name}.wasm"
        src.write_text(source)
        proc = subprocess.run(
            [COMPILER, "build-project", str(src), str(wasm),
             "--std-root", str(ROOT / "std"), "--prelude", str(ROOT / "std/prelude.sq"),
             "--report-alloc", *extra],
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn('"success":true', proc.stdout, proc.stdout + proc.stderr)
        reports = re.findall(r"par-dps: unit=\d+ offset=(\d+) mode=(\S+) reason=(\S+)", proc.stderr)
        return src, wasm, [(int(off), mode, reason) for off, mode, reason in reports]

    def test_par_row_fusion_modes_and_oracles(self):
        source = """
func table (g: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0u32..(50u32 + g * 997u32 % 3000u32):
    out := self.push (i * g + 1u32)
  return out

func total (xs: #[U32]): U32 =>
  let sum = 0u32
  for x in xs:
    sum := self * 31u32 + x
  return sum

io grid (n: U32): U32 =>
  let all = @par_spark #[table (y * 10u32 + x) | y <- 0u32..n, x <- 0u32..7u32]
  let sum = 0u32
  for one in all:
    sum := self * 7u32 + total one
  return sum

func filtered_row (i: U32) -> (m: U32): #[U32] =>
  return #[(i * 17u32 + j * 31u32) + (i + j) | j <- 0u32..m, (i + j) % 2u32 == 0u32]

func weighted_hash (xs: #[U32]) -> (mult: U32): U32 =>
  let h = 2166136261u32
  for x in xs:
    h := (self + x * mult) * 16777619u32
  return h

io workload2 (n: U32): U32 =>
  let mult = n % 8u32 + 3u32
  let all = @par_spark #[filtered_row i 120u32 | i <- 0u32..n]
  let acc = 0u32
  for one in all:
    acc := self * 131u32 + weighted_hash one mult
  return acc

io inline_consumer (n: U32): U32 =>
  let all = @par_spark #[table (i + 3u32) | i <- 0u32..n]
  let acc = 0u32
  for one in all:
    let h = 17u32
    for x in one:
      h := self * 31u32 + x
    acc := self * 7u32 + h
  return acc
"""
        src, wasm, reports = self._compile_with_report(source, "fusion_stage2")
        self.assertEqual([mode for _, mode, _ in reports],
                         ["fused-generator", "fused-generator", "fused-generator"], reports)
        # Stage 2 drops parallel-storage runtime machinery when no other spark needs it.
        self.assertLess(wasm.stat().st_size, 6500)

        # Verify byte-identical output across 1 vs 2 frontend workers.
        _, wasm_w2, _ = self._compile_with_report(source, "fusion_stage2_w2", "--frontend-workers", "2")
        self.assertEqual(wasm.read_bytes(), wasm_w2.read_bytes())

        # Independent wrapping-U32 Python reference oracles.
        u32 = lambda v: v & 0xffffffff

        def ref_table_hash(g, init=0):
            s = init
            for i in range(50 + (g * 997) % 3000):
                s = u32(s * 31 + u32(i * g + 1))
            return s

        def ref_grid(n):
            acc = 0
            for y in range(n):
                for x in range(7):
                    acc = u32(acc * 7 + ref_table_hash(y * 10 + x))
            return acc

        def ref_workload2(n):
            mult = (n % 8) + 3
            acc = 0
            for i in range(n):
                h = 2166136261
                for j in range(120):
                    if (i + j) % 2 == 0:
                        v = u32(u32(i * 17 + j * 31) + u32(i + j))
                        h = u32(u32(h + u32(v * mult)) * 16777619)
                acc = u32(acc * 131 + h)
            return acc

        def ref_inline(n):
            acc = 0
            for i in range(n):
                acc = u32(acc * 7 + ref_table_hash(i + 3, init=17))
            return acc

        # Build sequential `--no-parallel-dispatch` variant via serve-project.
        client = ProjectClient(
            executable=COMPILER, entry=src, std_root=ROOT / "std",
            prelude=ROOT / "std/prelude.sq", parallel_dispatch=False,
        )
        self.addCleanup(client.close)
        seq_build = client.build()
        self.assertTrue(seq_build.success, seq_build.diagnostics)
        seq_wasm = self.work / "fusion_stage2_seq.wasm"
        seq_wasm.write_bytes(seq_build.wasm)

        cases = [
            ("grid", 0, ref_grid(0)),
            ("grid", 1, ref_grid(1)),
            ("grid", 12, ref_grid(12)),
            ("workload2", 0, ref_workload2(0)),
            ("workload2", 1, ref_workload2(1)),
            ("workload2", 25, ref_workload2(25)),
            ("inline_consumer", 0, ref_inline(0)),
            ("inline_consumer", 9, ref_inline(9)),
        ]
        # Compare in-place (`par_run`) and `--no-parallel-dispatch`.
        for entry, arg, expected in cases:
            with self.subTest(mode="in-place", entry=entry, arg=arg):
                self.assertEqual(int(cli("run", wasm, entry, str(arg))), expected)
            with self.subTest(mode="no-parallel-dispatch", entry=entry, arg=arg):
                self.assertEqual(int(cli("run", seq_wasm, entry, str(arg))), expected)

        # Compare actual multi-threaded native x64 dispatch (1T & 4T).
        if platform.system() == "Linux" and platform.machine() == "x86_64":
            lib = wasm.with_suffix(".so")
            subprocess.run([ROOT / "build/wtime-aot", wasm, "-o", lib, "--cdylib", "--backend", "x64", "--guard-pages"],
                           check=True, timeout=120)
            for threads in (1, 4):
                prog = Program(lib, threads)
                self.addCleanup(prog.close)
                for entry, arg, expected in cases:
                    with self.subTest(mode=f"x64-{threads}T", entry=entry, arg=arg):
                        before = prog.chunks
                        self.assertEqual(prog.call(entry, arg), expected)
                        if arg >= 2:
                            self.assertGreater(prog.chunks, before)

        # Check Stage 1 (`worker-consumer`) on the main fixture (`records`) and Stage 2 on `grid`.
        proc = subprocess.run(
            [COMPILER, "build-project", str(FIXTURE), str(self.work / "fix_report.wasm"),
             "--std-root", str(ROOT / "std"), "--prelude", str(ROOT / "std/prelude.sq"),
             "--report-alloc"],
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        modes = re.findall(r"par-row-fusion:.*mode=(\S+)", proc.stderr)
        self.assertIn("fused-generator", modes, proc.stderr)
        self.assertIn("worker-consumer", modes, proc.stderr)

    def test_par_row_fusion_declines_and_traps(self):
        source = """
@[invariant(v < 10u32)]
type Bounded is data = $Bounded { v: U32 }

func make_row (g: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0u32..(g + 3u32):
    out := self.push (i + g)
  return out

func total (xs: #[U32]): U32 =>
  let sum = 0u32
  for x in xs:
    sum := self * 31u32 + x
  return sum

func apply_cb (f: #[U32] -> U32) -> (xs: #[U32]): U32 => return f xs

io decline_callback (n: U32): U32 =>
  let all = @par_spark #[make_row i | i <- 0u32..n]
  let acc = 0u32
  for one in all:
    acc := self + apply_cb total one
  return acc

io decline_break (n: U32): U32 =>
  let all = @par_spark #[make_row i | i <- 0u32..n]
  let acc = 0u32
  for one in all:
    if one.length > 5u32:
      break
    acc := self + total one
  return acc

io decline_early_return (n: U32): U32 =>
  let all = @par_spark #[make_row i | i <- 0u32..n]
  let acc = 0u32
  for one in all:
    if one.length > 5u32:
      return acc + 999u32
    acc := self + total one
  return acc

io decline_observable_rows (n: U32): U32 =>
  let all = @par_spark #[make_row i | i <- 0u32..n]
  let count = all.length
  let acc = count
  for one in all:
    acc := self + total one
  return acc

io decline_trapping_consumer (n: U32): U32 =>
  let all = @par_spark #[make_row i | i <- 0u32..n]
  let acc = 0u32
  for one in all:
    let h = 0u32
    for x in one:
      h := self + 100u32 / x
    acc := self + h
  return acc

func bounded_len (xs: #[U32]): U32 =>
  let b = $Bounded { v: xs.length }
  return b.v

io decline_invariant_consumer (n: U32): U32 =>
  let all = @par_spark #[make_row i | i <- 0u32..n]
  let acc = 0u32
  for one in all:
    acc := self + bounded_len one
  return acc

io decline_intervening_alloc (n: U32): U32 =>
  let all = @par_spark #[make_row i | i <- 0u32..n]
  let extra = make_row n
  let acc = total extra
  for one in all:
    acc := self + total one
  return acc

io decline_may_fork (n: U32): U32 =>
  let buf = make_row 2u32
  let all = @par_spark #[make_row i | i <- 0u32..n]
  let acc = 0u32
  for one in all:
    acc := self + total one
  let probe = fork buf:
    buf := self.push 99u32
    return total buf
  return acc + total buf + probe - probe
"""
        _, wasm, reports = self._compile_with_report(source, "fusion_declines")
        self.assertEqual(len(reports), 8, reports)
        for off, mode, reason in reports:
            self.assertEqual(mode, "declined", (off, mode, reason))

        # Verify exact runtime semantics for every declined case.
        self.assertEqual(int(cli("run", wasm, "decline_callback", "4")),
                         sum(self._ref_make_row_total(i) for i in range(4)) & 0xffffffff)
        self.assertEqual(int(cli("run", wasm, "decline_break", "6")),
                         sum(self._ref_make_row_total(i) for i in range(3)) & 0xffffffff)
        self.assertEqual(int(cli("run", wasm, "decline_early_return", "6")),
                         (sum(self._ref_make_row_total(i) for i in range(3)) + 999) & 0xffffffff)
        self.assertEqual(int(cli("run", wasm, "decline_observable_rows", "4")),
                         (4 + sum(self._ref_make_row_total(i) for i in range(4))) & 0xffffffff)
        # n = 1 produces row [0, 1, 2] so 100 / 0 must trap.
        cli("run", wasm, "decline_trapping_consumer", "1", status=3)
        # n = 5 has lengths 3..7 (< 10, ok); n = 8 has length 10 (invariant trap!).
        self.assertEqual(int(cli("run", wasm, "decline_invariant_consumer", "5")), 3 + 4 + 5 + 6 + 7)
        cli("run", wasm, "decline_invariant_consumer", "8", status=3)
        self.assertEqual(int(cli("run", wasm, "decline_intervening_alloc", "3")),
                         (self._ref_make_row_total(3) + sum(self._ref_make_row_total(i) for i in range(3))) & 0xffffffff)
        self.assertEqual(int(cli("run", wasm, "decline_may_fork", "3")),
                         (sum(self._ref_make_row_total(i) for i in range(3)) + self._ref_make_row_total(2)) & 0xffffffff)

        # Stage 2 resource-limit equivalence & with_capacity trap preservation.
        trap_source = """
func cap_row (cap: U32): #[U32] =>
  let out: #[U32] = Array.with_capacity cap
  for i in 0u32..0u32:
    out := self.push i
  return out

func huge_row (len: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0u32..len:
    out := self.push i
  return out

func total (xs: #[U32]): U32 =>
  let sum = 0u32
  for x in xs:
    sum := self * 31u32 + x
  return sum

io stage2_cap_trap (cap: U32): U32 =>
  let all = @par_spark #[cap_row cap | _ <- 0u32..2u32]
  let acc = 0u32
  for one in all:
    acc := self + total one
  return acc

io stage2_len_trap (len: U32): U32 =>
  let all = @par_spark #[huge_row len | _ <- 0u32..2u32]
  let acc = 0u32
  for one in all:
    acc := self + total one
  return acc
"""
        _, trap_wasm, trap_reports = self._compile_with_report(trap_source, "fusion_stage2_traps")
        self.assertEqual([m for _, m, _ in trap_reports], ["fused-generator", "fused-generator"], trap_reports)
        self.assertEqual(int(cli("run", trap_wasm, "stage2_cap_trap", "16")), 0)
        cli("run", trap_wasm, "stage2_cap_trap", "1073741824", status=3)
        self.assertEqual(int(cli("run", trap_wasm, "stage2_len_trap", "4")), 2 * ((1 * 31 + 2) * 31 + 3))
        cli("run", trap_wasm, "stage2_len_trap", "1073741824", status=3)

        # Audit regressions:
        # 1) Producer loop bounds referencing `out.length` must not fail compilation (falls back to Stage 1).
        # 2) >16 consumer captures must keep `par_storage` enabled so parallel dispatch still runs.
        audit_source = """
func bound_refs_seed (n: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in out.length..(n + out.length):
    out := self.push (i * 3u32 + 1u32)
  return out

func make_row (g: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0u32..(g + 3u32):
    out := self.push (i + g)
  return out

func total (xs: #[U32]): U32 =>
  let sum = 0u32
  for x in xs:
    sum := self * 31u32 + x
  return sum

io seed_bound_fallback (n: U32): U32 =>
  let all = @par_spark #[bound_refs_seed (i + 2u32) | i <- 0u32..n]
  let acc = 0u32
  for one in all:
    acc := self * 7u32 + total one
  return acc

io many_caps_declined (n: U32): U32 =>
  let c0 = n + 1u32
  let c1 = n + 2u32
  let c2 = n + 3u32
  let c3 = n + 4u32
  let c4 = n + 5u32
  let c5 = n + 6u32
  let c6 = n + 7u32
  let c7 = n + 8u32
  let c8 = n + 9u32
  let c9 = n + 10u32
  let c10 = n + 11u32
  let c11 = n + 12u32
  let c12 = n + 13u32
  let c13 = n + 14u32
  let c14 = n + 15u32
  let c15 = n + 16u32
  let c16 = n + 17u32
  let all = @par_spark #[make_row i | i <- 0u32..n]
  let acc = 0u32
  for one in all:
    let h = 0u32
    for x in one:
      h := self + x + c0 + c1 + c2 + c3 + c4 + c5 + c6 + c7 + c8 + c9 + c10 + c11 + c12 + c13 + c14 + c15 + c16
    acc := self + h
  return acc
"""
        _, audit_wasm, audit_reports = self._compile_with_report(audit_source, "fusion_audit_regressions")
        self.assertEqual([m for _, m, _ in audit_reports], ["worker-consumer", "declined"], audit_reports)
        expected_seed = 0
        for i in range(4):
            s = 0
            for j in range(i + 2):
                s = (s * 31 + j * 3 + 1) & 0xffffffff
            expected_seed = (expected_seed * 7 + s) & 0xffffffff
        self.assertEqual(int(cli("run", audit_wasm, "seed_bound_fallback", "4")), expected_seed)
        c_sum = sum(4 + k for k in range(1, 18))
        expected_caps = sum(sum(j + i + c_sum for j in range(i + 3)) for i in range(4)) & 0xffffffff
        self.assertEqual(int(cli("run", audit_wasm, "many_caps_declined", "4")), expected_caps)
        if platform.system() == "Linux" and platform.machine() == "x86_64":
            # Also verify `many_caps_declined` alone preserves `par_storage` and dispatches chunks in parallel.
            solo_clean = """
func make_row (g: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0u32..(g + 3u32):
    out := self.push (i + g)
  return out
""" + "io many_caps_declined" + audit_source.split("io many_caps_declined")[1]
            _, solo_wasm, solo_reports = self._compile_with_report(solo_clean, "fusion_17caps_solo")
            self.assertEqual([m for _, m, _ in solo_reports], ["declined"], solo_reports)
            solo_lib = solo_wasm.with_suffix(".so")
            subprocess.run([ROOT / "build/wtime-aot", solo_wasm, "-o", solo_lib, "--cdylib", "--backend", "x64", "--guard-pages"],
                           check=True, timeout=120)
            prog = Program(solo_lib, 4)
            self.addCleanup(prog.close)
            before = prog.chunks
            self.assertEqual(prog.call("many_caps_declined", 4), expected_caps)
            self.assertGreater(prog.chunks, before)

    def test_par_dps_fixed_rows(self):
        source = """
func fixed_table (g: U32) -> (w: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0u32..w:
    out := self.push (i * g + 1u32)
  return out

func total (xs: #[U32]): U32 =>
  let sum = 0u32
  for x in xs:
    sum := self * 31u32 + x
  return sum

io grid_keep (n: U32): U32 =>
  let all = @par_spark #[fixed_table (y * 10u32 + x) 128u32 | y <- 0u32..n, x <- 0u32..7u32]
  let acc = all.length
  for one in all:
    acc := self * 7u32 + total one
  for one in all:
    acc := self * 3u32 + (one.get 0 |> Maybe.unwrap_or 0u32)
  return acc

io inline_and_empty (n: U32): U32 =>
  let w = if n == 1u32 then 0u32 else 32u32
  let all = @par_spark #[#[i * g + 5u32 | i <- 0u32..w] | g <- 0u32..n]
  let acc = all.length
  for one in all:
    acc := self * 11u32 + total one
  return acc

io collection_source (n: U32): U32 =>
  let seeds = #[i * 3u32 + 1u32 | i <- 0u32..n]
  let sv = &seeds[..]
  let all = @par_spark #[fixed_table s 24u32 | s <- sv]
  let acc = all.length
  for one in all:
    acc := self * 5u32 + total one
  return acc

io retain_and_mutate (n: U32): U32 =>
  let old: #[#[U32]] = #[]
  let acc = 0u32
  for turn in 0u32..12u32:
    let all = @par_spark #[fixed_table (g + turn) 40u32 | g <- 0u32..n]
    let len_all = all.length
    if len_all > 1u32:
      let (rest, last_row) = all.pop
      last_row := self.push (999u32 + turn)
      if turn % 4u32 == 0u32:
        let (rest2, kept_row) = rest.pop
        old := self.push kept_row
        all := rest2
      else:
        all := rest
      acc := self * 13u32 + total last_row
    for one in all:
      acc := self * 7u32 + total one
  for kept in old:
    acc := self * 17u32 + total kept
  return acc

func first_row_small (n: U32): #[U32] =>
  let scratch = #[i | i <- 0u32..4096u32]
  let all = @par_spark #[fixed_table (g + 2u32) 16u32 | g <- 0u32..n]
  let _ = scratch.length + all.length
  if all.length == 0u32:
    return #[]
  let (_, popped) = all.pop
  return popped

io check_return_row (n: U32): U32 =>
  let r_small = first_row_small n
  let r_many = first_row_small (n + 24u32)
  return total r_small * 19u32 + total r_many

func bad_fixed (g: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0u32..64u32:
    out := self.push (100u32 / (g - 5u32) + i)
  return out

io dps_mid_trap (n: U32): U32 =>
  let all = @par_spark #[bad_fixed g | g <- 0u32..n]
  let acc = all.length
  for one in all:
    acc := self * 7u32 + total one
  return acc
"""
        src, wasm, reports = self._compile_with_dps_report(source, "dps_fixed_rows")
        self.assertEqual([m for _, m, _ in reports], ["direct-slab"] * 6, reports)
        # All 6 sparks are DPS fixed-width => zero 4 GiB parallel-storage machinery (`runtime.par_begin` absent).
        self.assertNotIn(b"runtime.par_begin", wasm.read_bytes())

        # Byte-identical Wasm across 1 vs 2 frontend workers.
        _, wasm_w2, _ = self._compile_with_dps_report(source, "dps_fixed_rows_w2", "--frontend-workers", "2")
        self.assertEqual(wasm.read_bytes(), wasm_w2.read_bytes())

        u32 = lambda v: v & 0xffffffff

        def ref_total(xs):
            s = 0
            for x in xs:
                s = u32(s * 31 + x)
            return s

        def ref_fixed(g, w):
            return [u32(i * g + 1) for i in range(w)]

        def ref_grid_keep(n):
            rows = [ref_fixed(y * 10 + x, 128) for y in range(n) for x in range(7)]
            acc = len(rows)
            for r in rows:
                acc = u32(acc * 7 + ref_total(r))
            for r in rows:
                acc = u32(acc * 3 + (r[0] if r else 0))
            return acc

        def ref_inline_empty(n):
            w = 0 if n == 1 else 32
            rows = [[u32(i * g + 5) for i in range(w)] for g in range(n)]
            acc = len(rows)
            for r in rows:
                acc = u32(acc * 11 + ref_total(r))
            return acc

        def ref_coll(n):
            rows = [ref_fixed(u32(i * 3 + 1), 24) for i in range(n)]
            acc = len(rows)
            for r in rows:
                acc = u32(acc * 5 + ref_total(r))
            return acc

        def ref_retain(n):
            old = []
            acc = 0
            for turn in range(12):
                rows = [ref_fixed(g + turn, 40) for g in range(n)]
                if len(rows) > 1:
                    last_row = rows.pop() + [u32(999 + turn)]
                    if turn % 4 == 0:
                        old.append(rows.pop())
                    acc = u32(acc * 13 + ref_total(last_row))
                for r in rows:
                    acc = u32(acc * 7 + ref_total(r))
            for k in old:
                acc = u32(acc * 17 + ref_total(k))
            return acc

        def ref_return_row(n):
            r_small = ref_fixed(n - 1 + 2, 16) if n > 0 else []
            r_many = ref_fixed(n + 24 - 1 + 2, 16)
            return u32(ref_total(r_small) * 19 + ref_total(r_many))

        def ref_bad_ok(n):
            rows = [[u32((100 // u32(g - 5)) + i) for i in range(64)] for g in range(n)]
            acc = len(rows)
            for r in rows:
                acc = u32(acc * 7 + ref_total(r))
            return acc

        client = ProjectClient(
            executable=COMPILER, entry=src, std_root=ROOT / "std",
            prelude=ROOT / "std/prelude.sq", parallel_dispatch=False,
        )
        self.addCleanup(client.close)
        seq_build = client.build()
        self.assertTrue(seq_build.success, seq_build.diagnostics)
        seq_wasm = self.work / "dps_fixed_rows_seq.wasm"
        seq_wasm.write_bytes(seq_build.wasm)

        cases = [
            ("grid_keep", 0, ref_grid_keep(0)),
            ("grid_keep", 1, ref_grid_keep(1)),
            ("grid_keep", 10, ref_grid_keep(10)),
            ("inline_and_empty", 0, ref_inline_empty(0)),
            ("inline_and_empty", 1, ref_inline_empty(1)),
            ("inline_and_empty", 8, ref_inline_empty(8)),
            ("collection_source", 0, ref_coll(0)),
            ("collection_source", 9, ref_coll(9)),
            ("retain_and_mutate", 6, ref_retain(6)),
            ("check_return_row", 0, ref_return_row(0)),
            ("check_return_row", 4, ref_return_row(4)),
            ("dps_mid_trap", 5, ref_bad_ok(5)),
        ]
        for entry, arg, expected in cases:
            with self.subTest(mode="in-place", entry=entry, arg=arg):
                self.assertEqual(int(cli("run", wasm, entry, str(arg))), expected)
            with self.subTest(mode="no-parallel-dispatch", entry=entry, arg=arg):
                self.assertEqual(int(cli("run", seq_wasm, entry, str(arg))), expected)
        cli("run", wasm, "dps_mid_trap", "10", status=3)
        cli("run", seq_wasm, "dps_mid_trap", "10", status=3)

        if platform.system() == "Linux" and platform.machine() == "x86_64":
            lib = wasm.with_suffix(".so")
            subprocess.run([ROOT / "build/wtime-aot", wasm, "-o", lib, "--cdylib", "--backend", "x64", "--guard-pages"],
                           check=True, timeout=120)
            for threads in (1, 4):
                prog = Program(lib, threads)
                self.addCleanup(prog.close)
                for entry, arg, expected in cases:
                    with self.subTest(mode=f"x64-{threads}T", entry=entry, arg=arg):
                        before = prog.chunks
                        self.assertEqual(prog.call(entry, arg), expected)
                        if arg >= 2:
                            self.assertGreater(prog.chunks, before)
                # Mid-chunk trap publishes nothing, and retry succeeds cleanly.
                self.assertIsNone(prog.call("dps_mid_trap", 40))
                self.assertEqual(prog.call("dps_mid_trap", 5), ref_bad_ok(5))
                self.assertIsNone(prog.call("dps_mid_trap", 40))
                self.assertEqual(prog.call("grid_keep", 10), ref_grid_keep(10))

        # Overflow, capacity-trap, and decline checks.
        guard_source = """
func dyn_width (g: U32) -> (w: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0u32..w:
    out := self.push (i + g)
  return out

func cap_zero (cap: U32): #[U32] =>
  let out: #[U32] = Array.with_capacity cap
  for i in 0u32..0u32:
    out := self.push i
  return out

io dps_width_overflow (w: U32): U32 =>
  let all = @par_spark #[dyn_width g w | g <- 0u32..2u32]
  return all.length

io dps_slab_overflow (n: U32): U32 =>
  let all = @par_spark #[dyn_width g 1000u32 | g <- 0u32..n]
  return all.length

io dps_cap_trap (cap: U32): U32 =>
  let all = @par_spark #[cap_zero cap | _ <- 0u32..2u32]
  return all.length
"""
        _, guard_wasm, guard_reports = self._compile_with_dps_report(guard_source, "dps_guards")
        self.assertEqual([m for _, m, _ in guard_reports], ["direct-slab", "direct-slab", "direct-slab"], guard_reports)
        self.assertEqual(int(cli("run", guard_wasm, "dps_width_overflow", "4")), 2)
        cli("run", guard_wasm, "dps_width_overflow", "1073741824", status=3)
        cli("run", guard_wasm, "dps_slab_overflow", "500000", status=3)
        self.assertEqual(int(cli("run", guard_wasm, "dps_cap_trap", "16")), 2)
        cli("run", guard_wasm, "dps_cap_trap", "1073741824", status=3)

        decline_source = """
func var_row (g: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0u32..(g + 3u32):
    out := self.push (i + g)
  return out

func filt_row (g: U32): #[U32] =>
  return #[i + g | i <- 0u32..16u32, (i + g) % 2u32 == 0u32]

io decline_var (n: U32): U32 =>
  let all = @par_spark #[var_row g | g <- 0u32..n]
  return all.length

io decline_filt (n: U32): U32 =>
  let all = @par_spark #[filt_row g | g <- 0u32..n]
  return all.length
"""
        _, dec_wasm, dec_reports = self._compile_with_dps_report(decline_source, "dps_declines")
        self.assertEqual(
            [(m, r) for _, m, r in dec_reports],
            [("declined", "varying-row-width"), ("declined", "filtered-row")],
            dec_reports,
        )
        self.assertEqual(int(cli("run", dec_wasm, "decline_var", "4")), 4)
        self.assertEqual(int(cli("run", dec_wasm, "decline_filt", "4")), 4)

        # Stage-1 fused fixed-width spark (2-loop consumer) must NOT lose `par_storage`!
        stage1_fixed_src = """
func fixed_row (g: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0u32..16u32:
    out := self.push (i + g)
  return out

func two_pass (xs: #[U32]): U32 =>
  let a = 0u32
  for x in xs:
    a := self + x
  for x in xs:
    a := self * 3u32 + x
  return a

io stage1_on_fixed (n: U32): U32 =>
  let all = @par_spark #[fixed_row g | g <- 0u32..n]
  let acc = 0u32
  for one in all:
    acc := self * 7u32 + two_pass one
  return acc
"""
        _, s1_wasm, s1_reports = self._compile_with_report(stage1_fixed_src, "dps_stage1_fixed")
        self.assertEqual([m for _, m, _ in s1_reports], ["worker-consumer"], s1_reports)
        if platform.system() == "Linux" and platform.machine() == "x86_64":
            s1_lib = s1_wasm.with_suffix(".so")
            subprocess.run([ROOT / "build/wtime-aot", s1_wasm, "-o", s1_lib, "--cdylib", "--backend", "x64", "--guard-pages"],
                           check=True, timeout=120)
            prog = Program(s1_lib, 4)
            self.addCleanup(prog.close)
            before = prog.chunks
            exp = 0
            for g in range(6):
                xs = [i + g for i in range(16)]
                a = sum(xs) & 0xffffffff
                for x in xs:
                    a = (a * 3 + x) & 0xffffffff
                exp = (exp * 7 + a) & 0xffffffff
            self.assertEqual(prog.call("stage1_on_fixed", 6), exp)
            self.assertGreater(prog.chunks, before)

        # Audit regressions:
        # 1) Blocker #1: Rule 6 canonical quiet NaN (`0x7fc00000` / `0x7ff8000000000000`) must hold
        #    for DPS F32/F64 rows even when `F32.from_bits` disables `.to_bits` re-canonicalization.
        # 2) Major #2: Stage-1 fused fixed-width spark followed by another `@par_spark` in the same
        #    block must retain `runtime.par_begin` and dispatch chunks in parallel.
        # 3) Non-scalar invariant args (`Cfg` record), non-U32 scalar element types (U8/U64), and
        #    forced heap-spill `compact_small_array` on `row_0` at `slab_base + 16`.
        nan_and_types_src = """
type Cfg is data = $Cfg { width: U32, bias: U32 }

func keep_from_bits (b: U32): F32 => return F32.from_bits b
func keep_from_bits64 (b: U64): F64 => return F64.from_bits b

func mk_f32 (g: U32): #[F32] =>
  let out: #[F32] = #[]
  for i in 0u32..4u32:
    let x = if i == 1u32 then (0.0f32 / 0.0f32) else (i.to_f32 + g.to_f32)
    out := self.push x
  return out

func mk_f64 (g: U32): #[F64] =>
  let out: #[F64] = #[]
  for i in 0u32..4u32:
    let x = if i == 1u32 then (0.0f64 / 0.0f64) else (i.to_f64 + g.to_f64)
    out := self.push x
  return out

func mk_u8_cfg (cfg: Cfg) -> (g: U32): #[U8] =>
  let out: #[U8] = #[]
  for i in 0u32..cfg.width:
    out := self.push ((i + g + cfg.bias) % 251u32).to_u8
  return out

func mk_u64 (g: U32): #[U64] =>
  let out: #[U64] = #[]
  for i in 0u32..8u32:
    out := self.push (i.to_u64 * 1000000007u64 + g.to_u64)
  return out

io dps_f32_nan (n: U32): U32 =>
  let _ = keep_from_bits 0x3f800000u32
  let all = @par_spark #[mk_f32 g | g <- 0u32..n]
  return ((all.get 0u32 |> Maybe.unwrap_or #[]).get 1u32 |> Maybe.unwrap_or 0.0f32).to_bits

io dps_f64_nan_hi (n: U32): U32 =>
  let _ = keep_from_bits64 0x3ff0000000000000u64
  let all = @par_spark #[mk_f64 g | g <- 0u32..n]
  let bits = ((all.get 0u32 |> Maybe.unwrap_or #[]).get 1u32 |> Maybe.unwrap_or 0.0f64).to_bits
  return (bits / 4294967296u64).to_u32

io dps_cfg_u8_u64 (n: U32): U32 =>
  let cfg = $Cfg { width: 17u32, bias: 5u32 }
  let bytes_all = @par_spark #[mk_u8_cfg cfg g | g <- 0u32..n]
  let u64_all = @par_spark #[mk_u64 g | g <- 0u32..n]
  let acc = bytes_all.length + u64_all.length
  for r in bytes_all:
    for b in r:
      acc := self * 31u32 + b.to_u32
  for r in u64_all:
    for v in r:
      acc := self * 17u32 + v.to_u32
  return acc

func spill_row0 (n: U32): #[U32] =>
  let filler = #[i | i <- 0u32..262130u32]
  let all = @par_spark #[#[i * (g + 1u32) + 777u32 | i <- 0u32..8u32] | g <- 0u32..n]
  let _ = filler.length + all.length
  let rev_idx = all.length
  let out: #[U32] = #[]
  if rev_idx > 0u32:
    let (r1, _) = all.pop
    let (_, row0) = r1.pop
    return row0
  return out

io dps_heap_spill_compact (n: U32): U32 =>
  let r0 = spill_row0 n
  let s = 0u32
  for x in r0:
    s := self * 31u32 + x
  return s
"""
        nan_src, nan_wasm, nan_reports = self._compile_with_dps_report(nan_and_types_src, "dps_audit_nan_types", "--stack-mb", "1")
        self.assertEqual([m for _, m, _ in nan_reports], ["direct-slab"] * 5, nan_reports)
        self.assertEqual(int(cli("run", nan_wasm, "dps_f32_nan", "4")), 0x7fc00000)
        self.assertEqual(int(cli("run", nan_wasm, "dps_f64_nan_hi", "4")), 0x7ff80000)
        if platform.system() == "Linux" and platform.machine() == "x86_64":
            nan_lib = nan_wasm.with_suffix(".so")
            subprocess.run([ROOT / "build/wtime-aot", nan_wasm, "-o", nan_lib, "--cdylib", "--backend", "x64", "--guard-pages"],
                           check=True, timeout=120)
            nprog = Program(nan_lib, 4)
            self.addCleanup(nprog.close)
            self.assertEqual(nprog.call("dps_f32_nan", 4), 0x7fc00000)
            self.assertEqual(nprog.call("dps_f64_nan_hi", 4), 0x7ff80000)
        # Check --no-parallel-dispatch NaN canonicalization as well.
        nan_client = ProjectClient(
            executable=COMPILER, entry=nan_src, std_root=ROOT / "std",
            prelude=ROOT / "std/prelude.sq", parallel_dispatch=False,
        )
        self.addCleanup(nan_client.close)
        nan_seq = nan_client.build()
        self.assertTrue(nan_seq.success, nan_seq.diagnostics)
        nan_seq_wasm = self.work / "dps_audit_nan_seq.wasm"
        nan_seq_wasm.write_bytes(nan_seq.wasm)
        self.assertEqual(int(cli("run", nan_seq_wasm, "dps_f32_nan", "4")), 0x7fc00000)
        self.assertEqual(int(cli("run", nan_seq_wasm, "dps_f64_nan_hi", "4")), 0x7ff80000)

        exp_cfg = (4 + 4) & 0xffffffff
        for g in range(4):
            for i in range(17):
                exp_cfg = (exp_cfg * 31 + ((i + g + 5) % 251)) & 0xffffffff
        for g in range(4):
            for i in range(8):
                exp_cfg = (exp_cfg * 17 + ((i * 1000000007 + g) & 0xffffffff)) & 0xffffffff
        self.assertEqual(int(cli("run", nan_wasm, "dps_cfg_u8_u64", "4")), exp_cfg)
        exp_spill = 0
        for i in range(8):
            exp_spill = (exp_spill * 31 + (i * 1 + 777)) & 0xffffffff
        self.assertEqual(int(cli("run", nan_wasm, "dps_heap_spill_compact", "2")), exp_spill)

        # Major #2 regression: Stage-1 fixed-width spark followed by another @par_spark in same block.
        stage1_follow_src = """
func fixed_row (g: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0u32..16u32:
    out := self.push (i + g)
  return out

func two_pass (xs: #[U32]): U32 =>
  let a = 0u32
  for x in xs:
    a := self + x
  for x in xs:
    a := self * 3u32 + x
  return a

io stage1_then_spark (n: U32): U32 =>
  let all = @par_spark #[fixed_row g | g <- 0u32..n]
  let acc = 0u32
  for one in all:
    acc := self * 7u32 + two_pass one
  let bonus = @par_spark #[i * 2u32 | i <- 0u32..n]
  for b in bonus:
    acc := self + b
  return acc
"""
        _, s1f_wasm, s1f_reports = self._compile_with_report(stage1_follow_src, "dps_stage1_then_spark")
        self.assertEqual([m for _, m, _ in s1f_reports], ["worker-consumer"], s1f_reports)
        self.assertIn(b"runtime.par_begin", s1f_wasm.read_bytes())
        if platform.system() == "Linux" and platform.machine() == "x86_64":
            s1f_lib = s1f_wasm.with_suffix(".so")
            subprocess.run([ROOT / "build/wtime-aot", s1f_wasm, "-o", s1f_lib, "--cdylib", "--backend", "x64", "--guard-pages"],
                           check=True, timeout=120)
            prog = Program(s1f_lib, 4)
            self.addCleanup(prog.close)
            before = prog.chunks
            exp2 = 0
            for g in range(6):
                xs = [i + g for i in range(16)]
                a = sum(xs) & 0xffffffff
                for x in xs:
                    a = (a * 3 + x) & 0xffffffff
                exp2 = (exp2 * 7 + a) & 0xffffffff
            for i in range(6):
                exp2 = (exp2 + i * 2) & 0xffffffff
            self.assertEqual(prog.call("stage1_then_spark", 6), exp2)
            self.assertGreater(prog.chunks, before)

    @unittest.skipUnless(platform.system() == "Linux" and platform.machine() == "x86_64", "loads native x64 code")
    def test_monomorphic_effect_globals_threads(self):
        src = """
type Counter is effect = {
  bump: U32 -> U32,
  peek: Unit -> U32,
}

type DualCell is effect = {
  bump_a: U32 -> U32,
  bump_b: U32 -> U32,
}

@[noinline]
func invoke (f: Unit -> U32 ! { | e }): U32 ! { | e } =>
  return use f ()

func use_counter (depth: U32) -> (step: U32): U32 ! { Counter } =>
  if depth == 0: return use Counter.peek ()
  use a <- Counter.bump step
  use rest <- use_counter (depth - 1) step
  return a + rest

func use_dual (depth: U32) -> (step: U32): U32 ! { DualCell } =>
  if depth == 0:
    use a <- DualCell.bump_a step
    use b <- DualCell.bump_b (step * 2u32)
    return a * 100u32 + b
  return use use_dual (depth - 1) step

@[noinline]
func run_counter (init: U32) -> (body: Unit -> U32 ! { Counter }): U32 =>
  let ch: Counter = handler run:
    let total = init
    func bump d =>
      total := self + d
      return total
    func peek () => return total
    try:
      use r <- run ()
      return r + total
  return @handle ch body

@[noinline]
func run_dual (a0: U32) -> (b0: U32) -> (body: Unit -> U32 ! { DualCell }): U32 =>
  let dh: DualCell = handler run:
    let a = a0
    let b = b0
    func bump_a d =>
      a := self + d
      return a
    func bump_b d =>
      b := self + d
      return b
    try:
      return use run ()
  return @handle dh body

func work_one (seed: U32) -> (factor: U32): U32 =>
  let c_res = run_counter (seed * factor) (func () =>
    return use invoke (func () => return use use_counter 3 seed))
  let d_res = run_dual seed (seed * factor) (func () =>
    return use invoke (func () => return use use_dual 1 seed))
  return c_res + d_res

io parallel_effects (factor: U32): U32 =>
  // Keep an active outer Counter handler across the multithreaded spark and route
  // both outer and worker calls through open-row `invoke` so every thread reads
  // both promoted env (Counter) and frame (DualCell) globals.
  return run_counter (factor * 10u32) (func () =>
    use before <- invoke (func () => return use use_counter 1 factor)
    let xs = @par_spark #[work_one (i + 1u32) factor | i <- 0u32..32u32]
    use after <- invoke (func () => return use use_counter 1 factor)
    let sum = before + after
    for v in xs:
      sum := self + v
    return sum)
"""
        path = self.work / "parallel_effect_globals.sq"
        path.write_text(src)
        wasm = self.work / "parallel_effect_globals.wasm"
        cli("build", path, wasm, "--no-cache")
        wat = subprocess.check_output(["wasm2wat", str(wasm)], text=True, timeout=30)
        sync_fn, = re.findall(r"^  \(func \$runtime\.set_effect_context\b.*?(?=^  \()", wat, re.M | re.S)
        env_globals = re.findall(r"local\.get 1\s+i32\.load offset=4\s+global\.set (\d+)", sync_fn)
        frame_globals = re.findall(r"local\.get 0\s+i32\.load(?: offset=\d+)?\s+global\.set (\d+)", sync_fn)
        self.assertEqual(len(env_globals), 1, sync_fn)
        self.assertEqual(len(frame_globals), 1, sync_fn)
        counter_bodies = re.findall(r"^  \(func \$named\.use_counter#.*?(?=^  \()", wat, re.M | re.S)
        self.assertTrue(counter_bodies)
        self.assertTrue(all(f"global.get {env_globals[0]}" in b for b in counter_bodies), "\n".join(counter_bodies))
        dual_bodies = re.findall(r"^  \(func \$named\.use_dual#.*?(?=^  \()", wat, re.M | re.S)
        self.assertTrue(dual_bodies)
        self.assertTrue(
            all(f"global.get {frame_globals[0]}" in b and "i32.load offset=16" in b for b in dual_bodies),
            "\n".join(dual_bodies),
        )
        lib = wasm.with_suffix(".so")
        subprocess.run([ROOT / "build/wtime-aot", wasm, "-o", lib, "--cdylib", "--backend", "x64", "--guard-pages"],
                       check=True, timeout=120)
        prog = Program(lib, 4)
        self.addCleanup(prog.close)
        for factor in (3, 7):
            before_chunks = prog.chunks
            outer_total = factor * 10
            outer_total += factor
            before_val = outer_total + outer_total
            total_sum = before_val
            for i in range(32):
                seed = i + 1
                total = seed * factor
                r = 0
                for _ in range(3):
                    total += seed
                    r += total
                r += total
                c_res = (r + total) & 0xffffffff
                d_res = ((seed + seed) * 100 + (seed * factor + seed * 2)) & 0xffffffff
                total_sum = (total_sum + c_res + d_res) & 0xffffffff
            outer_total += factor
            after_val = outer_total + outer_total
            expected = (total_sum + after_val + outer_total) & 0xffffffff
            self.assertEqual(prog.call("parallel_effects", factor), expected)
            self.assertGreater(prog.chunks, before_chunks)

    @staticmethod
    def _ref_make_row_total(g):
        s = 0
        for i in range(g + 3):
            s = (s * 31 + i + g) & 0xffffffff
        return s


if __name__ == "__main__":
    unittest.main()
