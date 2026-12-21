"""Check the Goose execution boundary using the built Squid CLI."""

import json
import os
import struct
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CLI = Path(os.environ.get("SQUID_BIN", ROOT / "build/squid")).resolve()
HOST = Path(os.environ.get("SQUID_GOOSE_HOST", ROOT / "build/squid-host-goose")).resolve()
ENV = dict(os.environ, SQUID_HOME=str(ROOT),
           SQUIDC_BIN=os.environ.get("SQUIDC_BIN", str(ROOT / "compiler-goose/build/squidc-goose")))

SOURCE = '''import * as test from "std/test"
io const top: U32 = 0xffffffff
io wide (n: U64): U64 => n
io number (n: F64): F64 => n
io view (xs: &[U32]): U32 => xs.at (xs.length - 1)
io packet (xs: #[U32]): #[U32] => @array.generate xs.length (func i => xs.at i + 1)
io trace (n: U32): U32 =>
  @trace "λ 🦑"
  return n
io panic (): U32 => @panic "bad call"

@[test.suite]
test "failed assertion":
  use test.eq "answer" 42 41

test expect_trap "expected panic" => @panic "expected"
'''


def cli(*args, code=0, env=ENV):
    proc = subprocess.run([CLI, *args], env=env, cwd=ROOT, timeout=120,
                          text=True, capture_output=True)
    if proc.returncode != code:
        raise AssertionError((args, proc.returncode, proc.stdout, proc.stderr))
    return proc.stdout, proc.stderr


