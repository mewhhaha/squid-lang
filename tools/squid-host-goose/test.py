"""Cross-check the Goose execution boundary using the built Squid CLI."""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "tools/squid-cli/target/release/squid"
ENV = dict(os.environ, SQUID_HOME=str(ROOT),
           SQUIDC_BIN=str(ROOT / "compiler-goose/build/squidc-goose"))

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
    proc = subprocess.run([CLI, *args], env=env, cwd=ROOT, timeout=30,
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
        for args in [("top",), ("wide", "18446744073709551615"), ("number", "-1.25"),
                     ("view", "[4,5]"), ("packet", "[1,2,3]"), ("packet", "[]"),
                     ("trace", "7"), ("panic",)]:
            with self.subTest(export=args):
                code = 3 if args[0] == "panic" else 0
                expected = cli("run", wasm, *args, code=code)
                self.assertEqual(cli("run", "--goose", wasm, *args, code=code), expected)
        self.assertEqual(cli("run", "--goose", self.source, "trace", "7"), ("7\n", "λ 🦑\n"))

    def test_large_arrays(self):
        # Cross a Wasm page in both the read-only memory and the result pipe.
        data = "[" + "1," * 20000 + "9]"
        self.assertEqual(cli("run", "--goose", self.source, "view", data), ("9\n", ""))
        self.assertEqual(cli("run", "--goose", self.source, "packet", data),
                         cli("run", self.source, "packet", data))

    def test_reports(self):
        def report(*flags):
            stdout, _ = cli("test", *flags, self.source, "--jobs", "2", "--json", code=1)
            result = json.loads(stdout)
            del result["elapsedMs"]
            return result
        expected = report()
        self.assertEqual(expected["testsPassed"], 1)
        self.assertIn("answer", expected["failures"][0])
        self.assertEqual(report("--goose"), expected)

    def test_interruption(self):
        self.source.write_text("""io test_a_loop (): Unit =>
  @trace "started"
  for ever:
    continue
  return ()
io test_finished (): Unit => ()
""")
        for flag, limit, reason in [("--fuel", "10000", "fuel"), ("--deadline", "0.15", "Timeout")]:
            stdout, stderr = cli("test", "--goose", self.source, "--jobs", "1",
                                 "--json", flag, limit, code=1)
            self.assertIn("started", stderr)
            result = json.loads(stdout)
            self.assertEqual((result["testsPassed"], result["testsFailed"]), (1, 1))
            self.assertIn(reason, result["failures"][0])

    def test_missing_host_does_not_change_engine(self):
        env = dict(ENV, SQUID_GOOSE_HOST=str(self.source.with_suffix(".missing")))
        for command in ["run", "test"]:
            _, err = cli(command, "--goose", self.source, code=2, env=env)
            self.assertIn("SQUID_GOOSE_HOST", err)


if __name__ == "__main__":
    unittest.main()
