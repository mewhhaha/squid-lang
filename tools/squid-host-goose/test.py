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


if __name__ == "__main__":
    unittest.main()