class GooseHost(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.source = Path(tmp.name) / "host.sq"
        self.source.write_text(SOURCE)

    def test_run(self):
        wasm = self.source.with_suffix(".wasm")
        cli("build", self.source, wasm)
        for args, result in [
            (("top",), "4294967295"), (("wide", "18446744073709551615"), "18446744073709551615"),
            (("number", "-1.25"), "-1.25"), (("view", "[4,5]"), "5"),
            (("packet", "[1,2,3]"), "#[2, 3, 4]"), (("packet", "[]"), "#[]"),
        ]:
            with self.subTest(export=args):
                self.assertEqual(cli("run", wasm, *args), (result + "\n", ""))
        self.assertIn("bad call", cli("run", wasm, "panic", code=3)[1])
        self.assertEqual(cli("run", self.source, "trace", "7"), ("7\n", "λ 🦑\n"))

    def test_large_arrays(self):
        # Cross a Wasm page in both the read-only memory and the result pipe.
        data = "[" + "1," * 20000 + "9]"
        self.assertEqual(cli("run", self.source, "view", data), ("9\n", ""))
        self.assertEqual(cli("run", self.source, "packet", data),
                         ("#[" + "2, " * 20000 + "10]\n", ""))

    def test_bulk_memory(self):
        wasm = self.source.with_suffix(".wasm")
        cli("build", ROOT / "benchmarks/runtime-boundaries/bulk.sq", wasm)
        for size in (3, 65535, 65536, 65537, 4194304):
            with self.subTest(size=size):
                self.assertEqual(cli("run", wasm, "duplicate", str(size)), (f"{2 * size}\n", ""))
        self.assertEqual(cli("run", wasm, "sum", "500000"), ("445698416\n", ""))

    def test_reports(self):
        stdout, _ = cli("test", self.source, "--jobs", "2", "--json", code=1)
        result = json.loads(stdout)
        self.assertEqual((result["testsPassed"], result["testsFailed"]), (1, 1))
        self.assertIn("answer", result["failures"][0])

    def test_validation_does_not_run_start(self):
        wasm = self.source.with_suffix(".wasm")
        wasm.write_bytes(subprocess.check_output(["wat2wasm", "-", "-o", "-"],
                         input=b"(module (func $bad unreachable) (start $bad))"))
        self.assertIn("valid", cli("validate", wasm)[0])
        wasm.write_bytes(wasm.read_bytes()[:-1])
        self.assertIn("validation", cli("validate", wasm, code=2)[1])

    def test_generator_rejects_imports_before_instantiation(self):
        wat = b'(module (import "squid:debug" "trace" (func (param i32 i32))))'
        wasm = subprocess.check_output(["wat2wasm", "-", "-o", "-"], input=wat)
        request = struct.pack("<IIQ", len(wasm), 1, 50_000_000) + wasm
        request += struct.pack("<II", 8, 0) + b"generate"
        proc = subprocess.run([HOST, "generator", "all-phase3-core"], input=request,
                              capture_output=True, timeout=5)
        self.assertEqual(proc.returncode, 1)
        self.assertEqual(proc.stdout[12:], b"Stage 0 generators require import-free Wasm")

    def test_run_uses_the_host_without_flags(self):
        wasm = self.source.with_suffix(".wasm")
        cli("build", self.source, wasm)
        wrapper = self.source.with_suffix(".sh")
        wrapper.write_text('#!/bin/sh\necho "$1 $2" >&2\nexec "$HOST" "$@"\n')
        wrapper.chmod(0o755)
        env = dict(ENV, SQUID_GOOSE_HOST=str(wrapper), HOST=str(HOST))
        self.assertEqual(cli("run", wasm, "wide", "7", env=env),
                         ("7\n", "squid-v2 all-phase3-core\n"))
        self.assertIn("unknown wtime profile", cli("run", wasm, "--profile", "unknown", code=2)[1])

    def test_reuse_across_traps_and_modules(self):
        wrapper = self.source.with_suffix(".sh")
        wrapper.write_text('#!/bin/sh\necho "$1" >> "$STARTS"\nexec "$HOST" "$@"\n')
        wrapper.chmod(0o755)
        starts = self.source.with_suffix(".log")
        env = dict(ENV, SQUID_GOOSE_HOST=str(wrapper), STARTS=str(starts), HOST=str(HOST))
        self.source.write_text("""test "first" => ()
test expect_trap "expected" => @panic "stop"
test "last" => ()
""")
        second = self.source.with_name("second.sq")
        second.write_text("io test_other (): Unit => ()\n")
        stdout, _ = cli("test", self.source, second, "--jobs", "1",
                        "--deadline", "3", "--json", env=env)
        self.assertEqual(json.loads(stdout)["testsPassed"], 4)
        self.assertEqual(starts.read_text().splitlines().count("squid-v2"), 2)

    def check_module(self, wat, args, fuel=0):
        wasm = subprocess.check_output(["wat2wasm", "--enable-all", "-", "-o", "-"], input=wat)
        abi = b"\x09squid:abi\x08\x01\x05check\x01\x01\x00"
        wasm += bytes([0, len(abi)]) + abi
        request = struct.pack("<IIQ", len(wasm), int(fuel > 0), fuel) + wasm
        for arg in args:
            request += struct.pack("<II5sQ", 5, 8, b"check", arg)
        return subprocess.check_output([HOST, "squid-v2", "all-phase3-core"],
                                       input=request, timeout=5)

    def test_float_field_transfers_in_stack_dispatch(self):
        # Keep the function outside the register window. Include an unaligned
        # pair, a page boundary, mixed integer fields and a conversion trap.
        wat = b"""(module
          (memory (export "squid:memory") 2)
          (func (export "check") (param $ptr i32) (result i32)
            (local $a f32) (local $b f32) (local $n i32)
            (local """ + b"i32 " * 513 + b""")
            f32.const 2.5 local.set $a
            f32.const 3.5 local.set $b
            i32.const 8 local.set $n
            local.get $ptr local.get $a f32.store
            local.get $ptr local.get $b f32.store offset=4
            local.get $ptr local.get $n i32.store offset=8
            local.get $ptr f32.load local.set $b
            local.get $ptr f32.load offset=4 local.set $a
            local.get $ptr i32.load offset=8 local.set $n
            local.get $ptr i32.const 42 i32.eq
            if f64.const nan i32.trunc_f64_s return end
            local.get $a local.get $b f32.sub f32.const 0 f32.gt
            if (result i32)
              local.get $a local.get $b f32.add i32.trunc_f32_s local.get $n i32.add
            else i32.const 0 end))"""
        for fuel in (0, 10000):
            self.assertEqual(self.check_module(wat, (1, 65534, 131060), fuel),
                             struct.pack("<IQQ", 0, 8, 14) * 3)
            for ptr in (42, 131065):
                trap = self.check_module(wat, (ptr,), fuel)
                self.assertEqual(struct.unpack_from("<I", trap)[0], 3)

    def test_loop_guards(self):
        # The branch in the guard skips the rest of the block. The second
        # conditional takes both arms and carries the total across iterations.
        wat = b"""(module
          (memory (export "squid:memory") 1)
          (func (export "check") (param i32) (result i32) (local $sum i32) (local $vector v128)
            v128.const i32x4 1 2 3 4 local.set $vector
            block $exit
              loop $again
                block
                  local.get 0 i32.eqz if br $exit end
                end
                local.get 0 i32.const 1 i32.and
                if local.get $sum local.get 0 i32.add local.set $sum
                else local.get $sum i32.const 1 i32.add local.set $sum end
                local.get 0 i32.const 1 i32.sub local.set 0
                br $again
              end
            end
            local.get $sum local.get $vector i32x4.extract_lane 3 i32.add))"""
        for fuel in (0, 5000):
            output = self.check_module(wat, (0, 1, 100), fuel)
            self.assertEqual(output, b"".join(struct.pack("<IQQ", 0, 8, n) for n in (4, 5, 2554)))
        with self.assertRaises(subprocess.CalledProcessError) as failure:
            self.check_module(wat, (100,), 100)
        self.assertIn(b"fuel", failure.exception.output.lower())

    def test_vector_loop(self):
        # Preserve the old vector across a tee, swap halves, then round-trip
        # an unaligned vector across a page boundary. Read it after loop exit.
        wat = b"""(module
          (memory (export "squid:memory") 2)
          (func (export "check") (param i32) (result i32) (local $v v128)
            v128.const i32x4 1 2 3 4 local.set $v
            block $exit
              loop $again
                local.get 0 i32.eqz br_if $exit
                i32.const 65528
                local.get $v
                v128.const i32x4 5 7 11 13 local.tee $v
                i32x4.add
                local.get $v
                i8x16.shuffle 8 9 10 11 12 13 14 15 0 1 2 3 4 5 6 7
                v128.store offset=3
                i32.const 65528 v128.load offset=3
                local.get $v local.get 0 i32.const 2 i32.ne select local.set $v
                local.get 0 i32.const 1 i32.sub local.set 0
                br $again
              end
            end
            local.get $v i32x4.extract_lane 0
            local.get $v i32x4.extract_lane 3 i32.const 1000 i32.mul i32.add))"""
        expected = []
        for n in range(10):
            a, b, c, d = 1, 2, 3, 4
            for i in range(n, 0, -1):
                if i == 2:
                    a, b, c, d = 5, 7, 11, 13
                else:
                    a, b, c, d = c + 11, d + 13, a + 5, b + 7
            expected.append(struct.pack("<IQQ", 0, 8, a + 1000 * d))
        for fuel in (0, 5000):
            self.assertEqual(self.check_module(wat, range(10), fuel), b"".join(expected))

    def test_vector_memory_limits(self):
        for kind, memory in (("i32", "1"), ("i64", "i64 1")):
            wat = f"""(module
              (memory (export "squid:memory") {memory})
              (func (export "check") (param i32) (result i32)
                loop $again
                  {kind}.const 65520 v128.const i32x4 1 2 3 4 v128.store
                  {kind}.const 65520 v128.load offset=1 drop
                  local.get 0 br_if $again
                end
                i32.const 0))""".encode()
            result = self.check_module(wat, [0])
            self.assertEqual(struct.unpack_from("<I", result)[0], 3)
            self.assertIn(b"out of bounds", result)

    def test_scan_loop(self):
        wasm = self.source.with_suffix(".wasm")
        cli("build", ROOT / "benchmarks/runtime-boundaries/loops.sq", wasm)
        for n in (0, 1, 2, 65537):
            self.assertEqual(cli("run", wasm, "scan", str(n)), (f"{max(n-1, 0)}\n", ""))

    def test_signed_remainder_with_variable_divisor(self):
        # Wasm keeps the dividend's sign. Exercise a register divisor as
        # well as the metered interpreter, which uses a separate loop.
        for width, extend, wrap in (("i32", "", ""), ("i64", "i64.extend_i32_s", "i32.wrap_i64")):
            wat = f"""(module
              (memory (export "squid:memory") 1)
              (func $rem (param {width} {width}) (result {width})
                local.get 0 local.get 1 {width}.rem_s)
              (func (export "check") (param i32) (result i32)
                local.get 0 {extend} {width}.const 4 call $rem {wrap}))"""
            values = [n & 0xffffffff for n in (-7, -1, 7, 0, -8)]
            expected = b"".join(struct.pack("<IQQ", 0, 8, n & 0xffffffff)
                                for n in (-3, -1, 3, 0, 0))
            for fuel in (0, 5000):
                self.assertEqual(self.check_module(wat.encode(), values, fuel), expected)

    def test_register_memory_grow_and_fill(self):
        # Cross the 1 MiB flat-to-sparse threshold inside a register-compiled
        # function, verify prior bytes survive, fill new pages, and catch OOB.
        wat = b"""(module
          (memory (export "squid:memory") 1 24)
          (func (export "check") (param i32) (result i32) (local $prev i32)
            i32.const 16 i32.const 0x12345678 i32.store
            local.get 0 memory.grow local.set $prev
            local.get $prev i32.const -1 i32.eq
            if i32.const 9999 return end
            i32.const 1114112 i32.const 7 i32.const 32 memory.fill
            i32.const 16 i32.load
            i32.const 1114112 i32.load8_u i32.add
            memory.size i32.add))"""
        for fuel in (0, 5000):
            # Growing by 17 pages reaches 18 pages (> 1 MiB); byte 1114112 is page 17.
            out = self.check_module(wat, (17,), fuel)
            self.assertEqual(out, struct.pack("<IQQ", 0, 8, 0x12345678 + 7 + 18))
            # Growing past max returns -1 without trapping.
            out_fail = self.check_module(wat, (30,), fuel)
            self.assertEqual(out_fail, struct.pack("<IQQ", 0, 8, 9999))
        # Out-of-bounds memory.fill traps cleanly.
        trap = self.check_module(wat, (1,), 0)
        self.assertEqual(struct.unpack_from("<I", trap)[0], 3)
        self.assertIn(b"out of bounds", trap)

    def test_scalar_loop_with_calls_and_traps(self):
        # A function with a vector local compiles its scalar loop with direct
        # calls to a guest helper; traps inside the callee still report cleanly.
        wat = b"""(module
          (memory (export "squid:memory") 1)
          (func $step (param i32 i32) (result i32)
            local.get 1 i32.const 13 i32.eq if unreachable end
            local.get 0 local.get 1 i32.const 2 i32.shl i32.add i32.load
            local.get 1 i32.add)
          (func (export "check") (param i32) (result i32)
            (local $v v128) (local $i i32) (local $sum i32)
            v128.const i32x4 10 20 30 40 local.set $v
            i32.const 0 local.get $v v128.store
            block $exit
              loop $again
                local.get $i local.get 0 i32.ge_u br_if $exit
                i32.const 0 local.get $i i32.const 3 i32.and call $step
                local.get $sum i32.add local.set $sum
                local.get $i i32.const 1 i32.add local.set $i
                br $again
              end
            end
            local.get 0 i32.const 99 i32.eq
            if i32.const 0 i32.const 13 call $step drop end
            local.get $sum local.get $v i32x4.extract_lane 2 i32.add))"""
        expected = sum((10, 20, 30, 40)[i & 3] + (i & 3) for i in range(8)) + 30
        for fuel in (0, 5000):
            self.assertEqual(self.check_module(wat, (8,), fuel), struct.pack("<IQQ", 0, 8, expected))
        trap = self.check_module(wat, (99,), 0)
        self.assertEqual(struct.unpack_from("<I", trap)[0], 3)
        self.assertIn(b"unreachable", trap)

    def test_vector_survives_deep_scalar_calls(self):
        wat = b"""(module
          (memory (export "squid:memory") 1)
          (func $descend (param i32) (result i32)
            local.get 0 i32.eqz if i32.const 0 return end
            local.get 0 i32.const 1 i32.sub call $descend i32.const 1 i32.add)
          (func (export "check") (param i32) (result i32)
            (local $v v128) (local $i i32)
            v128.const i32x4 1 2 3 999 local.set $v
            block $exit
              loop $again
                local.get $i i32.const 4 i32.ge_u br_if $exit
                local.get 0 call $descend drop
                local.get $i i32.const 1 i32.add local.set $i
                br $again
              end
            end
            local.get $v i32x4.extract_lane 3))"""
        for fuel in (0, 50000):
            self.assertEqual(self.check_module(wat, (160,), fuel), struct.pack("<IQQ", 0, 8, 999))

    def test_word_shuffle_and_sparse_stride_vectors(self):
        # Exercise word-aligned shuffles, i64x2 extmul/extend/shr_u, and sparse
        # vectors separated by 16 pages (1 MiB) so direct-mapped slots collide
        # without XOR folding.
        wat = b"""(module
          (memory (export "squid:memory") 34)
          (func (export "check") (param i32) (result i32)
            (local $a v128) (local $b v128) (local $acc v128) (local $i i32)
            v128.const i32x4 1 2 3 4 local.set $a
            v128.const i32x4 10 20 30 40 local.set $b
            i32.const 65536 local.get $a v128.store
            i32.const 1114112 local.get $b v128.store
            block $exit
              loop $again
                local.get $i local.get 0 i32.ge_u br_if $exit
                i32.const 65536 v128.load
                i32.const 1114112 v128.load
                i32x4.mul
                local.tee $a
                local.get $b
                i8x16.shuffle 0 1 2 3 16 17 18 19 20 21 22 23 24 25 26 27
                local.get $a
                local.get $a
                i8x16.shuffle 12 13 14 15 12 13 14 15 12 13 14 15 12 13 14 15
                i32x4.add
                local.get $acc i32x4.add local.set $acc
                local.get $i i32.const 1 i32.add local.set $i
                br $again
              end
            end
            local.get $acc i32x4.extract_lane 0
            local.get $acc i32x4.extract_lane 1 i32.add
            local.get $acc i32x4.extract_lane 2 i32.add
            local.get $acc i32x4.extract_lane 3 i32.add))"""
        # a*b = [10, 40, 90, 160]; shuf1 = [10, 10, 20, 30]; shuf2 = [160, 160, 160, 160]
        # sum per iteration = (170 + 170 + 180 + 190) = 710
        for fuel in (0, 5000):
            self.assertEqual(self.check_module(wat, (0, 5), fuel),
                             struct.pack("<IQQIQQ", 0, 8, 0, 0, 8, 5 * 710))

    def test_store_isolation(self):
        # A guest with no reset helper makes residual memory and globals
        # visible even after an invocation that traps.
        wat = b"""(module
          (memory (export "squid:memory") 1)
          (global $n (mut i32) (i32.const 0))
          (func (export "check") (param i32) (result i32)
            global.get $n i32.const 0 i32.load i32.add
            i32.const 1 global.set $n
            i32.const 0 i32.const 2 i32.store
            local.get 0 if unreachable end))"""
        output = self.check_module(wat, (0, 1, 0))
        for expected in (0, 3, 0):
            status, length = struct.unpack_from("<IQ", output)
            self.assertEqual(status, expected)
            if status == 0:
                self.assertEqual(output[12:12 + length], bytes(8))
            output = output[12 + length:]
        self.assertFalse(output)

    def test_interruption(self):
        self.source.write_text("""io test_a_loop (): Unit =>
  @trace "started"
  for ever:
    continue
  return ()
io test_finished (): Unit => ()
""")
        for flag, limit, reason in [("--fuel", "10000", "fuel"), ("--deadline", "0.15", "Timeout")]:
            stdout, stderr = cli("test", self.source, "--jobs", "1",
                                 "--json", flag, limit, code=1)
            self.assertIn("started", stderr)
            result = json.loads(stdout)
            self.assertEqual((result["testsPassed"], result["testsFailed"]), (1, 1))
            self.assertIn(reason, result["failures"][0])

    def test_missing_host_does_not_change_engine(self):
        env = dict(ENV, SQUID_GOOSE_HOST=str(self.source.with_suffix(".missing")))
        wasm = self.source.with_suffix(".wasm")
        cli("build", self.source, wasm)
        for command, path in [("run", wasm), ("test", self.source), ("validate", wasm)]:
            _, err = cli(command, path, code=2, env=env)
            self.assertIn("SQUID_GOOSE_HOST", err)

    def test_register_float_and_conversions(self):
        # Exercise f32/f64 arithmetic, NaN fused branches, saturating/trapping
        # truncations, indexed f32 loads, and grouped consecutive f32 stores.
        wat = b"""(module
          (memory (export "squid:memory") 2)
          (func (export "check") (param $mode i32) (result i32)
            (local $a f32) (local $b f32) (local $c f64) (local $sum i32)
            local.get $mode i32.const 1 i32.eq
            if f32.const nan i32.trunc_f32_s return end
            local.get $mode i32.const 2 i32.eq
            if f64.const 1e30 i32.trunc_f64_s return end
            f32.const 9.0 f32.sqrt local.set $a
            f32.const -2.5 f32.abs local.set $b
            i32.const 65532 local.get $a f32.store
            i32.const 65532 local.get $b f32.store offset=4
            i32.const 65532 local.get $a local.get $b f32.add f32.store offset=8
            i32.const 65532 i32.const 2 i32.const 2 i32.shl i32.add f32.load
            f32.const 5.5 f32.eq
            if
              local.get $sum i32.const 100 i32.add local.set $sum
            end
            ;; NaN ordered comparisons must be false; ne must be true.
            f32.const nan f32.const 1.0 f32.lt
            if local.get $sum i32.const 1000 i32.add local.set $sum end
            f32.const nan f32.const 1.0 f32.ne
            if local.get $sum i32.const 20 i32.add local.set $sum end
            f64.const 3.75 f64.const 1.25 f64.sub f64.const 2.0 f64.mul local.set $c
            local.get $c f64.const 5.0 f64.eq
            if local.get $sum i32.const 3 i32.add local.set $sum end
            f32.const 1e30 i32.trunc_sat_f32_s i32.const 2147483647 i32.eq
            if local.get $sum i32.const 4 i32.add local.set $sum end
            f64.const -5.0 i64.trunc_sat_f64_u i64.eqz
            if local.get $sum i32.const 5 i32.add local.set $sum end
            local.get $sum))"""
        for fuel in (0, 5000):
            self.assertEqual(self.check_module(wat, (0,), fuel),
                             struct.pack("<IQQ", 0, 8, 132))
            for mode in (1, 2):
                trap = self.check_module(wat, (mode,), fuel)
                self.assertEqual(struct.unpack_from("<I", trap)[0], 3)

    def test_register_large_frames_many_args_and_live_in_zeroing(self):
        # Exercise >256 locals (inside the 4096-register window), 14-arg calls,
        # non-empty operand stacks across control blocks, and live-in zeroing
        # for both <=16 and >16 uninitialized locals read across branches/loops.
        extra_locals = b" ".join(b"i32" for _ in range(520))
        many_zero_reads = b"".join(
            f"local.get {i} i32.add ".encode() for i in range(1, 22)
        )
        wat = (
            b"""(module
          (func $sum14 (param i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32) (result i32)
            (local """ + extra_locals + b""")
            (local $u i32) (local $i i32)
            local.get 0 i32.const 1 i32.and
            if
              local.get $u i32.const 7 i32.add local.set $u
            else
              local.get $u i32.const 3 i32.add local.set $u
            end
            ;; Non-empty operand stack carried across block/if/loop.
            i32.const 100
            block (result i32)
              local.get 0 local.get 1 i32.add
              local.get 2 i32.add local.get 3 i32.add
              local.get 4 i32.add local.get 5 i32.add
              local.get 6 i32.add local.get 7 i32.add
              local.get 8 i32.add local.get 9 i32.add
              local.get 10 i32.add local.get 11 i32.add
              local.get 12 i32.add local.get 13 i32.add
            end
            i32.add local.get $u i32.add)
          (func $many_live_in (param $flag i32) (result i32)
            (local """ + b"i32 " * 24 + b""")
            local.get $flag
            if
              i32.const 1 local.set 1
              i32.const 2 local.set 20
            end
            i32.const 0 """ + many_zero_reads + b""")
          (func (export "check") (param $n i32) (result i32)
            local.get $n i32.const 2 i32.const 3 i32.const 4 i32.const 5
            i32.const 6 i32.const 7 i32.const 8 i32.const 9 i32.const 10
            i32.const 11 i32.const 12 i32.const 13 i32.const 14
            call $sum14
            local.get $n call $many_live_in
            i32.add))"""
        )
        # sum(2..14) = 104.
        # n=0: sum14=100+104+3=207, many_live_in=0 => 207
        # n=1: sum14=100+105+7=212, many_live_in=3 => 215
        for fuel in (0, 20000):
            self.assertEqual(
                self.check_module(wat, (0, 1, 0), fuel),
                struct.pack("<IQQIQQIQQ", 0, 8, 207, 0, 8, 215, 0, 8, 207),
            )

    def test_register_full_v128_calls_and_slow_resume(self):
        # Full-function v128 bodies with nested v128 calls (protecting caller
        # +VHI high halves), f32x4/bitselect/replace_lane, and FOP_CALL_SLOW
        # resuming a register caller after invoking a ref.null callee.
        wat = b"""(module
          (func $slow_callee (param $x i32) (result i32)
            (local $r externref)
            ref.null extern local.set $r
            local.get $r ref.is_null
            if (result i32) local.get $x i32.const 11 i32.add else i32.const 0 end)
          (func $vec_child (param $x i32) (result i32)
            (local $vc v128)
            v128.const f32x4 1.0 2.0 3.0 4.0
            v128.const f32x4 10.0 20.0 30.0 40.0
            f32x4.add
            local.get $x f32.convert_i32_s f32x4.replace_lane 2
            local.set $vc
            local.get $vc f32x4.extract_lane 2 i32.trunc_f32_s
            local.get $vc f32x4.extract_lane 3 i32.trunc_f32_s i32.add)
          (func (export "check") (param $n i32) (result i32)
            (local $v v128) (local $m v128) (local $res i32)
            v128.const i32x4 100 200 300 400
            local.get $n i32x4.replace_lane 3
            local.set $v
            v128.const i32x4 0 -1 0 -1 local.set $m
            local.get $n call $vec_child local.set $res
            local.get $res call $slow_callee local.set $res
            local.get $v
            v128.const i32x4 1 2 3 4
            local.get $m
            v128.bitselect
            local.set $v
            local.get $res
            local.get $v i32x4.extract_lane 0 i32.add
            local.get $v i32x4.extract_lane 3 i32.add))"""
        # n=5: vec_child -> 5 + 44 = 49; slow_callee -> 60;
        # v after bitselect with m=[0,-1,0,-1]: lane0=1, lane1=200, lane2=3, lane3=5
        # total = 60 + 1 + 5 = 66
        for fuel in (0, 20000):
            self.assertEqual(self.check_module(wat, (5, 7), fuel),
                             struct.pack("<IQQIQQ", 0, 8, 66, 0, 8, 70))

    def test_register_memory_grow_past_16mib_and_rollback(self):
        # Cross the 16 MiB (256 pages) flat-to-sparse threshold, test u16 loads
        # and stores, memory.copy/fill, zero pages, and rollback on trap.
        wat = b"""(module
          (memory (export "squid:memory") 1 300)
          (func (export "check") (param $trap_after i32) (result i32)
            (local $sum i32)
            i32.const 10 i32.const 0xBEEF i32.store16
            i32.const 260 memory.grow drop
            i32.const 16777216 i32.const 0x42 i32.const 16 memory.fill
            i32.const 16777232 i32.const 16777216 i32.const 16 memory.copy
            i32.const 10 i32.load16_u
            i32.const 16777232 i32.load8_u i32.add
            i32.const 16842752 i32.load i32.add
            local.set $sum
            local.get $trap_after if unreachable end
            local.get $sum))"""
        expected_val = 0xBEEF + 0x42
        for fuel in (0, 20000):
            out = self.check_module(wat, (1, 0), fuel)
            status0, len0 = struct.unpack_from("<IQ", out, 0)
            self.assertEqual(status0, 3)
            rest = out[12 + len0:]
            self.assertEqual(rest, struct.pack("<IQQ", 0, 8, expected_val))


    def test_register_v128_param_and_result_slow_call(self):
        # Register caller passing v128 arguments (including non-zero upper lanes
        # and NaN) to an uncompiled callee with v128 parameters and v128 result.
        wat = b"""(module
          (func $vworker (param $a v128) (param $b v128) (param $bias i32) (result v128 i32)
            local.get $a local.get $b i32x4.add
            local.get $a i32x4.extract_lane 2
            local.get $b i32x4.extract_lane 3 i32.add
            local.get $bias i32.add)
          (func (export "check") (param $n i32) (result i32)
            (local $v v128) (local $s i32)
            v128.const i32x4 10 20 300 400
            v128.const i32x4 1 2 3 40
            local.get $n i32x4.replace_lane 3
            local.get $n
            call $vworker
            local.set $s
            local.set $v
            local.get $s
            local.get $v i32x4.extract_lane 2 i32.add
            local.get $v i32x4.extract_lane 3 i32.add))"""
        # n=5: a=[10,20,300,400], b=[1,2,3,5], sum=[11,22,303,405]
        # s = 300 + 5 + 5 = 310; total = 310 + 303 + 405 = 1018
        for fuel in (0, 20000):
            self.assertEqual(self.check_module(wat, (5, 9), fuel),
                             struct.pack("<IQQIQQ", 0, 8, 1018, 0, 8, 1030))


if __name__ == "__main__":
    unittest.main()
