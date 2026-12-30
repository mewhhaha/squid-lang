"""Black-box checks for the native Goose executable."""
import json
import os
import platform
import re
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path

from bench_lint import loop_project

ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "build/squid"


def cli(*args, source="", status=0, cwd=None):
    p = subprocess.run([CLI, *args], input=source, text=True, capture_output=True, timeout=30, cwd=cwd)
    if p.returncode != status:
        raise AssertionError((p.returncode, p.stdout, p.stderr))
    return p.stdout


requires_native = unittest.skipUnless(
    os.name == "posix" and Path(os.getenv("WTIME_AOT_BIN", ROOT / "build/wtime-aot")).is_file(),
    "requires POSIX and wtime-aot",
)


class Projects(unittest.TestCase):
    @requires_native
    def test_native_build_and_execution(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "native.sq"
            wasm = src.with_suffix(".wasm")
            lib = Path(tmp) / "my library.so"
            src.write_text("io answer (x: I32): I32 => return x + 40\n"
                           "io copy (x: #[U32]): #[U32] => return x\n"
                           "io size (x: &[U32]): U32 => return x.length\n")
            for opt in ("fast", "peak"):
                self.assertEqual(cli("run", "--aot", f"--opt={opt}", src, "answer", "2"), "42\n")
            cli("build", "--aot", src, "-o", lib)
            self.assertTrue(lib.stat().st_size)
            self.assertEqual(cli("run", wasm, "answer", "-4", "--aot"), "36\n")
            self.assertEqual(cli("run", "--aot", wasm, "copy", "#[42, 2]"), "#[42, 2]\n")
            self.assertEqual(cli("run", "--aot", wasm, "size", "#[42, 2]"), "2\n")
            cli("run", "--aot", "--fuel", "10", wasm, "answer", "2", status=2)
            cli("run", "--opt=peak", "--pgo-gen", "stats", src, status=2)
            cli("run", wasm, "--unknown", status=2)

    @requires_native
    def test_native_globals_and_result_format(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "values.sq"
            wasm = src.with_suffix(".wasm")
            src.write_text("""io const selected = 7
io const flag = true
io const byte = 255u8
io const signed = -41i32
io const wide = 4294967297u64
io const negative = -4294967297i64
io const small = 1.25f32
io const exact = 1.5f64
io const empty = ()
func helper (x: U32): U32 => x + 1
io let started: U32 = helper 1
io let delayed = func () => return 42
io fractional (n: U32): F32 => n.to_f32 / 6555.0
io bytes (): #[U8] => #[0u8, 10, 13, 26, 255]
""")
            cli("build", src)
            self.assertEqual(cli("run", "--aot", src, "selected"), "7\n")
            for name in ("selected", "flag", "byte", "signed", "wide", "negative", "small",
                         "exact", "empty", "started", "delayed", "fractional", "bytes"):
                args = (wasm, name, "1") if name == "fractional" else (wasm, name)
                expected = cli("run", *args)
                for opt in ("fast", "peak"):
                    with self.subTest(name=name, opt=opt):
                        self.assertEqual(cli("run", f"--opt={opt}", *args), expected)
            # A manifest cannot turn an i32 global into a float or a pointer.
            original = wasm.read_bytes()
            entry = b"\x08selected\x01"
            self.assertIn(entry, original)
            for tag in (3, 5):
                wasm.write_bytes(original.replace(entry, entry[:-1] + bytes([tag])))
                cli("run", "--aot", wasm, "selected", status=2)

    @requires_native
    def test_native_trace_and_parallel_dispatch(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "trace.sq"
            wasm = src.with_suffix(".wasm")
            src.write_text("""import * as text from "std/text"

io main (n: U32): U32 =>
  @trace "α本🦑"
  let sum = @par_reduce 0u32 (+) #[i | i <- 0u32..n]
  @trace (text.format sum)
  @trace ""
  return sum + 1
""", encoding="utf-8")
            cli("build", src)
            original = wasm.read_bytes()
            for path, opts in ((src, ["--aot"]), (wasm, ["--opt=peak"]), (wasm, [])):
                with self.subTest(path=path, opts=opts):
                    result = subprocess.run([CLI, "run", *opts, path, "main", "65"],
                                            text=True, capture_output=True, timeout=30)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout, "2081\n")
                    self.assertEqual(result.stderr, "α本🦑\n2080\n\n")
            self.assertEqual(wasm.read_bytes(), original)

    @requires_native
    @unittest.skipUnless(shutil.which("clang"), "requires clang")
    def test_native_compiler_output(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "quiet.sq"
            src.write_text("io answer (x: I32): I32 => return x + 40\n")
            clang = Path(tmp) / "clang"
            env = {**os.environ, "PATH": f"{tmp}{os.pathsep}{os.environ['PATH']}",
                   "XDG_CACHE_HOME": str(Path(tmp) / "cache")}
            for status, stdout in ((0, "42\n"), (1, "")):
                with self.subTest(status=status):
                    end = f'exec "{shutil.which("clang")}" "$@"' if status == 0 else "exit 1"
                    clang.write_text(f"#!/bin/sh\necho 'warning: odd machine' >&2\n{end}\n")
                    clang.chmod(0o755)
                    result = subprocess.run([CLI, "run", "--opt=peak", src, "answer", "2"], env=env,
                                            text=True, capture_output=True, timeout=30)
                    self.assertEqual((result.returncode, result.stdout), (status, stdout), result.stderr)
                    self.assertEqual("odd machine" in result.stderr, status != 0, result.stderr)

    @requires_native
    @unittest.skipUnless(shutil.which("wat2wasm"), "requires WABT")
    def test_native_trace_bounds(self):
        with tempfile.TemporaryDirectory() as tmp:
            wat = Path(tmp) / "trace.wat"
            wasm = wat.with_suffix(".wasm")
            # Two code points starting at the last four bytes of memory.
            # Reject the entire span before reading or printing the first.
            wat.write_text(r"""(module
  (import "squid:debug" "trace" (func $t (param i32 i32)))
  (memory (export "squid:memory") 1)
  (data (i32.const 65532) "X\00\00\00")
  (func (export "main") (param i32) (result i32)
    i32.const 65532 i32.const 2 call $t i32.const 19)
  (@custom "squid:abi" "\08\01\04main\00\01\00")
  (@custom "squid:debug" "\01")
)""")
            subprocess.run(["wat2wasm", "--enable-all", wat, "-o", wasm], check=True, timeout=30)
            result = subprocess.run([CLI, "run", "--aot", wasm], capture_output=True, timeout=30)
            self.assertEqual(result.returncode, 3, result.stderr)
            self.assertEqual(result.stdout, b"")
            self.assertNotIn(b"X", result.stderr)

    @unittest.skipUnless(shutil.which("wasm-opt"), "requires Binaryen")
    def test_guest_optimizer(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "main.sq"
            wasm = src.with_suffix(".wasm")
            src.write_text("@[cold]\nfunc triple (x: U32): U32 => x * 3\n"
                           "io main (x: &[U8]): U32 => triple x.length\n")
            cli("build", src)
            original = wasm.read_bytes()
            for opt in ["--wasm-opt", "--wasm-opt=O2", "--wasm-opt=O3", "--wasm-opt=O4",
                        "--wasm-opt=Os", "--wasm-opt=Oz", "--wasm-opt=none"]:
                with self.subTest(opt=opt):
                    result = json.loads(cli("build", src, opt, "--json"))
                    self.assertTrue(result["success"])
                    self.assertTrue(result["compiler"]["success"])
                    self.assertEqual(result["bytes"], wasm.stat().st_size)
                    if opt == "--wasm-opt=none":
                        self.assertEqual(result["wasm_opt"]["status"], "skipped")
                        self.assertEqual(wasm.read_bytes(), original)
                    else:
                        self.assertEqual(result["wasm_opt"], {"status": "applied",
                                         "before": len(original), "after": result["bytes"]})
                    self.assertEqual(cli("run", wasm, "main", "#[1,2,3]"), "9\n")
                    self.assertIn(b"squid:cold", wasm.read_bytes())
            cli("build", src, "--wasm-opt=invalid", status=2)
            self.assertEqual(wasm.read_bytes(), original)

    @unittest.skipUnless(shutil.which("wasm-opt") and shutil.which("wasm2wat"),
                         "requires Binaryen and WABT")
    def test_o4_preserves_large_single_caller_loop(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "kernel.sq"
            wasm = src.with_suffix(".wasm")
            # Enough dependent operations to exceed Binaryen’s small-body
            # budget even after local coalescing and constant folding.
            steps = "".join(f"    x := (self * {2*i+3}) ^ n\n" for i in range(100))
            src.write_text("func mix (n: U32): U32 =>\n"
                           "  let x = 1\n  for _ in 0..n:\n" + steps +
                           "  return x\n"
                           "io run (n: U32): U32 =>\n"
                           "  let y = 0\n  for i in 0..n:\n"
                           "    y := self + mix i\n  return y\n")
            cli("build", src, wasm, "--no-cache", "--wasm-opt=O4")
            wat = subprocess.check_output(["wasm2wat", "--enable-all", wasm], text=True)
            kernels = [body for body in wat.split("\n  (func ") if body.count("i32.mul") >= 90]
            self.assertEqual(len(kernels), 1)
            self.assertEqual(kernels[0].count("loop "), 1)
            self.assertEqual(cli("run", wasm, "run", "1"), "1\n")

    @unittest.skipUnless(os.name == "posix", "uses shell stubs for wasm-opt")
    def test_guest_optimizer_rejects_lost_metadata(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "main.sq"
            wasm = src.with_suffix(".wasm")
            src.write_text("io main (): U32 => 42\n")
            cli("build", src)
            original = wasm.read_bytes()
            # A structurally valid module with a renamed ABI section.
            (Path(tmp) / "lost.wasm").write_bytes(original.replace(b"squid:abi", b"other:abi"))
            optimizer = Path(tmp) / "wasm-opt"
            for stub in [None, "exit 5", "printf bad", "/bin/cat lost.wasm"]:
                if stub:
                    optimizer.write_text("#!/bin/sh\n" + stub + "\n")
                    optimizer.chmod(0o755)
                p = subprocess.run([CLI, "build", src, "--wasm-opt", "--json"], cwd=tmp,
                                   env={**os.environ, "PATH": tmp}, text=True,
                                   capture_output=True, timeout=30)
                self.assertEqual(p.returncode, 1, p)
                result = json.loads(p.stdout)
                self.assertEqual(result["wasm_opt"]["status"], "failed")
                self.assertEqual(wasm.read_bytes(), original)
            self.assertIn("metadata", result["wasm_opt"]["error"])

    def test_wasi_build(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "app.sq"
            wasm = src.with_suffix(".wasm")
            src.write_text("io solve (): Bool => true\n"
                           "io main (x: &[U8]): U32 => x.length\n"
                           "io unsupported (x: F64): F64 => x\n")
            result = json.loads(cli("build", src, "--wasi", "--wasm-opt=none", "--json"))
            self.assertEqual(result["export"], "main")
            self.assertTrue(result["compiler"]["success"])
            self.assertEqual(result["wasm_opt"]["status"], "skipped")
            self.assertEqual(result["bytes"], wasm.stat().st_size)
            data = wasm.read_bytes()
            for item in (b"wasi_snapshot_preview1", b"fd_read", b"fd_write", b"_start"):
                self.assertIn(item, data)
            self.assertNotIn(b"squid:abi", data)
            for name in ("missing", "unsupported"):
                failure = json.loads(cli("build", src, "--wasi", "--json", "--export", name, status=1))
                self.assertFalse(failure["success"])
                self.assertTrue(failure["wasi"])
                self.assertEqual(wasm.read_bytes(), data)
            for flags in [("--export", "main"), ("--wasi-buffered-stdin",),
                          ("--wasi", "--aot"), ("--wasi", "--wasm-opt=bad"),
                          ("--wasi", "--export"), ("--wasi", "--memory64")]:
                cli("build", src, *flags, status=2)
                self.assertEqual(wasm.read_bytes(), data)
            result = json.loads(cli("build", "--wasi", src, "--export", "solve", "--json"))
            self.assertEqual(result["export"], "solve")
            self.assertNotIn(b"fd_read", wasm.read_bytes())
            self.assertEqual(result["bytes"], wasm.stat().st_size)
            cli("validate", wasm)

    @unittest.skipUnless(os.name == "posix", "uses a shell stub for wasm-opt")
    def test_wasi_optimizer_preserves_command(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "app.sq"
            wasm = src.with_suffix(".wasm")
            src.write_text("io main (): U32 => 42\n")
            cli("build", src, "--wasi", "--wasm-opt=none")
            unoptimized = wasm.read_bytes()
            # Syntactically valid Wasm with neither memory nor _start.
            optimizer = Path(tmp) / "wasm-opt"
            optimizer.write_text("#!/bin/sh\nprintf '\\000asm\\001\\000\\000\\000'\n")
            optimizer.chmod(0o755)
            p = subprocess.run([CLI, "build", src, "--wasi", "--wasm-opt", "--json"],
                               env={**os.environ, "PATH": tmp}, text=True,
                               capture_output=True, check=True, timeout=30)
            self.assertEqual(json.loads(p.stdout)["wasm_opt"]["status"], "failed")
            self.assertEqual(wasm.read_bytes(), unoptimized)

    @unittest.skipUnless(shutil.which("node"), "requires Node for simulated short I/O")
    def test_wasi_execution(self):
        harness = Path(__file__).with_name("wasi_test.mjs")
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "app.sq"
            wasm = src.with_suffix(".wasm")

            def build(name, *args):
                cli("build", src, "--wasi", "--wasm-opt=none", "--export", name, *args)

            def execute(data, expected, read=137, write=31):
                result = subprocess.run(["node", harness, wasm, str(read), str(write)],
                                        input=data, capture_output=True, timeout=15)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, expected)
                return int(result.stderr)

            src.write_text("""io bytes (x: #[U8]): #[U8] => x
io echo (x: #[U32]): #[U32] => x
io chars (x: &[U32]): U32 => x.length
io size (x: &[U8]): U32 => x.length
io big (): U64 => 18446744073709551615u64
io small (): I64 => -9223372036854775808i64
io neg (): I32 => -2147483648i32
io truth (): Bool => true
io byte (): U8 => 255u8
io noop (): Unit => ()
""")
            binary = bytes(range(256)) * 600
            unicode_text = "a雪🥳è" * 14000
            build("bytes")
            execute(b"", b"")
            execute(binary, binary)
            build("echo")
            execute(b"", b"\n")
            execute(unicode_text.encode(), (unicode_text + "\n").encode())
            build("chars")
            execute(unicode_text.encode(), b"56000\n")
            build("size")
            self.assertEqual(execute(b"12345", b"5\n", read=2), 4)
            self.assertEqual(execute(binary, b"153600\n", read=len(binary)), 4)
            build("size", "--wasi-buffered-stdin")
            self.assertEqual(execute(b"12345", b"2\n", read=2), 1)
            self.assertEqual(execute(binary, b"153600\n", read=len(binary)), 3)
            for name, result in [("big", "18446744073709551615"), ("small", "-9223372036854775808"),
                                 ("neg", "-2147483648"), ("truth", "true"), ("byte", "255")]:
                build(name)
                self.assertEqual(execute(b"", (result + "\n").encode(), write=1), 0)
            build("noop")
            self.assertEqual(execute(b"", b""), 0)
            src.write_text("""io solve (next: U32 -> &[U8]): U32 =>
  let offset = 0u32
  let total = 0u32
  for ever:
    let chunk = next offset
    if chunk.length == 0:
      break
    for b in chunk:
      total := self + b.to_u32
    offset := self + chunk.length
  return total
""")
            build("solve")
            execute(binary, f"{sum(binary)}\n".encode(), write=1)
            build("solve", "--wasi-buffered-stdin")
            self.assertEqual(execute(b"abc", b"294\n"), 1)
            src.write_text("""io solve (next: U32 -> &[U8]): #[U32] =>
  let chunk = next 0
  return #[chunk.length + 65]
""")
            build("solve")
            execute(b"abc", b"D\n")

    @unittest.skipUnless(shutil.which("wasm2wat"), "requires WABT")
    def test_optimization_receipt(self):
        import hashlib
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "space in name.sq"
            src.write_text("io answer (): U32 => 42\n")
            wasm = src.with_suffix(".wasm")
            args = ["build", src, "--function", "answer"]
            result = json.loads(cli(*args, "--require", "no-owner", "--max-scratch", "0", "--json"))
            self.assertTrue(result["success"])
            self.assertEqual(result["properties"]["no-owner"]["status"], "proved")
            original = wasm.read_bytes()
            self.assertEqual(result["wasm"], hashlib.sha256(original).hexdigest())
            for options in [["--function", "other"], ["--wasi"], ["--aot"],
                            ["--wasm-opt=none"], ["--dependencies", "deps"], ["--max-scratch"],
                            ["--require", "unknown"]]:
                cli(*args, *options, status=2)
            cli("build", src, "--require", "no-owner", status=2)
            cli("build", src, "--function", "missing", status=2)
            self.assertEqual(wasm.read_bytes(), original)

    def test_discovery_does_not_hide_failures_behind_spacing(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "control.sq").write_text('test "control" => true\n')
            (root / "ordinary.sq").write_text('test   "hidden" => false\n')
            (root / "expected.sq").write_text('test   expect_trap  "missing trap" => true\n')
            (root / "export.sq").write_text('io  test_export (): Bool => false\n')
            (root / "binding.sq").write_text('io let test_binding = func (): Bool => false\n')
            # Similar text in a comment must not pull an unrelated helper into the suite.
            (root / "helper.sq").write_text('// test   "example" => true\nimport * as x from "./missing"\n')
            args = ["test", root, "--jobs", "2", "--json"]
            report = json.loads(cli(*args, status=1))
            self.assertEqual((report["testsPassed"], report["testsFailed"]), (1, 4))
            for name in ("hidden", "missing trap", "test_export", "test_binding"):
                self.assertTrue(any(name in failure for failure in report["failures"]))
            focused = json.loads(cli(*args, "--filter", "hidden", status=1))
            self.assertEqual((focused["testsPassed"], focused["testsFailed"]), (0, 1))
            self.assertIn("hidden", focused["failures"][0])

    def test_discovery_across_comments_and_constant_function_bindings(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "control.sq").write_text('test "control" => true\n')
            (root / "ordinary.sq").write_text('test // split\n  "ordinary" => false\n')
            (root / "expected.sq").write_text('test // split\n  expect_trap // split\n    "missing" => true\n')
            (root / "binding.sq").write_text('io // split\n  let // split\n    test_split = func (): Bool => false\n')
            (root / "constant.sq").write_text('io const test_bound = func (): Bool => false\n')
            (root / "trap.sq").write_text('io const trap_bound = func (): Bool => true\n')
            (root / "helper.sq").write_text('// test "example" => false\nimport * as x from "./missing"\n')
            args = ["test", root, "--jobs", "4", "--json"]
            report = json.loads(cli(*args, status=1))
            self.assertEqual((report["testsPassed"], report["testsFailed"]), (1, 5))
            for label in ("ordinary", "missing", "test_split", "test_bound", "trap_bound"):
                self.assertTrue(any(f" :: {label}:" in failure for failure in report["failures"]))
            (root / "invalid.sq").write_text('test   "unterminated\n')
            report = json.loads(cli(*args, "--filter", "invalid.sq", status=1))
            self.assertIn("invalid.sq: compile failed", report["failures"][0])

    def test_suite_options_and_reuse(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, XDG_CACHE_HOME=tmp):
            root = Path(tmp)
            dep = root / "lib.sq"
            dep.write_text("pub func answer () => 42\n")
            src = root / "test.sq"
            src.write_text('import * as lib from "./lib"\ntest "answer" => lib.answer () == 42\n')
            with patch.dict(os.environ, SQUID_GOOSE_HOST="missing"):
                for option in ("--help", "-h"):
                    self.assertIn("Usage: squid test", cli("test", option))
                cli("test", "--bad-option", status=2)
                cli("test", "--inference-budget", status=2)
                cli("test", "--inference-budget", "0", status=2)
            args = ["test", "--inference-budget", "4000000", src, "--json"]
            self.assertEqual(json.loads(cli(*args))["testsPassed"], 1)
            record, = (root / "squid-test").iterdir()
            os.utime(record, (1000000000, 1000000000))
            self.assertEqual(json.loads(cli(*args))["testsPassed"], 1)
            self.assertEqual(record.stat().st_mtime, 1000000000)
            dep.write_text("pub func answer () => 43\n")
            self.assertEqual(json.loads(cli(*args, "--no-cache", status=1))["testsFailed"], 1)
            self.assertEqual(record.stat().st_mtime, 1000000000)
            self.assertEqual(json.loads(cli(*args, status=1))["testsFailed"], 1)
            self.assertNotEqual(record.stat().st_mtime, 1000000000)

    def test_project_compiler_settings(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, XDG_CACHE_HOME=tmp):
            root = Path(tmp)
            (root / "fixtures" / "wire").mkdir(parents=True)
            (root / "fixtures/wire/number.sq").write_text("pub func number () => 42\n")
            src = root / "test.sq"
            src.write_text('import * as lib from "wire/number"\n'
                           'func at (xs: #[U32]) -> (i: U32) => xs[i]\n'
                           'test "answer" => at #[lib.number ()] (lib.number () % 42) == 42\n')
            manifest = {"dependencies": {"wire": {"path": "fixtures"}}}
            (root / "squid.json").write_text(json.dumps(manifest))
            settings = {"runtimeIndexChecks": True, "inferenceBudget": 4000000,
                        "imports": {"wire/": "fixtures/wire/"}}
            pen = {"compiler": {"plugin": "squid", "settings": settings}}
            (root / "pen.json").write_text(json.dumps(pen))
            args = ["test", src, "--json"]
            self.assertEqual(json.loads(cli(*args))["testsPassed"], 1)
            cli("check", src)
            self.assertIn("index_proof_required", cli(*args, "--require-index-proofs", status=1))
            self.assertIn("missing_file", cli(*args, "--alias", f"wire/={root}", status=1))
            manifest["settings"] = {**settings, "runtimeIndexChecks": False}
            (root / "squid.json").write_text(json.dumps(manifest))
            self.assertIn("index_proof_required", cli(*args, status=1))
            self.assertEqual(json.loads(cli(*args, "--runtime-index-checks"))["testsPassed"], 1)

    def test_native_test_reports(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, XDG_CACHE_HOME=tmp):
            src = Path(tmp) / "suite.sq"
            src.write_text('import * as test from "std/test"\n'
                           '@[test.suite]\ntest "check":\n  use test.eq "numbers" 42 42\n'
                           '@[test.suite]\ntest "bad":\n  use test.eq "mismatch" 42 43\n')
            args = ["test", src, "--json"]
            report = json.loads(cli(*args, status=1))
            self.assertEqual((report["assertionsPassed"], report["assertionsFailed"]), (1, 1))
            self.assertIn("mismatch", report["failures"][0])
            if (platform.system() == "Linux" and platform.machine() in ("x86_64", "aarch64")
                    and Path(os.getenv("WTIME_AOT_BIN", ROOT / "build/wtime-aot")).is_file()):
                self.assertEqual(report["nativeModules"], 1)
            for opts in (["--interpreter"], ["--deadline", "5"], ["--profile", "all-phase3-core"],
                         ["--fuel", "10000000"]):
                interpreted = json.loads(cli(*args, *opts, status=1))
                self.assertEqual(interpreted["nativeModules"], 0)
                self.assertEqual(interpreted["failures"], report["failures"])
            with patch.dict(os.environ, WTIME_AOT_BIN=str(src)):
                fallback = json.loads(cli(*args, status=1))
                self.assertEqual(fallback["nativeModules"], 0)
                self.assertEqual(fallback["failures"], report["failures"])
            with patch.dict(os.environ, WTIME_AOT_BIN="missing"):
                self.assertEqual(json.loads(cli(*args, status=1))["nativeModules"], 0)
            with patch.dict(os.environ, SQUID_AOT_RUNNER="missing"):
                self.assertEqual(json.loads(cli(*args, status=1))["nativeModules"], 0)

    def test_build_cache(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, XDG_CACHE_HOME=tmp):
            root = Path(tmp)
            src = root / "main.sq"
            wasm = root / "guest.wasm"
            other = root / "other.wasm"
            src.write_text("io main (): U32 => 42\n")
            cli("build", src, wasm)
            record, = (root / "squid-run").iterdir()
            os.utime(record, (1000000000, 1000000000))
            cli("build", src, other)
            self.assertEqual(other.read_bytes(), wasm.read_bytes())
            self.assertEqual(cli("run", src), "42\n")
            self.assertEqual(record.stat().st_mtime, 1000000000)
            self.assertGreater(json.loads(cli("build", src, other, "--json"))["emitted_functions"], 0)
            src.write_text("io main (): U32 => 43\n")
            cli("build", src, other, "--no-cache")
            self.assertEqual(record.stat().st_mtime, 1000000000)
            self.assertEqual(cli("run", other), "43\n")
            cli("build", src, wasm)
            self.assertEqual(wasm.read_bytes(), other.read_bytes())
            self.assertNotEqual(record.stat().st_mtime, 1000000000)

    @unittest.skipUnless(os.name == "posix", "requires file symlinks")
    def test_cached_import_resolution(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, XDG_CACHE_HOME=tmp):
            root = Path(tmp)
            src = root / "main.sq"
            module = root / "chosen.sq"
            first, second = root / "first.sq", root / "second.sq"
            first.write_text("pub func answer (): U32 => 10\n")
            second.write_text("pub func answer (): U32 => 20\n")
            # The first target stays reachable through a second import.
            src.write_text('import * as a from "./chosen"\nimport * as b from "./first"\n'
                           'io main (): U32 => a.answer () + b.answer ()\n')
            module.symlink_to(first)
            self.assertEqual(cli("run", src), "20\n")
            module.unlink()
            module.symlink_to(second)
            self.assertEqual(cli("run", src), "30\n")
            second.write_text("pub func answer (): U32 => true\n")
            cli("build", src, status=1)
            second.write_text("pub func answer (): U32 => 20\n")
            self.assertEqual(cli("run", src), "30\n")

    @unittest.skipUnless(os.name == "posix", "requires file symlinks")
    def test_transitive_cached_build(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, XDG_CACHE_HOME=tmp):
            root = Path(tmp)
            src = root / "main.sq"
            mid = root / "mid.sq"
            link = root / "leaf.sq"
            a, b = root / "a.sq", root / "b.sq"
            wasm = root / "out.wasm"
            a.write_text("pub func val (): U32 => 11\n")
            b.write_text("pub func val (): U32 => 29\n")
            link.symlink_to(a)
            mid.write_text('import * as l from "./leaf"\npub func get (): U32 => l.val ()\n')
            src.write_text('import * as m from "./mid"\nio main (): U32 => m.get ()\n')
            cli("check", src)
            cli("build", src, wasm)
            self.assertEqual(cli("run", wasm), "11\n")
            record, = (root / "squid-run").iterdir()
            os.utime(record, (1000000000, 1000000000))
            cli("build", src, wasm)
            self.assertEqual(record.stat().st_mtime, 1000000000)
            # Same-mtime edit to a transitive leaf must invalidate.
            st = a.stat()
            a.write_text("pub func val (): U32 => 12\n")
            os.utime(a, ns=(st.st_atime_ns, st.st_mtime_ns))
            cli("build", src, wasm)
            self.assertNotEqual(record.stat().st_mtime, 1000000000)
            self.assertEqual(cli("run", wasm), "12\n")
            # Transitive symlink retarget must also invalidate.
            os.utime(record, (1000000000, 1000000000))
            link.unlink()
            link.symlink_to(b)
            cli("build", src, wasm)
            self.assertNotEqual(record.stat().st_mtime, 1000000000)
            self.assertEqual(cli("run", wasm), "29\n")
            cli("check", src)

    def test_run_cache(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, XDG_CACHE_HOME=tmp):
            root = Path(tmp)
            src = root / "main.sq"
            dep = root / "dep.sq"
            src.write_text('import { answer } from "./dep"\nio main (x: U32): U32 => x + answer ()\n')
            dep.write_text("pub func answer (): U32 => 40\n")
            self.assertEqual(cli("run", src, "main", "2"), "42\n")
            record, = (root / "squid-run").iterdir()
            # A hit still executes the new argument. Pin the timestamp to
            # verify the compiler did not simply replace the cache entry.
            os.utime(record, (1000000000, 1000000000))
            self.assertEqual(cli("run", src, "main", "3"), "43\n")
            self.assertEqual(record.stat().st_mtime, 1000000000)
            original = record.read_bytes()
            self.assertEqual(cli("run", src, "main", "3", "--heap-mb", "8"), "43\n")
            self.assertNotEqual(record.read_bytes(), original)
            stamp = dep.stat()
            dep.write_text("pub func answer (): U32 => 41\n")
            os.utime(dep, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            record.write_bytes(original)
            self.assertEqual(cli("run", src, "main", "2"), "43\n")
            valid = record.read_bytes()
            record.write_bytes(valid[:-1])
            self.assertEqual(cli("run", src, "main", "2", "--no-cache"), "43\n")
            self.assertEqual(record.read_bytes(), valid[:-1])
            self.assertEqual(cli("run", src, "main", "2"), "43\n")
            self.assertEqual(record.read_bytes(), valid)
            dep.unlink()
            cli("run", src, "main", "2", status=1)
            self.assertEqual(record.read_bytes(), valid)
            src.write_text("io main (): U32 => 77\n")
            self.assertEqual(cli("run", src), "77\n")
            self.assertEqual(cli("run", src), "77\n")
            # An unavailable cache must not prevent execution.
            with patch.dict(os.environ, XDG_CACHE_HOME=str(src)):
                self.assertEqual(cli("run", src), "77\n")

    def test_source_generators(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "main.sq"
            config = root / "squid.json"
            generator = root / "generator.sq"
            data = root / "input.txt"
            rule = {"module": "./shape", "input": data.name, "generator": generator.name,
                    "inputMode": "text", "exportName": "emit"}
            config.write_text(json.dumps({"generators": [rule]}))
            generator.write_text("io emit (x: #[U32]): #[U32] => x\n")
            src.write_text('import { answer } from "./shape"\n'
                           'import * as test from "std/test"\n'
                           'io main (): U32 => answer ()\n'
                           '@[test.suite]\ntest "generated":\n  use test.eq "value" 42 (answer ())\n')
            data.write_text('pub func answer (): U32 => 42\n')
            self.assertEqual(cli("run", src), "42\n")
            self.assertEqual(json.loads(cli("test", src, "--json"))["testsPassed"], 1)
            if shutil.which("wasm2wat"):
                result = json.loads(cli("build", src, "--function", "main", "--require", "no-growth", "--json"))
                self.assertTrue(result["success"])
            data.write_text('pub func answer (): U32 => 43\n')
            self.assertEqual(cli("run", src), "43\n")
            data.write_text('// 🦑\npub func answer (): U32 => 1.5\n')
            report = cli("check", src, "--json", status=1)
            error = next(json.loads(line) for line in report.splitlines() if '"virtual_source"' in line)
            self.assertEqual(error["virtual_source"], data.read_text())
            self.assertEqual(error["primarySpan"]["line"], 2)
            self.assertEqual(error["provenance"]["module"], "./shape")
            src.write_text('import { answer } from "./shape"\nio main (i: U32): U32 => answer i\n')
            data.write_text("pub func answer (i: U32): U32 =>\n  let xs = #[1u32, 2]\n  return xs[i]\n")
            for action in ("check", "build"):
                report = cli(action, src, "--explain-proofs", "--json", status=1)
                error = json.loads(report.splitlines()[0])
                self.assertIn("i < xs.length", error["message"])
                self.assertEqual(error["virtual_source"], data.read_text())
            self.assertFalse((root / "shape.sq").exists())

    def test_generator_constraints(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "main.sq"
            src.write_text('io main (): U32 => 7\n')
            (root / "generator.sq").write_text("io generate (x: #[U32]): #[U32] => x\n")
            data = root / "input.txt"
            data.write_bytes(b"\xff")
            rule = {"module": "model", "input": data.name, "generator": "generator.sq"}

            def reject(expected, **changes):
                (root / "squid.json").write_text(json.dumps({"generators": [{**rule, **changes}]}))
                p = subprocess.run([CLI, "check", src], capture_output=True, text=True, timeout=15)
                self.assertEqual(p.returncode, 1, p)
                self.assertIn(expected, p.stderr)
                self.assertFalse((root / "model.sq").exists())

            reject("UTF-8", inputMode="text")
            reject("inputMode", inputMode="lines")
            reject("existing", module="main")
            reject("project-relative", input="../input.txt")
            reject("Unsupported", unknown=True)
            if os.name == "posix":
                (root / "linked").symlink_to(data)
                reject("project-relative", input="linked")
            data.write_bytes(bytes(524289))
            reject("524288")

    def test_generator_failures_preserve_last_build(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            data = root / "data"
            src = root / "main.sq"
            config = root / "squid.json"
            generator = root / "gen.sq"
            wasm = src.with_suffix(".wasm")
            data.write_text('pub func val (): U32 => 42\n')
            src.write_text('import { val } from "./nested/output"\nio answer (): U32 => val ()\n')
            rule = {"generator": "gen.sq", "module": "nested/output", "input": "data"}
            config.write_text(json.dumps({"generators": [rule]}))
            identity = "io generate (x: #[U32]): #[U32] => x\n"
            generator.write_text(identity)
            cli("build", src)
            before = wasm.read_bytes()
            for program in ["io generate (x: #[U32]): #[U32] => #[1114112]",
                            'io generate (x: #[U32]): #[U32] => @panic "Bad source"',
                            "io generate (x: #[U32]): U32 => 42"]:
                generator.write_text(program + "\n")
                cli("build", src, status=1)
                self.assertEqual(wasm.read_bytes(), before)
            generator.write_text(identity)
            config.write_text(json.dumps({"generators": [rule, rule]}))
            cli("build", src, status=1)
            self.assertEqual(wasm.read_bytes(), before)
            self.assertFalse((root / "nested").exists())

    def test_generator_examples(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for path in (ROOT / "examples/generators").glob("*.sq"):
                shutil.copyfile(path, root / path.name)
            (root / "units.csv").write_text("name,hp,speed\nOwl,17,3.5\n")
            (root / "unit.wgsl").write_text("const boost = 25u;\n")
            (root / "params.wgsl").write_text("struct Parameters { clear: f32, active: bool };\n")
            (root / "squid.json").write_text(json.dumps({"generators": [
                {"module": "prices", "input": "units.csv", "generator": "csv_gen.sq", "inputMode": "text"},
                {"module": "shader.sq", "input": "unit.wgsl", "generator": "wgsl_gen.sq", "inputMode": "text"},
                {"module": "params.sq", "input": "params.wgsl", "generator": "wgsl_gen.sq", "inputMode": "text"},
            ]}))
            src = root / "main.sq"
            wasm = src.with_suffix(".wasm")
            src.write_text('import { specs } from "./prices"\nimport { boost } from "./shader"\n'
                           'import { Parameters } from "./params"\n'
                           'io answer (): U32 =>\n'
                           '  let p = $Parameters { clear: 1.0, active: true }\n'
                           '  return if p.active then specs.at(0).hp + boost else 0\n')
            if os.name == "posix":
                real_squidc = Path(os.environ.get("SQUIDC_BIN", ROOT / "compiler-goose/build/squidc-goose"))
                if real_squidc.is_file():
                    spawns = root / "spawns.log"
                    wrapper = root / "squidc-wrap"
                    wrapper.write_text(f"#!/bin/sh\nprintf 'spawn\\n' >> '{spawns}'\nexec '{real_squidc}' \"$@\"\n")
                    wrapper.chmod(0o755)
                    with patch.dict(os.environ, SQUIDC_BIN=str(wrapper)):
                        cli("build", src)
                    # 1 spawn for csv_gen.sq + 1 shared spawn for wgsl_gen.sq + 1 Stage-1 spawn.
                    self.assertEqual(len(spawns.read_text().splitlines()), 3)
                else:
                    cli("build", src)
            else:
                cli("build", src)
            before = wasm.read_bytes()
            self.assertEqual(cli("run", wasm, "answer"), "42\n")
            self.assertFalse((root / "prices.sq").exists())
            self.assertFalse((root / "shader.sq").exists())
            self.assertFalse((root / "params.sq").exists())

            # Structured WGSL $Err diagnostic preserves exact message and result provenance.
            (root / "unit.wgsl").write_text("struct Parameters { clear: texture_2d };\n")
            report = cli("check", src, "--json", status=1)
            lines = [json.loads(line) for line in report.splitlines()]
            diag = next(item for item in lines if item.get("kind") == "diagnostic")
            self.assertEqual(diag["stage"], "asset")
            self.assertEqual(diag["code"], "asset_import")
            self.assertIn("Unsupported WGSL field type in Parameters", diag["message"])
            self.assertNotIn("Invalid WGSL input", diag["message"])
            self.assertEqual(diag["provenance"], {
                "stage": "stage0", "phase": "result",
                "module": "shader.sq", "input": "unit.wgsl", "generator": "wgsl_gen.sq",
            })
            self.assertFalse(lines[-1]["success"])
            proc = subprocess.run([CLI, "check", src], capture_output=True, text=True, timeout=60)
            self.assertEqual(proc.returncode, 1, proc)
            self.assertIn("Unsupported WGSL field type in Parameters", proc.stderr)
            self.assertIn("(stage0 result)", proc.stderr)
            self.assertNotIn("Invalid WGSL input", proc.stderr)
            cli("build", src, status=1)
            self.assertEqual(wasm.read_bytes(), before)
            rejected_test = root / "bad_wgsl_test.sq"
            rejected_test.write_text(
                '// rejects: asset_import\n'
                '// rejects-message: Unsupported WGSL field type in Parameters\n'
                'import { boost } from "./shader"\n'
                'io answer (): U32 => boost\n'
            )
            self.assertEqual(json.loads(cli("test", rejected_test, "--json"))["testsPassed"], 1)

            # Structured CSV $Err diagnostic preserves exact message and result provenance.
            (root / "unit.wgsl").write_text("const boost = 25u;\n")
            (root / "units.csv").write_text("name,hp,speed\nOwl,bad,3.5\n")
            report = cli("check", src, "--json", status=1)
            diag = next(json.loads(line) for line in report.splitlines() if '"asset_import"' in line)
            self.assertEqual(diag["stage"], "asset")
            self.assertEqual(diag["code"], "asset_import")
            self.assertIn("Expected unsigned integer hp in CSV row", diag["message"])
            self.assertNotIn("Invalid CSV input", diag["message"])
            self.assertEqual(diag["provenance"], {
                "stage": "stage0", "phase": "result",
                "module": "prices", "input": "units.csv", "generator": "csv_gen.sq",
            })

    def test_generator_record_and_result_adaptation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "meta_gen.sq").write_text(
                'import * as text from "std/text"\n'
                'io const make_meta = func (input: { path: Text, text: Text }): Result [Text, Text] =>\n'
                '  if input.text.length == 0:\n'
                '    return $Err "Empty note input"\n'
                '  let out = text.builder ()\n'
                '  out := text.append "pub const text_len: U32 = " self\n'
                '  out := text.append_u32 input.text.length self\n'
                '  out := text.append "\\npub const has_path: Bool = " self\n'
                '  out := text.append (if input.path.length > 0 then "true" else "false") self\n'
                '  out := text.append "\\n" self\n'
                '  return $Ok (text.finish out)\n'
            )
            (root / "note.txt").write_text("hello")
            (root / "squid.json").write_text(json.dumps({"generators": [
                {"module": "meta", "input": "note.txt", "generator": "meta_gen.sq",
                 "exportName": "make_meta", "inputMode": "text"},
            ]}))
            src = root / "main.sq"
            src.write_text('import { text_len, has_path } from "./meta"\n'
                           'io main (): U32 => if has_path then text_len else 0\n')
            self.assertEqual(cli("run", src), "5\n")
            (root / "note.txt").write_text("")
            report = cli("check", src, "--json", status=1)
            diag = next(json.loads(line) for line in report.splitlines() if '"asset_import"' in line)
            self.assertIn("Empty note input", diag["message"])
            self.assertEqual(diag["provenance"]["phase"], "result")
            # A regular generator type error still fails compilation with diagnostics.
            (root / "meta_gen.sq").write_text("io make_meta (x: Text): Text => 123\n")
            proc = subprocess.run([CLI, "check", src], capture_output=True, text=True, timeout=60)
            self.assertEqual(proc.returncode, 1, proc)
            self.assertIn("Could not compile generator", proc.stderr)
            self.assertIn("TYPE_MISMATCH", proc.stderr)

    def test_documentation(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "math.sq"
            src.write_text("//! Arithmetic\n/// A <simple> example.\npub func twice (x: U32): U32 => x + x\n")
            self.assertIn("func twice", cli("doc", tmp, "--search", "twice"))
            self.assertFalse(list(Path(tmp).glob("*.sq-tmp")))
            out = Path(tmp) / "docs"
            cli("doc", src, "--out", out, "--html")
            page = (out / "index.html").read_text()
            self.assertIn("A &lt;simple&gt; example.", page)
            self.assertIn("Arithmetic", page)

    def test_documentation_examples(self):
        files = ("README.md", "CHEATSHEET.md", "IDIOMS.md", "std/README.md",
                 "docs/language/guide.md", "docs/language/effects-and-io.md")
        blocks = re.compile(r"^```squid\n(.*?)^```$", re.MULTILINE | re.DOTALL)
        with tempfile.TemporaryDirectory() as tmp:
            example = Path(tmp) / "example.sq"
            for name in files:
                text = (ROOT / name).read_text(encoding="utf-8")
                for match in blocks.finditer(text):
                    line = text.count("\n", 0, match.start()) + 1
                    with self.subTest(path=name, line=line):
                        example.write_text(match[1], encoding="utf-8")
                        cli("check", example)

    def test_manual_commands(self):
        tour = cli("guide")
        self.assertIn("squid run main.sq", tour)
        full = cli("guide", "--full")
        self.assertTrue(full.startswith(tour))
        self.assertNotEqual(tour, full)
        self.assertEqual(full, (ROOT / "docs/language/guide.md").read_text(encoding="utf-8"))
        patterns = cli("idioms")
        for alias in ("--idioms", "idioms"):
            self.assertEqual(cli("guide", alias), patterns)
        self.assertEqual(cli("guide", "--cheatsheet"), cli("guide", "cheatsheet"))
        overview = cli("--help")
        self.assertEqual(cli("-h"), overview)
        for command in ("guide", "idioms"):
            with self.subTest(command=command):
                self.assertIn(f"squid {command}", overview)
                help_text = cli(command, "--help")
                self.assertIn(f"Usage: squid {command}", help_text)
                self.assertEqual(cli(command, "-h"), help_text)
                listing = cli(command, "--list")
                self.assertIn(listing, help_text)
                topics = listing.splitlines()[1].split()
                required = {"collections", "streams", "ownership", "blocks", "simd", "parallel",
                            "batches", "operators", "effects", "comptime", "errors"}
                if command == "guide":
                    required.update(("rules", "types", "control", "cli"))
                self.assertCountEqual(topics, required)
                for topic in topics:
                    section = cli(command, topic)
                    self.assertTrue(section.lower().startswith(f"## {topic} "))
                    self.assertEqual(section.count("\n## "), 0)
                    self.assertEqual(section, cli("guide", topic.upper()))
                    if command == "idioms":
                        self.assertIn(section, patterns)
                        self.assertIn("```squid", section)
                for args, code, error in [(("unknown",), 1, "Unknown topic"),
                                          (("ownership", "extra"), 2, "Expected a single topic")]:
                    result = subprocess.run([CLI, command, *args], capture_output=True,
                                            text=True, timeout=30)
                    self.assertEqual(result.returncode, code)
                    self.assertEqual(result.stdout, "")
                    self.assertIn(error, result.stderr)

    def test_printed_examples(self):
        # The comment on each main is the result readers should see.
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "main.sq"
            for args in (("guide",), ("guide", "--cheatsheet"), ("idioms",)):
                output = cli(*args)
                examples = re.findall(r"^```squid\n(.*?)^```$", output, re.MULTILINE | re.DOTALL)
                self.assertTrue(examples, args)
                self.assertEqual(len(examples), output.count("```squid"))
                for i, example in enumerate(examples, 1):
                    with self.subTest(args=args, example=i):
                        expected = re.search(r"^io main .*?  // (.+)$", example, re.MULTILINE)
                        self.assertIsNotNone(expected, example)
                        command = re.match(r"// squid run main\.sq main (\d+)\n", example)
                        inputs = ("main", command[1]) if command else ()
                        source.write_text(example, encoding="utf-8")
                        self.assertEqual(cli("run", source, *inputs), expected[1] + "\n")

    def test_guide(self):
        streams = cli("guide", "streams")
        self.assertIn("produce:", streams)
        self.assertIn("consume.all", streams)
        effects = cli("guide", "effects")
        self.assertIn("handler run:", effects)
        self.assertIn("finally", effects)
        self.assertIn("## SPENT_VALUE", cli("explain", "spent-value"))

    def test_packages(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)

            def pkg(*args):
                return subprocess.check_output([CLI, "pkg", *args], cwd=root, text=True, timeout=15)

            pkg("init", "demo")
            path = root / "squid.json"
            data = json.loads(path.read_text())
            self.assertEqual(data["name"], "demo")
            data["tests"] = {"files": ["main.sq"]}
            path.write_text(json.dumps(data))
            (root / "my lib").mkdir()
            pkg("add", "helper", "--path", "my lib")
            self.assertIn("helper", pkg("list"))
            self.assertIn("my lib", pkg("check"))
            pkg("remove", "helper")
            self.assertEqual(json.loads(path.read_text()), data)
            self.assertTrue((root / "main.sq").is_file())
            git = root / "local"
            git.mkdir()
            subprocess.run(["git", "init", "-q"], cwd=git, check=True)
            subprocess.run(["git", "-c", "user.email=squid@example.org", "-c", "user.name=Squid",
                            "commit", "-q", "--allow-empty", "-m", "fixture"], cwd=git, check=True)
            pkg("add", "helper", str(git))
            pkg("install")
            pkg("check")
            lock = json.loads((root / "squid.lock").read_text())
            self.assertEqual(lock["packages"]["helper"]["source"], str(git))


class Performance(unittest.TestCase):
    fixture = Path(__file__).with_name("performance.sq")
    codes = {"BORROWED_ARRAY_COPY", "FULL_SLICE_READ", "LOOP_ARRAY_COPY", "SLICE_TRAVERSAL",
             "REPEATED_ARRAY_SCAN", "VIEW_MATERIALIZATION", "ARRAY_FILL_SIZE", "CONCAT_LENGTH",
             "IDENTITY_ARRAY_BUILD", "RANGE_MATERIALIZATION", "ITER_COUNT_LENGTH",
             "DUPLICATE_ARRAY_SCAN", "LOOP_CONCAT_APPEND", "FILTER_SIZE", "TRANSFORM_LENGTH",
             "PIPELINE_MATERIALIZATION", "SLICE_LENGTH", "GENERATED_RANGE", "GENERATED_SUM",
             "ARRAY_REDUCTION", "FILTER_ENDPOINT", "REVERSE_QUERY", "ITER_INDEX", "ITER_SKIP_COUNT",
             "ZIP_MATERIALIZATION", "LITERAL_LOOP_ARRAY"}

    def findings(self, path, *args):
        return [d for d in json.loads(cli("lint", "--json", *args, path))
                if d["code"] in self.codes]

    def test_stable_locations_and_no_automatic_fixes(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "cost.sq"
            original = "// 🦑\n".encode() + self.fixture.read_bytes()
            path.write_bytes(original)
            result = self.findings(path, "--deny-warnings")
            self.assertEqual([(d["line"], d["col"], d["code"]) for d in result], [
                (5, 12, "BORROWED_ARRAY_COPY"), (11, 12, "FULL_SLICE_READ"),
                (24, 23, "LOOP_ARRAY_COPY"), (34, 13, "BORROWED_ARRAY_COPY"),
                (44, 12, "SLICE_TRAVERSAL"), (65, 22, "REPEATED_ARRAY_SCAN"),
                (76, 15, "BORROWED_ARRAY_COPY"), (82, 12, "SLICE_TRAVERSAL"),
                (95, 10, "BORROWED_ARRAY_COPY"), (101, 12, "SLICE_TRAVERSAL")])
            self.assertEqual([original[d["start"]:d["end"]] for d in result],
                             [b"@copy xs", b"@array.slice xs 0 xs.length", b"@copy xs",
                              b"@copy xs", b"@array.slice xs 1 (xs.length - 1)", b"sum xs",
                              b"@copy xs", b"@array.slice xs 1 3", b"xs.copy", b"xs.slice 1 3"])
            self.assertIn("&xs[1..4]", result[-1]["message"])
            self.assertTrue(all(d["severity"] == "hint" and "trap" in d["message"] for d in result))
            self.assertEqual(result, self.findings(tmp, "--simplify"))
            self.assertEqual(path.read_bytes(), original)
            self.assertFalse(any(d["code"] in self.codes for d in json.loads(cli("lint", "--no-performance", "--json", path))))
            self.assertIn("hint [LOOP_ARRAY_COPY]", cli("lint", path))
            cli("check", path)

    def test_materialization_locations_and_controls(self):
        fixture = self.fixture.with_name("materialization.sq")
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / fixture.name
            data = fixture.read_bytes()
            path.write_bytes(data)
            result = self.findings(path, "--deny-warnings")
            self.assertEqual([(d["line"], d["col"], d["code"], data[d["start"]:d["end"]])
                              for d in result], [
                (7, 12, "VIEW_MATERIALIZATION", b"xs.to_array"),
                (17, 38, "VIEW_MATERIALIZATION", b"View.to_array xs"),
                (19, 36, "ITER_COUNT_LENGTH", b"xs |> iter.count"),
                (20, 34, "VIEW_MATERIALIZATION", b"(&xs[..]).to_array"),
                (21, 61, "BORROWED_ARRAY_COPY", b"xs.clone"),
                (23, 36, "IDENTITY_ARRAY_BUILD", b"iter.collect_array xs"),
                (24, 37, "ITER_COUNT_LENGTH", b"iter.count xs"),
                (26, 39, "CONCAT_LENGTH", b"(xs.concat xs).length"),
                (31, 12, "IDENTITY_ARRAY_BUILD", b"#[item | item <- xs]"),
                (43, 12, "RANGE_MATERIALIZATION", b"#[x | x <- 0..n]"),
                (53, 33, "ITER_COUNT_LENGTH", b"iter.count (0..n)"),
                (54, 31, "ARRAY_FILL_SIZE", b"(Array.create n 7u32).length"),
                (56, 33, "ARRAY_FILL_SIZE", b"(Array.create n 0u8).is_empty"),
                (62, 12, "LOOP_CONCAT_APPEND", b"self.concat #[x]"),
                (74, 21, "REPEATED_ARRAY_SCAN", b"array.sum &xs[..]"),
                (84, 50, "DUPLICATE_ARRAY_SCAN", b"iter.sum xs"),
                (91, 12, "GENERATED_RANGE", b"@array.generate n (func i => i)"),
                (100, 12, "GENERATED_RANGE", b"@array.generate n (func i => i)"),
                (108, 12, "GENERATED_RANGE", b"@array.generate n (func i => i)"),
            ])
            self.assertIn("more in-loop load sites", result[-1]["message"])
            self.assertEqual(result[-1]["message"].count("Benchmark both versions"), 1)
            self.assertTrue(all(d["severity"] == "hint" and "trap" in d["message"] for d in result))
            self.assertEqual(result, self.findings(path, "--simplify"))
            self.assertEqual(path.read_bytes(), data)
            self.assertEqual(self.findings(path, "--no-performance"), [])
            cli("check", path)
            cli("fmt", "--check", path)

    def test_consumers_keep_the_real_cost_and_location(self):
        fixture = self.fixture.with_name("consumers.sq")
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / fixture.name
            data = fixture.read_bytes()
            path.write_bytes(data)
            result = self.findings(path, "--deny-warnings")
            self.assertEqual([(d["line"], d["col"], d["code"], data[d["start"]:d["end"]])
                              for d in result], [
                (5, 37, "FILTER_SIZE", b"(ar.filter (func x => x > 10) xs).length"),
                (7, 38, "FILTER_SIZE", b"(ar.filter (func x => x > 10) xs).is_empty"),
                (10, 36, "TRANSFORM_LENGTH", b"(ar.map (func x => x * 3u32) xs).length"),
                (11, 41, "TRANSFORM_LENGTH", b"(@array.generate xs.length (func i => i + 1)).length"),
                (15, 3, "PIPELINE_MATERIALIZATION", b"|> it.collect_array"),
                (22, 3, "PIPELINE_MATERIALIZATION", b"|> it.collect_array"),
                (32, 5, "PIPELINE_MATERIALIZATION", b"|> it.collect_array"),
                (42, 5, "PIPELINE_MATERIALIZATION", b"|> it.collect_array"),
                (51, 10, "SLICE_LENGTH", b"(xs.slice 1 5).length"),
                (59, 10, "SLICE_LENGTH", b"(@array.slice xs 1 (xs.length - 1)).length"),
            ])
            self.assertIn("ar.count", result[0]["message"])
            self.assertIn("not (ar.any", result[1]["message"])
            self.assertIn("full copy", result[4]["message"])
            self.assertIn("extra loops", result[5]["message"])
            self.assertTrue(all(d["severity"] == "hint" and "trap" in d["message"] for d in result))
            self.assertEqual(self.findings(path, "--simplify"), result)
            self.assertEqual(path.read_bytes(), data)
            self.assertEqual(fix_all(path, data.decode()), (data.decode(), 0))
            self.assertEqual(json.loads(cli("lint", "--json", "--no-performance", path)), [])
            cli("fmt", "--check", path)

    def test_one_shot_queries(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            data = self.fixture.with_name("queries.sq").read_bytes()
            path.write_bytes(data)
            expected = [
                (5, 38, "ARRAY_REDUCTION", "xs |> it.map (func x => x * 3u32) |> it.sum"),
                (11, 41, "ARRAY_REDUCTION", "xs |> it.filter (func x => x > 100) |> it.sum"),
                (20, 3, "FILTER_ENDPOINT", "ar.find (func x => x > 100) xs"),
                (27, 3, "FILTER_ENDPOINT", "ar.rfind (func x => x > 100) xs"),
                (34, 40, "REVERSE_QUERY", "xs.length"),
                (36, 40, "REVERSE_QUERY", "xs.is_empty"),
                (39, 39, "REVERSE_QUERY", "ar.last xs"),
                (45, 38, "REVERSE_QUERY", "ar.first xs"),
                (52, 37, "ITER_INDEX", "ar.last xs"),
                (56, 36, "ITER_INDEX", "xs.get 4095"),
                (62, 41, "ITER_SKIP_COUNT", "(xs.slice_clamped 3 xs.length).length"),
                (68, 40, "ITER_COUNT_LENGTH", "xs.length"),
                (72, 38, "TRANSFORM_LENGTH", "xs.length"),
                (83, 35, "GENERATED_SUM", "(0..n) |> it.map (func i => i + 1) |> it.sum"),
                (92, 28, "ZIP_MATERIALIZATION", "|> it.collect_array"),
            ]
            cli("fmt", "--check", path)
            hints = json.loads(cli("lint", "--json", "--deny-warnings", path))
            self.assertEqual([(h["line"], h["col"], h["code"], h["message"].split("`")[1])
                              for h in hints], expected)
            self.assertTrue(all(h["severity"] == "hint" for h in hints))
            self.assertIn("SIMD", hints[1]["message"])
            self.assertEqual(self.findings(path, "--simplify"), hints)
            self.assertEqual(path.read_bytes(), data)
            self.assertEqual(json.loads(cli("lint", "--json", "--no-performance", path)), [])
            self.assertEqual(fix_all(path, data.decode()), (data.decode(), 0))

            # Pull diagnostics for the unsaved file. No hint may offer an edit.
            path.write_text("io size (xs: #[U32]): U32 => xs.length\n")
            replies = editor_session({path.as_uri(): data.decode()}, {
                "probe": ("diagnostic", 0, 0, {"identifier": "squid-performance"}),
                "fix": ("codeAction", 0, 0, {"context": {"diagnostics": [], "only": ["quickfix"]},
                    "range": {"start": {"line": 0, "character": 0},
                              "end": {"line": len(data.splitlines()) - 1, "character": 14}}}),
            })
            items = replies["probe"]["items"]
            self.assertEqual([(x["code"], x["message"], x["severity"]) for x in items],
                             [(h["code"], h["message"], 4) for h in hints])
            for hint, item in zip(hints, items):
                for key in ("start", "end"):
                    prefix = data[:hint[key]].decode()
                    self.assertEqual(item["range"][key], {"line": prefix.count("\n"),
                        "character": len(prefix.split("\n")[-1].encode("utf-16-le")) // 2})
            self.assertEqual(replies["fix"], [])

            # Replace precisely the reported spans, including multiline pipelines.
            for hint, (_, _, _, replacement) in reversed(list(zip(hints, expected))):
                if hint["code"] == "ZIP_MATERIALIZATION":
                    self.assertEqual(data[hint["start"]:hint["end"]], replacement.encode())
                    replacement = ""
                data = data[:hint["start"]] + replacement.encode() + data[hint["end"]:]
            path.write_bytes(data)
            cli("check", path)
            self.assertEqual(self.findings(path), [])

    def test_indexed_queries_borrow_views_and_respect_names(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            source = '''import * as seq from "std/iter"
io tail (xs: &[U32]): U32 => seq.from_view xs |> seq.last |> Maybe.unwrap_or 7
io item (xs: &[U32]): U32 => seq.nth 2 xs |> Maybe.unwrap_or 7
'''
            path.write_text(source)
            tail, item = self.findings(path)
            self.assertEqual([tail["code"], item["code"]], ["ITER_INDEX"] * 2)
            self.assertIn('import * as array from "std/array"', tail["message"])
            self.assertIn("`xs.get 2`", item["message"])
            args = ["[]", "[1]", "[7,11,13]", "[4294967295,1,7,9]"]

            def outputs():
                wasm = path.with_suffix(".wasm")
                cli("build", "--no-cache", path, wasm)
                return [cli("run", wasm, name, arg) for name in ("tail", "item") for arg in args]

            before = outputs()
            path.write_text('import * as array from "std/array"\n' +
                            source.replace("seq.from_view xs |> seq.last", "array.last xs")
                                  .replace("seq.nth 2 xs", "xs.get 2"))
            self.assertEqual(self.findings(path), [])
            self.assertEqual(outputs(), before)
            path.write_text(source.replace("xs", "array"))
            cli("check", path)
            self.assertEqual([h["line"] for h in self.findings(path)], [3])

    def test_one_shot_query_controls(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text('''import * as ar from "std/array"
import * as it from "std/iter"

io transformed (xs: #[U32]): U32 => xs |> it.map (func x => x * 2) |> it.last |> Maybe.unwrap_or 0
io selected (xs: #[U32]): U32 => xs |> it.filter (func x => x > 10) |> it.nth 7 |> Maybe.unwrap_or 0
io shifted (xs: #[U32]): U32 => xs |> it.skip 3 |> it.nth 5 |> Maybe.unwrap_or 0
io indexed (xs: #[U32]): U32 => it.nth xs.length xs |> Maybe.unwrap_or 0
io limited (xs: #[U32]): U32 => xs |> it.take 3 |> it.count
io subset (xs: #[U32]): U32 => xs |> it.filter (func x => x > 9) |> it.skip 3 |> it.count
io divide (xs: #[U32]): U32 => ar.map (func x => 7u32 / x) xs |> it.sum
io divergent (xs: #[U32]): U32 => ar.filter (func x => 10u32 / x > 1) xs |> ar.first |> Maybe.unwrap_or 0
io capture (xs: #[U32]): U32 => ar.filter (func x => x > xs.length) xs |> it.sum
io owner (xs: own #[U32]): U32 => ar.reversed xs |> ar.last |> Maybe.unwrap_or 0
io live (xs: #[U32]): U32 =>
  let ys = ar.reversed xs
  return ys.length + (ar.first ys |> Maybe.unwrap_or 0)
io reverse_sum (xs: #[F32]): F32 => ar.reversed xs |> it.sum
io remainder (n: U32): U32 => @array.generate n (func i => i & 255) |> it.sum
io masked (n: U32): U32 => it.from_array (ar.generate n (func i => (i * 73 + 19) & 255)) |> it.sum
io divide_by_zero (n: U32): U32 => ar.generate n (func i => 1u32 / i) |> it.sum
func observe (x: U32): U32 =>
  @trace "observed"
  return x
io observed (xs: #[U32]): U32 => return use xs |> it.map observe |> it.count
''')
            wasm = path.with_suffix(".wasm")
            cli("build", "--no-cache", path, wasm)
            self.assertEqual(self.findings(path), [])
            proc = subprocess.run([CLI, "run", wasm, "observed", "[1,2,3]"],
                                  capture_output=True, text=True, check=True, timeout=30)
            self.assertEqual((proc.stdout, proc.stderr), ("3\n", "observed\n" * 3))
            # The first item matches, but evaluating the second still traps.
            proc = subprocess.run([CLI, "run", wasm, "divergent", "[1,0]"],
                                  capture_output=True, text=True, timeout=30)
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("trap", proc.stderr.lower())
            (path.parent / "custom.sq").write_text(
                'import * as it from "std/iter"\n'
                'pub func last (xs: #[U32]): Maybe U32 => it.last xs\n')
            path.write_text('import * as it from "./custom"\n'
                            'io tail (xs: #[U32]): U32 => it.last xs |> Maybe.unwrap_or 0\n')
            cli("build", "--no-cache", path, wasm)
            self.assertEqual(self.findings(path), [])

    def test_zip_is_a_single_traversal(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            original = (ROOT / "benchmarks/iterators/collect.sq").read_text()
            path.write_text(original)
            for args in [(), ("--simplify",)]:
                hint, = [h for h in self.findings(path, *args) if h["code"] == "ZIP_MATERIALIZATION"]
                self.assertEqual(path.read_bytes()[hint["start"]:hint["end"]], b"|> iter.collect_array")
            # The count or snapshot of a buffered zip can be observed independently.
            src = '''import * as it from "std/iter"
io tally (xs: #[U32]): U32 =>
  let pairs = it.zip xs xs |> it.collect_array
  let total = 0u32
  for (x, y) in pairs:
    total := self + x + y
  return total
'''
            for variant, expected in [
                (src, 1), (src.replace("#[U32]", "&[U32]"), 1),
                (src.replace("return total", "return total + pairs.length"), 0),
                (src.replace("return total", "return total + xs.length"), 0),
                (src.replace("total := self", "if x > 0: return y\n    total := self"), 0),
                (src.replace("let total", "let limit = 7u32\n  let total")
                    .replace("return total", "return total + limit"), 0),
                (src.replace("it.zip xs xs", "it.zip xs (xs.slice_clamped 1 xs.length)"), 0),
                (src.replace("#[U32]", "own #[U32]"), 0),
            ]:
                path.write_text(variant)
                cli("build", "--no-cache", path, path.with_suffix(".wasm"))
                self.assertEqual([h["code"] for h in self.findings(path)], ["ZIP_MATERIALIZATION"] * expected)

    def test_consumer_controls_keep_effects_traps_and_ownership(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text("""import * as ar from "std/array"
import * as it from "std/iter"

io selected (xs: #[U32]): #[U32] => ar.filter (func x => x > 10) xs
io capture (xs: #[U32]): U32 =>
  let cutoff = xs.length
  return (ar.filter (func x => x > cutoff) xs).length
io divide (xs: #[U32]): U32 => (ar.map (func x => 77u32 / x) xs).length
io calls (xs: #[U32]): U32 => (ar.map identity xs).length
func inspect (x: U32): U32 =>
  @trace "inspect"
  return x

io dynamic (n: U32): U32 => (@array.generate n (func i => 1u32 / i)).length
io owner (xs: own #[U32]): U32 => (ar.filter (func x => x > 10) xs).length
io top (xs: #[U32]): U32 => xs |> it.map (func x => 1u32 / x) |> it.collect_array |> it.sum
io subset (xs: #[U32]): U32 => xs |> it.take 2 |> it.collect_array |> it.sum
io not_a_reduction (xs: #[U32]): #[U32] => xs |> it.map (func x => x * 2) |> it.collect_array
io observed (xs: #[U32]): U32 => return use xs |> it.map inspect |> it.collect_array |> it.sum
io window (xs: #[U32]): U32 =>
  if xs.length < 6: return 0
  return (xs.slice 1 5).at 1
io computed (xs: #[U32]): U32 =>
  if xs.length < 6: return 0
  return (xs.slice 1 (xs.length - 2)).length
""")
            cli("build", "--no-cache", path, path.with_suffix(".wasm"))
            self.assertEqual(self.findings(path), [])
            run = subprocess.run([CLI, "run", path, "observed", "[1,2,3]"],
                                 text=True, capture_output=True, check=True, timeout=30)
            self.assertEqual(run.stdout, "6\n")
            self.assertEqual(run.stderr, "inspect\n" * 3)
            # A matching method name by itself does not establish a standard consumer.
            (path.parent / "custom.sq").write_text(
                'import * as ar from "std/array"\n'
                'pub func filter f -> xs => ar.filter f xs\n')
            path.write_text('import * as ar from "./custom"\n'
                            'io total (xs: #[U32]): U32 => (ar.filter (func x => x > 10) xs).length\n')
            cli("build", "--no-cache", path, path.with_suffix(".wasm"))
            self.assertEqual(self.findings(path), [])

    def test_consumers_manual_recheck(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            source = ('import * as pipe from "std/iter"\n'
                      'io main (xs: #[U32]): U32 =>\n'
                      '  return xs |> pipe.map (func x => x + 3u32) |> pipe.collect_array |> pipe.sum\n')
            path.write_text(source)
            hint, = self.findings(path)
            self.assertEqual(hint["code"], "PIPELINE_MATERIALIZATION")
            args = ["[]", "[1]", "[7,11,13]", "[4294967295,1]"]
            before = [cli("run", path, "main", arg) for arg in args]
            path.write_bytes(source.encode()[:hint["start"]] + source.encode()[hint["end"]:])
            cli("check", path)
            self.assertEqual(self.findings(path), [])
            self.assertEqual([cli("run", path, "main", arg) for arg in args], before)

    def test_materialization_counterexamples(self):
        src = """import * as iter from "std/iter"
import * as array from "std/array"

io moving (xs: own #[U32]): U32 => xs.clone.length
io escaped (xs: &[U32]): #[U32] => xs.to_array
io mutate (xs: &[U32]): U32 =>
  let ys = xs.to_array
  if ys.length == 0: return 0
  ys[0] := 42
  return ys[0]

io filtered (xs: #[U32]): U32 => iter.count (iter.filter (>= 4) xs)
io pipeline (xs: #[U32]): U32 => iter.take 2 xs |> iter.count
io subset (xs: #[U32]): U32 => iter.count &xs[..]
io changed (xs: #[U32]): U32 => #[x + 1 | x <- xs].length
io guarded (xs: #[U32]): U32 => #[x | x <- xs, if x > 0].length
io partial (n: U32): U32 => iter.count (1..n)
io computed (n: U32): U32 => iter.count (0..(n + 1))
io distinct (xs: #[U32]): U32 => iter.sum xs + iter.product xs
io already_cached (xs: #[U32]): U32 =>
  let s = array.sum &xs[..]
  return s + s
io different (xs: #[U32]): U32 =>
  if xs.length == 0: return 0
  return array.sum &xs[..] + array.sum &xs[1..]

io nonliteral (n: U32): U32 => (Array.create n n).length
io trap (n: U32): U32 => (Array.create n (123u32 / n)).length
io scalar_read (n: U32): U32 =>
  if n == 0: return 0
  return (Array.create n 7u32)[0]

io more_than_one (xs: #[U32]): #[U32] =>
  let buf: #[U32] = #[]
  for x in xs:
    buf := self.concat #[x, x]
  return buf

io prepend (xs: #[U32]): #[U32] =>
  let buf: #[U32] = #[]
  for x in xs:
    buf := @array.concat #[x] self
  return buf

io parallel (xs: #[U32]): U32 =>
  let items = @par_spark #[i | i <- 0..xs.length]
  return items.length + iter.count xs
io dead (n: U32): U32 =>
  if false: return (Array.create n 0u8).length
  return n
"""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / "main.sq"
            path.write_text(src)
            cli("build", "--no-cache", path, root / "negatives.wasm")
            self.assertEqual(self.findings(path), [])
            # Deliberately similar names and costs in a different module.
            (root / "custom.sq").write_text("""pub func count (xs: #[U32]): U32 =>
  let total = 0u32
  for x in xs:
    if x > 10: total := self + 1
  return total
pub func sum (xs: #[U32]): U32 =>
  let total = 0u32
  for x in xs:
    total := self + x * 2
  return total
pub func collect_array (xs: #[U32]): #[U32] => @copy xs
""")
            path.write_text("""import * as iter from "./custom"
io foreign_count (xs: #[U32]): U32 => iter.count xs
io foreign_scan (xs: #[U32]): U32 => iter.sum xs + iter.sum xs
io foreign_build (xs: #[U32]): U32 => (iter.collect_array xs).length
""")
            cli("build", "--no-cache", path, root / "custom.wasm")
            self.assertEqual(self.findings(path), [])

    def test_generated_ranges_in_real_programs(self):
        fixtures = ROOT / "compiler-goose/tests/fixtures"
        programs = {
            ROOT / "benchmarks/iterators/collect.sq":
                ["array", "typed", "typed_nested", "typed_map", "via_helper", "array_tail"],
            fixtures / "stream_append.sq": ["mapped", "stopped", "filtered"],
            fixtures / "stream_bounds.sq": ["typed"],
            fixtures / "stream_collect.sq": ["nested", "captured"],
        }
        with tempfile.TemporaryDirectory() as tmp:
            for src, names in programs.items():
                with self.subTest(src=src):
                    path = Path(tmp) / src.name
                    data = src.read_bytes()
                    path.write_bytes(data)
                    before, after = Path(tmp) / "before.wasm", Path(tmp) / "after.wasm"
                    cli("build", "--no-cache", path, before)
                    hints = [d for d in self.findings(path) if d["code"] == "GENERATED_RANGE"]
                    self.assertEqual([re.findall(rb"^io (\w+) ", data[:d["start"]], re.M)[-1].decode()
                                      for d in hints], names)
                    for d in reversed(hints):
                        self.assertEqual(data[d["start"]:d["end"]], b"@array.generate n (func i => i)")
                        self.assertIn("(0..n)", d["message"])
                        data = data[:d["start"]] + b"(0..n)" + data[d["end"]:]
                    path.write_bytes(data)
                    cli("build", "--no-cache", path, after)
                    self.assertFalse(any(d["code"] == "GENERATED_RANGE" for d in self.findings(path)))
                    for name in names:
                        for n in ("0", "1", "7", "42", "270"):
                            self.assertEqual(cli("run", before, name, n), cli("run", after, name, n), (name, n))

    def test_cost_hints_survive_format_simplify_and_fix_all(self):
        fixtures = ROOT / "compiler-goose/tests/fixtures"
        sources = [self.fixture, self.fixture.with_name("materialization.sq"),
                   self.fixture.with_name("consumers.sq"), ROOT / "benchmarks/iterators/collect.sq",
                   *(fixtures / (name + ".sq") for name in
                     ("buffer_access", "stream_append", "stream_bounds", "stream_collect"))]
        with tempfile.TemporaryDirectory() as tmp:
            for src in sources:
                with self.subTest(src=src):
                    path = Path(tmp) / src.name
                    path.write_bytes(src.read_bytes())
                    expected = [d["code"] for d in self.findings(path)]
                    self.assertTrue(expected)
                    cli("fmt", path)
                    cli("lint", "--simplify", path)
                    fixed, _ = fix_all(path, path.read_text())
                    path.write_text(fixed)
                    cli("fmt", path)
                    cli("check", path)
                    self.assertEqual([d["code"] for d in self.findings(path)], expected)
                    self.assertEqual(fix_all(path, path.read_text())[1], 0)

    def test_generated_range_keeps_ownership_and_evaluation(self):
        src = """import * as it from "std/iter"
io escaped (n: U32): #[U32] =>
  let xs = @array.generate n (func i => i)
  return xs
io mutate (n: U32): U32 =>
  let xs = @array.generate n (func i => i)
  if n > 0: xs[0] := 99
  return it.sum xs
io shifted (n: U32): U32 =>
  let xs = @array.generate n (func i => i + 1)
  let sum = 0u32
  for x in xs:
    sum := self + x
  return sum
io repeated (n: U32): U32 =>
  let xs = @array.generate n (func i => i)
  let sum = 0u32
  for x in xs:
    sum := self + x
  return sum + xs.length
io view (n: U32): U32 =>
  let xs = @array.generate n (func i => i)
  return it.sum &xs[..]
io parallel (n: U32): U32 =>
  let xs = @array.generate n (func i => i)
  let items = @par_spark #[i | i <- 0..n]
  let sum = 0u32
  for x in xs:
    sum := self + x
  return sum + items.length
func generic xs => [x | x <- xs]
io unknown (n: U32): U32 =>
  let xs = @array.generate n (func i => i)
  return generic xs |> it.sum
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text(src)
            cli("build", "--no-cache", path, path.with_suffix(".wasm"))
            self.assertEqual(self.findings(path), [])
            loop = """io sum (n: U32): U32 =>
  let xs = @array.generate n (func i => i)
  let total = 0u32
  for x in xs:
    total := self + x
  return total
"""
            fixed, edits = fix_all(path, loop)
            self.assertEqual((fixed, edits), (loop.replace("func i => i", "identity"), 1))
            path.write_text(fixed)
            self.assertEqual(cli("run", path, "sum", "4"), "6\n")
            hint, = self.findings(path)
            self.assertEqual(hint["code"], "GENERATED_RANGE")
            self.assertEqual(fix_all(path, fixed), (fixed, 0))
            siblings = """io more (xs: #[U32]): #[U32] => @array.generate xs.length (identity)
io longer (n: U32): #[U32] => @array.generate ((n + 1) * 2) identity
"""
            path.write_text(fixed + siblings)
            self.assertEqual([d["code"] for d in self.findings(path)], ["GENERATED_RANGE"])
            override = "func identity (x: U32): U32 => x + 1\n"
            path.with_name("helpers.sq").write_text("pub " + override)
            for decl in (override, 'import { identity } from "./helpers"\n'):
                path.write_text(decl + fixed + siblings)
                self.assertEqual(cli("run", path, "sum", "4"), "10\n")
                self.assertEqual(self.findings(path), [])

    def test_materialization_in_compiler_fixture(self):
        fixtures = ROOT / "compiler-goose/tests/fixtures"
        path = fixtures / "buffer_access.sq"
        item, = self.findings(path)
        self.assertEqual(item["code"], "ARRAY_FILL_SIZE")
        self.assertEqual(path.read_bytes()[item["start"]:item["end"]],
                         b"(@array.fill (1 + (i & 1)) 0u8).length")
        self.assertIn("inside a loop", item["message"])
        self.assertEqual(self.findings(fixtures / "stream_methods/main.sq"), [])

    def test_unsaved_hints_without_edits(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            direct = "io size (xs: &[U32]): U32 => xs.length\n"
            path.write_text(direct)
            src = direct.replace("xs.length", "xs.to_array.length")
            replies = editor_session({path.as_uri(): src}, {
                "probe": ("diagnostic", 0, 0, {"identifier": "squid-performance"}),
                "fix": ("codeAction", 0, 30, {"context": {"only": ["quickfix", "source.fixAll"]},
                        "range": {"start": {"line": 0, "character": 0},
                                  "end": {"line": 0, "character": 48}}}),
            })
            item, = replies["probe"]["items"]
            self.assertEqual(item["code"], "VIEW_MATERIALIZATION")
            self.assertEqual(item["range"]["start"]["character"], src.index("xs.to_array"))
            self.assertEqual(item["severity"], 4)
            self.assertEqual(replies["fix"], [])
            self.assertEqual(path.read_text(), direct)
            self.assertEqual(self.findings(path), [])

    def test_materialization_manual_recheck(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            src = ("import * as seq from \"std/iter\"\n"
                   "io check (xs: #[U32]): U32 =>\n"
                   "  return seq.count xs + (Array.create xs.length 0u32).length\n")
            path.write_text(src)
            self.assertEqual([d["code"] for d in self.findings(path)],
                             ["ITER_COUNT_LENGTH", "ARRAY_FILL_SIZE"])
            args = ["[]", "[1]", "[7,11,13]"]
            outputs = [cli("run", path, "check", arg) for arg in args]
            path.write_text(src.replace("seq.count xs", "xs.length")
                            .replace("(Array.create xs.length 0u32).length", "xs.length"))
            cli("check", path)
            self.assertEqual(self.findings(path), [])
            self.assertEqual(outputs, [cli("run", path, "check", arg) for arg in args])

    def test_explicit_views_and_reductions(self):
        src = """import * as it from "std/iter"
import * as lib from "std/array"
io tail (xs: #[U32]): U32 =>
  if xs.length == 0: return 0
  let total = 0u32
  for x in (&xs[1..]).to_array:
    total := self + x
  return total
io size (xs: #[U32]): U32 => (Array.collect xs).length
io array_copy (xs: #[U32]): U32 => (Array.clone xs).length
io full (xs: #[U32]): U32 => (Array.slice xs 0 xs.length).length
io repeated (xs: #[U32]): U32 => lib.sum &xs[..] - lib.sum &xs[..]
io count (n: U32): U32 => (0..n) |> it.count
io product (xs: #[U32]): U32 =>
  let total = 0u32
  for x in xs:
    total := self + it.product xs + x
  return total
io append (xs: #[U32]): #[U32] =>
  let buf: #[U32] = #[]
  for x in xs:
    buf := @array.concat self #[x]
  return buf
io doubled (xs: #[U32]): U32 => (@array.concat xs xs).length
io fixed (): U32 => (@array.fill 1024 0u32).length
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text(src)
            results = self.findings(path)
            self.assertEqual([d["code"] for d in results], [
                "VIEW_MATERIALIZATION", "IDENTITY_ARRAY_BUILD", "BORROWED_ARRAY_COPY",
                "FULL_SLICE_READ", "DUPLICATE_ARRAY_SCAN", "ITER_COUNT_LENGTH",
                "REPEATED_ARRAY_SCAN", "LOOP_CONCAT_APPEND", "CONCAT_LENGTH", "ARRAY_FILL_SIZE",
            ])
            self.assertIn("(&xs[1..])", results[0]["message"])

    def test_nonstandard_library(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "squid.json").write_text(json.dumps({
                "dependencies": {"std": {"path": "local"}},
                "settings": {"runtimeIndexChecks": True},
            }))
            lib = root / "local"
            lib.mkdir()
            shutil.copyfile(ROOT / "std/prelude.sq", lib / "prelude.sq")
            (lib / "iter.sq").write_text("""pub func count (xs: #[U32]): U32 =>
  let odd = 0u32
  for x in xs:
    odd := self + (x & 1)
  return odd
""")
            path = root / "main.sq"
            path.write_text('import * as seq from "std/iter"\nio f (xs: #[U32]): U32 => seq.count xs\n')
            self.assertEqual(cli("run", path, "f", "[1,2,2]"), "1\n")
            self.assertEqual(self.findings(path), [])
            # A project may also give an array a nonstandard length helper.
            prelude = lib / "prelude.sq"
            prelude.write_text(prelude.read_text().replace(
                "pub func Array.length (values: #[a]): U32 => @array.length values",
                "pub func Array.length (values: #[a]): U32 => 0u32"))
            src = "io selected (xs: #[U32]): U32 => (&xs[0..xs.length]).length\n"
            path.write_text(src)
            self.assertEqual(cli("run", path, "selected", "[1,2,3]"), "0\n")
            self.assertEqual(self.findings(path), [])
            self.assertEqual(self.findings(path, "--entry", path), [])
            self.assertEqual(path.read_text(), src)

    def test_independent_sites_and_manual_recheck(self):
        src = """io twice (xs: #[U32]): U32 =>
  return (@copy xs).length + (@copy xs).length
io mixed (xs: #[U32]): U32 =>
  let total = (@copy xs).length
  for i in 0..xs.length:
    total := total + (@copy xs)[i]
  return total
io traverse (xs: #[U32]): U32 =>
  let tmp = @copy xs
  let total = 0
  for x in tmp:
    total := total + x
  return total
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "mixed.sq"
            path.write_text(src)
            results = self.findings(path)
            self.assertEqual([(d["line"], d["col"], d["code"]) for d in results], [
                (2, 11, "BORROWED_ARRAY_COPY"), (2, 31, "BORROWED_ARRAY_COPY"),
                (4, 16, "BORROWED_ARRAY_COPY"), (6, 23, "LOOP_ARRAY_COPY"),
                (9, 13, "BORROWED_ARRAY_COPY")])
            self.assertEqual(results, self.findings(path))
            path.write_text(src.replace("@copy xs", "xs"))
            cli("check", path)
            self.assertEqual(self.findings(path), [])

    @staticmethod
    def trace_compiler(root):
        compiler = os.getenv("SQUIDC_BIN")
        if not compiler:
            path = ROOT / "compiler-goose/build/squidc-goose"
            compiler = str(path if path.is_file() else path.with_name("squidc-goose-dev"))
        counter = root / "launches"
        requests = root / "requests"
        proxy = root / "compiler"
        proxy.write_text('#!/bin/sh\necho "$1" >> "$LAUNCHES"\n'
                         'tee "$REQUESTS" | "$REAL_SQUIDC" "$@" | tee -a "$REPLIES"\n')
        proxy.chmod(0o755)
        return counter, requests, dict(SQUIDC_BIN=str(proxy), REAL_SQUIDC=compiler,
                                       LAUNCHES=str(counter), REQUESTS=str(requests),
                                       REPLIES=str(root / 'replies'))

    @staticmethod
    def compiler_frames(path):
        with path.open("rb") as stream:
            while header := stream.read(8):
                meta = json.loads(stream.read(int.from_bytes(header[:4], "little")))
                payload = stream.read(int.from_bytes(header[4:], "little"))
                yield meta, payload

    def build_sources(self, requests):
        builds = []
        for meta, payload in self.compiler_frames(requests):
            if meta["kind"] == "build":
                self.assertEqual(meta["revision"], len(builds))
                docs = {f["path"]: payload[f["start"]:f["start"]+f["length"]].decode()
                        for f in meta["sources"]}
                self.assertEqual(len(docs), len(meta["sources"]))
                builds.append(docs)
        return builds

    @unittest.skipUnless(os.name == "posix", "uses a private artifact directory and a framing proxy")
    def test_project_lint_revalidates_each_wasm_trial(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        entry, files = loop_project(root, modules=2)
        # Exceed the small-project cutoff in a reachable file outside the overlays.
        entry.write_text("// " + "x" * 270000 + "\n" + entry.read_text())
        cache = root / "cache" / "squid-lint"
        _, requests, env = self.trace_compiler(root)
        self.enterContext(patch.dict(os.environ, XDG_CACHE_HOME=str(cache.parent), **env))

        def run(*options, hits=(False, False, False), prefix=0):
            (root / "replies").unlink(missing_ok=True)
            output = cli("lint", "--json", "--entry", entry, *options, *files)
            opening, _ = next(self.compiler_frames(requests))
            mode = "refresh" if prefix else "reuse"
            self.assertEqual(opening.get("lintCache"), None if "--no-cache" in options else mode)
            frames = [(r, b) for r, b in self.compiler_frames(root / "replies") if r["kind"] == "build"]
            if prefix:
                self.assertTrue(all(r["stats"]["artifactHit"] for r, _ in frames[:prefix]))
                self.assertEqual(frames[prefix][0]["diagnostics"][0]["code"], "lint_cache_miss")
                frames = frames[prefix + 1:]
            self.assertEqual(tuple(r["stats"].get("artifactHit", False) for r, _ in frames), hits)
            return output, [wasm for _, wasm in frames]

        expected = run("--no-cache")
        self.assertFalse(cache.exists())
        self.assertEqual(sum(d["code"] == "LITERAL_LOOP_ARRAY" for d in json.loads(expected[0])), 4)
        warm = (True, True, True)
        self.assertEqual(run(), expected)
        self.assertEqual(run(hits=warm), expected)
        self.assertEqual(cache.stat().st_mode & 0o077, 0)
        self.assertEqual(len(list(cache.iterdir())), 3)
        # A partial hit must replay the original sequence from scratch.
        # Damage the second or third image, including a failure after
        # publishing the first trial's hints into the in-memory batch.
        for i in (1, 2):
            image, = [p for p in cache.iterdir() if p.read_bytes().endswith(expected[1][i])]
            damaged = bytearray(image.read_bytes())
            damaged[-1] ^= 1
            image.write_bytes(damaged)
            self.assertEqual(run(prefix=i), expected)
            self.assertEqual(run(hits=warm), expected)
        self.assertEqual(run("--no-cache"), expected)

        # Retarget the same request to an identical file. A path decision
        # can affect subsequent relative imports even with identical bytes.
        other = root / "consumer.sq"
        entry.rename(other)
        entry.symlink_to(other.name)
        expected = run()
        self.assertEqual(run(hits=warm), expected)
        self.assertEqual(run("--no-cache"), expected)

        # Neither timestamps nor lengths establish equality. The consumer
        # and a trial document must each invalidate independently.
        previous = entry.stat()
        entry.write_text(entry.read_text().replace("n + 1", "n + 9"))
        self.assertEqual(previous.st_size, entry.stat().st_size)
        os.utime(entry, ns=(previous.st_atime_ns, previous.st_mtime_ns))
        changed = run()
        self.assertNotEqual(changed[1][0], expected[1][0])
        self.assertEqual(run(hits=warm), changed)
        files[0].write_text(files[0].read_text().replace("3, 4, 5", "3, 4, 7"))
        altered = run()
        self.assertEqual(run("--no-cache"), altered)
        self.assertEqual(run(hits=warm), altered)
        self.assertEqual(sum(d["code"] == "LITERAL_LOOP_ARRAY" for d in json.loads(altered[0])), 3)
        for path in cache.iterdir():
            path.write_bytes(b"partial manifest")
        self.assertEqual(run(), altered)
        cache.chmod(0o755)
        self.assertEqual(run(), altered)
        cache.chmod(0o700)
        entry.write_text("io mix (n: U32): U32 => n\n")
        self.assertEqual(self.findings(files[0], "--entry", entry, *files[1:]), [])

    @unittest.skipUnless(os.name == "posix", "uses a private artifact directory")
    def test_performance_cache_excludes_unsaved_text(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        entry, files = loop_project(root, modules=2)
        entry.write_text("// " + "x" * 270000 + "\n" + entry.read_text())
        cache = root / "cache" / "squid-lint"
        self.enterContext(patch.dict(os.environ, XDG_CACHE_HOME=str(cache.parent)))
        options = {"identifier": "squid-performance", "squidEntryUri": entry.as_uri()}
        doc = files[0]

        def pull(text):
            response = editor_session({doc.as_uri(): text}, {"cost": ("diagnostic", 0, 0, options)})
            return response["cost"]["items"]

        saved = doc.read_text()
        changed = "// unsaved\n" + saved
        dirty = pull(changed)
        self.assertFalse(cache.exists())
        items = pull(saved)
        self.assertEqual([d["code"] for d in items], ["LITERAL_LOOP_ARRAY"] * 2)
        self.assertEqual([d["range"]["start"]["line"] for d in dirty],
                         [d["range"]["start"]["line"] + 1 for d in items])
        self.assertEqual(len(list(cache.iterdir())), 3)
        project = cli("lint", "--json", "--entry", entry, *files)
        self.assertEqual(len(list(cache.iterdir())), 6)
        original = {p: p.read_bytes() for p in cache.iterdir()}
        self.assertEqual(pull(saved), items)
        self.assertEqual(cli("lint", "--json", "--entry", entry, *files), project)
        self.assertEqual(pull(changed), dirty)
        self.assertEqual({p: p.read_bytes() for p in cache.iterdir()}, original)

    @unittest.skipUnless(os.name == "posix", "uses a compiler launch counter")
    def test_project_shares_baseline_and_isolates_each_loop(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            entry, files = loop_project(root)
            opts = ("--entry", entry)
            expected = [d for path in files for d in self.findings(path, *opts)]
            self.assertEqual([(d["code"], d["line"]) for d in expected],
                             [("LITERAL_LOOP_ARRAY", line) for line in (4, 6)] * 4)
            self.assertEqual(self.findings(files[0], *opts, files[0]), expected[:2] * 2)
            alias = str(files[0].parent) + "/./" + files[0].name
            repeated = self.findings(alias, *opts, files[0], files[1])
            self.assertEqual([(d["file"], d["line"]) for d in repeated],
                             [(name, line) for name in sorted([alias, str(files[0]), str(files[1])])
                              for line in (4, 6)])
            counter, requests, env = self.trace_compiler(root)
            with patch.dict(os.environ, **env):
                self.assertEqual(self.findings(files[0], *opts, *reversed(files[1:])), expected)
            self.assertEqual(counter.read_text().splitlines(), ["serve-project"])
            builds = self.build_sources(requests)
            self.assertEqual(len(builds), 3)  # Original, then one edit per helper per round.
            self.assertEqual(builds[0], {str(f): f.read_text() for f in files})
            for path, original in builds[0].items():
                versions = [b[path] for b in builds[1:]]
                self.assertCountEqual([v.count("#[") for v in versions], [1, 1])
                self.assertEqual(sum("squid_lint_pair_step" in v for v in versions), 1)
                self.assertEqual(sum("3..6" in v for v in versions), 1)
                self.assertEqual(Path(path).read_text(), original)
            # Changing reachability between invocations must invalidate all evidence.
            entry.write_text("io mix (n: U32): U32 => n\n")
            self.assertEqual(self.findings(root, *opts), [])

    def test_unstable_group_keeps_other_modules_findings(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _, files = loop_project(root, small=True)
            small = files[2].read_text()
            entry, files = loop_project(root)
            files[2].write_text(small)
            opts = ("--entry", entry)
            expected = [d for path in files for d in self.findings(path, *opts)]
            self.assertEqual(len(expected), 6)
            self.assertFalse(any(d["file"] == str(files[2]) for d in expected))
            self.assertEqual(self.findings(files[0], *opts, *files[1:]), expected)

    def test_replayed_helper_cannot_mask_changed_inlining(self):
        # The shorter helper disappears from a fresh build. Replaying only
        # its edited body can retain it and suggest a spurious isolated win.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            entry, files = loop_project(root, small=True)
            opts = ("--entry", entry)
            self.assertEqual(self.findings(files[0], *opts, *files[1:]), [])
            for path in files:
                with self.subTest(path=path):
                    self.assertEqual(self.findings(path, *opts), [])
                    pull = editor_session({path.as_uri(): path.read_text()}, {
                        "perf": ("diagnostic", 0, 0, {"identifier": "squid-performance",
                                                      "squidEntryUri": entry.as_uri()}),
                    })["perf"]
                    self.assertEqual(pull["items"], [])

    @unittest.skipUnless(os.name == "posix", "uses a compiler launch counter")
    def test_one_session_per_matching_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            counter, requests, env = self.trace_compiler(root)
            app = root / "main.sq"
            app.write_text("io x (xs: #[U32]): U32 => (@copy xs).length + xs.copy.length\n"
                           "io first (xs: #[U32]): U32 => xs.clone.length\n"
                           "io second (n: U32): U32 => (Array.create n 7u32).length\n")
            clean = root / "clean.sq"
            clean.write_text("io y (xs: #[U32]): U32 => xs.length\n")
            with patch.dict(os.environ, **env):
                self.assertEqual(self.findings(root, "--no-performance"), [])
                self.assertFalse(counter.exists())
                self.assertEqual(len(self.findings(root)), 4)
                self.assertEqual(counter.read_text().splitlines(), ["serve-project"])
            builds = [b[str(app)] for b in self.build_sources(requests)]
            src = app.read_text()
            self.assertEqual(builds, [
                src, src.replace("@copy xs", "xs"), src.replace("xs.copy", "xs"),
                src.replace("xs.clone", "xs").replace("(Array.create n 7u32).length", "n"),
            ])

    @unittest.skipUnless(os.name == "posix", "uses a compiler launch counter")
    def test_batch_forwards_only_single_use_helpers(self):
        src = """func first (xs: #[U32]): U32 => (@copy xs).length
func second (n: U32): U32 => (Array.create n 7u32).length
func shared (xs: #[U32]): U32 => xs.clone.length
io a (xs: #[U32]): U32 => first xs
io b (n: U32): U32 => second n
io c (xs: #[U32]): U32 => shared xs
io d (xs: #[U32]): U32 => shared xs + 1
"""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / "main.sq"
            path.write_text(src)
            counter, requests, env = self.trace_compiler(root)
            with patch.dict(os.environ, **env):
                findings = self.findings(path)
            self.assertEqual([d["line"] for d in findings], [1, 2, 3])
            self.assertEqual(counter.read_text().splitlines(), ["serve-project"])
            builds = [b[str(path)] for b in self.build_sources(requests)]
            self.assertEqual(builds, [src, src.replace("xs.clone", "xs"),
                                      src.replace("(@copy xs)", "(xs)").replace("(Array.create n 7u32).length", "n")])

    def test_group_rejection_retries_each_original_site(self):
        src = """io before (xs: #[U32]): U32 => xs.clone.length
io needs_owner (xs: &[U32]): U32 =>
  let ys: #[U32] = xs.to_array
  return ys.length
io after (n: U32): U32 => (Array.create n 7u32).length
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text(src)
            cli("check", path)
            results = self.findings(path)
            self.assertEqual([(d["line"], d["code"]) for d in results],
                             [(1, "BORROWED_ARRAY_COPY"), (5, "ARRAY_FILL_SIZE")])
            # Replacing the middle expression really does fail to type-check.
            path.write_text(src.replace("xs.to_array", "xs"))
            cli("check", path, status=1)

    def test_simplify_keeps_allocations_and_rechecks_scalars(self):
        src = """io value (xs: #[U32]): U32 =>
  let tmp = @copy (@copy xs)
  let more = @copy #[1, 2]
  let n = @copy 5
  return tmp.length + more.length + n
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "literal.sq"
            path.write_text(src)
            before = cli("run", path, "value", "[1,2,3]")
            cli("lint", "--simplify", path)
            self.assertEqual(path.read_text(), src.replace("@copy 5", "5"))
            cli("check", path)
            self.assertEqual(cli("run", path, "value", "[1,2,3]"), before)

    def test_counterexamples(self):
        # The owned argument may be moved at its last read. A mutated
        # snapshot, an escaped owner and a partial slice need distinct storage.
        src = """io owned (xs: own #[U32]): U32 =>
  return (@copy xs).length
io written (xs: #[U32]): U32 =>
  let tmp = @copy xs
  if tmp.length > 0:
    tmp[0] := 1
  return tmp.length
io escaped (xs: #[U32]): #[U32] =>
  return @copy xs
io prefix (xs: #[U32]): U32 =>
  if xs.length == 0:
    return 0
  return (@array.slice xs 0 1).length
func size (xs: #[U32]): U32 => xs.length
io cheap (xs: #[U32]): U32 =>
  let total = 0
  for x in xs:
    total := total + size xs + x
  return total
func unrelated (xs: #[U32]): U32 =>
  let ys = #[xs.length, xs.length + 1]
  let total = 0
  for y in ys:
    total := total + y
  return total
io other_input (xs: #[U32]): U32 =>
  let total = 0
  for x in xs:
    total := total + unrelated xs + x
  return total
io parallel (xs: #[U32]): U32 =>
  let nums = @par_spark #[i | i <- 0..xs.length]
  return nums.length + (@copy xs).length
io dynamic (xs: #[U32]): U32 =>
  let total = 0
  for x in @array.slice xs 0 (xs.length / 2):
    total := total + x
  return total
io dead (xs: #[U32]): U32 =>
  if false:
    return (@copy xs).length
  return 0
io scalar (v: U32): U32 =>
  return @copy v
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "other.sq"
            path.write_text(src)
            cli("build", "--no-cache", path, path.with_suffix(".wasm"))
            self.assertEqual(self.findings(path), [])
            for body in ["return (@copy xs).length + undefined_name",
                         "return (@copy xs).length + true", "return (@copy xs).length +"]:
                path.write_text("io bad (xs: #[U32]): U32 =>\n  " + body + "\n")
                self.assertEqual(self.findings(path), [])

    def test_unsaved_performance_pull(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text("io size (xs: #[U32]): U32 => xs.length\n")
            buffer = "io size (xs: #[U32]): U32 =>\n  return (@copy xs).length\n"
            replies = editor_session({path.as_uri(): buffer}, {
                "probe": ("diagnostic", 0, 0, {"identifier": "squid-performance"}),
            })
            item, = replies["probe"]["items"]
            self.assertEqual(item["code"], "BORROWED_ARRAY_COPY")
            self.assertEqual(item["range"]["start"], {"line": 1, "character": 10})
            self.assertEqual(item["severity"], 4)
            self.assertNotIn("@copy", path.read_text())

    def test_manual_recheck_and_cli_equivalence(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "probe.sq"
            path.write_text("io size (xs: #[U8]): U32 =>\n  return (@copy xs).length\n")
            self.assertEqual(len(self.findings(path)), 1)
            inputs = ["[]", "[255]", "[0,2,4,255]"]
            actual = [cli("run", path, "size", arg) for arg in inputs]
            path.write_text(path.read_text().replace("(@copy xs)", "xs"))
            cli("check", path)
            self.assertEqual(self.findings(path), [])
            self.assertEqual(actual, [cli("run", path, "size", arg) for arg in inputs])

    def test_helpers_match_every_export_control(self):
        # The public wrappers belong to the test fixtures, never the linter.
        found = []
        with tempfile.TemporaryDirectory() as tmp:
            for fixture in ("performance", "materialization", "consumers", "queries"):
                path = self.fixture.with_name(fixture + ".sq")
                text = path.read_text().replace("io const clone_length = func", "io clone_length")
                wrappers = []

                def make_helper(m):
                    name, arg, ty, result = m.groups()
                    wrappers.append(f"io test_{name} ({arg}: {ty}): {result} => {name} {arg}")
                    return "func " + m[0][3:]

                converted = re.sub(r"^io (\w+) \((\w+): ([^)]*)\): ([^=]+) =>", make_helper,
                                   text, flags=re.M)
                self.assertNotRegex(converted, r"(?m)^io ")
                target = Path(tmp) / path.name
                target.write_text(converted + "\n" + "\n".join(wrappers) + "\n")
                cli("check", target)
                original = [(d["code"], d["line"]) for d in self.findings(path)]
                helper = self.findings(target)
                self.assertEqual([(d["code"], d["line"]) for d in helper], original)
                self.assertTrue(all(d["message"].startswith("In ") for d in helper))
                found += original
        self.assertEqual(len(found), 54)
        self.assertEqual({code for code, _ in found}, self.codes - {"LITERAL_LOOP_ARRAY"})

    def test_helpers_need_a_real_reachable_consumer(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "lib.sq"
            for visibility in ("", "pub "):
                body = visibility + "func length_of (xs: #[U32]): U32 => (@copy xs).length\n"
                for tail in ("", "io unrelated (xs: #[U32]): U32 => xs.length\n",
                             "io broken (xs: #[U32]): U32 => length_of false\n"):
                    path.write_text(body + tail)
                    self.assertEqual(self.findings(path), [])
                path.write_text(body + "io main (ys: #[U32]): U32 => length_of ys\n")
                item, = self.findings(path, "--deny-warnings")
                self.assertEqual(item["code"], "BORROWED_ARRAY_COPY")
                self.assertIn("In length_of,", item["message"])
                self.assertEqual(self.findings(path, "--no-performance"), [])
                self.assertEqual(self.findings(path, "--entry", str(path.parent) + "/./lib.sq"), [item])
                self.assertEqual(fix_all(path, path.read_text())[1], 0)
                path.write_text(path.read_text().replace("(@copy xs)", "xs"))
                cli("check", path)
                self.assertEqual(self.findings(path), [])

    def test_helpers_across_files_with_unsaved_buffer(self):
        with tempfile.TemporaryDirectory() as tmp:
            path, main = Path(tmp) / "ops.sq", Path(tmp) / "entry point.sq"
            src = "// 🦑\npub func size (xs: #[U32]): U32 => (@copy xs).length\n"
            path.write_text(src)
            main.write_text('import * as ops from "./ops"\nio main (xs: #[U32]): U32 => ops.size xs\n')
            cli("check", main)
            self.assertEqual(self.findings(path), [])
            item, = self.findings(path, "--entry", main)
            self.assertEqual(item["code"], "BORROWED_ARRAY_COPY")
            self.assertEqual(self.findings(path, "--no-performance", "--entry", main), [])
            path.write_text(src.replace("(@copy xs)", "xs"))
            self.assertEqual(self.findings(path, "--entry", main), [])
            options = {"identifier": "squid-performance", "squidEntryUri": main.as_uri()}
            requests = {"cost": ("diagnostic", 0, 0, options)}
            replies = editor_session({path.as_uri(): src}, {
                **requests, "ordinary": ("diagnostic", 0, 0, {"identifier": "squid-performance"}),
                "edits": ("codeAction", 1, 38, {"context": {"only": ["quickfix", "source.fixAll"]},
                          "range": {"start": {"line": 1, "character": 0},
                                    "end": {"line": 1, "character": 52}}}),
                "bad": ("diagnostic", 0, 0, {**options, "squidEntryUri": "https://example.invalid/a.sq"}),
            })
            finding, = replies["cost"]["items"]
            self.assertEqual((finding["code"], finding["message"], finding["severity"]),
                             (item["code"], item["message"], 4))
            self.assertEqual(finding["range"]["start"], {"line": 1, "character": item["col"] - 1})
            self.assertEqual(replies["edits"], [])
            self.assertEqual(replies["ordinary"]["items"], [])
            self.assertEqual(replies["bad"]["code"], -32602)
            both = editor_session({path.as_uri(): src, main.as_uri(): main.read_text()}, requests)
            self.assertEqual(both["cost"]["items"], [])
            self.assertNotIn("@copy", path.read_text())

    def test_helper_test_entries_respect_fixture_directives(self):
        source = """import * as test from "std/test"

func read_sum (xs: #[U32]): U32 =>
  let t = 0
  for x in @copy xs:
    t := t + x
  for x in #[0, 1, 2]:
    t := t + x
  return t

@[test.suite]
test "sum":
  use test.eq "two elements" 10u32 (read_sum #[3, 4])
  return ()
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "test.sq"
            path.write_text(source)
            cli("test", path)
            self.assertEqual([d["code"] for d in self.findings(path)],
                             ["BORROWED_ARRAY_COPY", "LITERAL_LOOP_ARRAY"])
            for directive in ("flags: --runtime-index-checks", "rejects: type", "prelude: none"):
                path.write_text("// " + directive + "\n" + source)
                self.assertEqual(self.findings(path), [])

    def test_helper_rejects_ambiguous_names_and_unreachable_imports(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            main = root / "main.sq"
            src = """pub func total (xs: #[U32]): U32 =>
  let v = 0
  for x in @copy xs:
    v := v + x
  return v
"""
            for n in ("left", "right"):
                (root / f"{n}.sq").write_text(src.replace("v + x", "v + x * 2" if n == "right" else "v + x"))
            main.write_text('import * as a from "./left"\nimport * as b from "./right"\n'
                            'io run (xs: #[U32]): U32 => a.total xs + b.total xs\n')
            cli("check", main)
            self.assertEqual(self.findings(root / "left.sq", "--entry", main), [])
            main.write_text('import * as a from "./left"\nio run (xs: #[U32]): U32 => a.total xs\n')
            self.assertEqual(self.findings(root / "right.sq", "--entry", main), [])
            self.assertEqual(len(self.findings(root / "left.sq", "--entry", main)), 1)

    def test_helper_entry_options_and_data_only_project(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            leaf, main = root / "lib.sq", root / "main.sq"
            leaf.write_text("pub func size (xs: #[U32]): U32 => (@copy xs).length\n")
            main.write_text('import * as a from "app/lib"\nio run (xs: #[U32]): U32 => a.size xs\n')
            for args in (["--entry"], ["--entry", root], ["--entry", root / "missing.sq", leaf],
                         ["--entry", main, "--entry", main, leaf]):
                cli("lint", *args, status=2)
            cli("fmt", "--entry", main, leaf, status=2)
            settings = {"imports": {"app/": "."}, "runtimeIndexChecks": True,
                        "nativeAssets": {"roots": ["."], "imports": []}}
            manifest = root / "pen.json"

            def write(data):
                manifest.write_text(json.dumps({
                    "compiler": {"plugin": "squid", "settings": data},
                    "plugins": {"squid": {"run": {"squidc": "definitely-missing"}}},
                }))

            write(settings)
            result, = self.findings(leaf, "--entry", main)
            self.assertIn("In size,", result["message"])
            for bad in ({"std": "foreign"}, {"runtimeIndexChecks": "true"}, {"parallelDispatch": True},
                        {"inferenceBudget": -1}, {"unknownLowering": True}, {"imports": {"std/": "."}},
                        {"nativeAssets": {"imports": {}}}, {"storage": {"temporaryBytes": "large"}}):
                write({**settings, **bad})
                self.assertEqual(self.findings(leaf, "--entry", main), [], bad)
            manifest.write_text("{")
            self.assertEqual(self.findings(leaf, "--entry", main), [])

    @unittest.skipUnless(os.name == "posix", "requires file symlinks")
    def test_helper_sdk_path_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / "example.sq"
            path.write_text("func size (xs: #[U32]): U32 => (@copy xs).length\n"
                            "io run (xs: #[U32]): U32 => size xs\n")
            sdk = Path(os.environ.get("SQUID_HOME", ROOT))
            (root / "link").symlink_to(sdk, target_is_directory=True)
            manifest = root / "squid.json"
            manifest.write_text(json.dumps({"dependencies": {"std": {"path": "link"}}}))
            self.assertEqual(len(self.findings(path)), 1)
            (root / "other").mkdir()
            (root / "other" / "prelude.sq").symlink_to(sdk / "std/prelude.sq")
            manifest.write_text(json.dumps({"dependencies": {"std": {"path": "other"}}}))
            self.assertEqual(self.findings(path), [])
            manifest.write_text(json.dumps({"prelude": "none"}))
            self.assertEqual(self.findings(path), [])

    def test_helper_with_declared_text_asset(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            leaf, main = root / "lib.sq", root / "main.sq"
            leaf.write_text("pub func size (xs: #[U32]): U32 => (@copy xs).length\n")
            main.write_text('import { text } from "./note.txt"\nimport * as a from "./lib"\n'
                            'io run (xs: #[U32]): U32 => a.size xs\nio note (): U32 => text.label.length\n')
            settings = {"nativeAssets": {"roots": ["."], "imports": [
                {"module": "note.txt.sq", "path": "note.txt", "kind": "text"}]}}
            (root / "pen.json").write_text(json.dumps({"compiler": {"plugin": "squid", "settings": settings}}))
            self.assertEqual(self.findings(leaf, "--entry", main), [])
            (root / "note.txt").write_text('{"label":"Squid"}')
            self.assertEqual([d["code"] for d in self.findings(leaf, "--entry", main)],
                             ["BORROWED_ARRAY_COPY"])
            self.assertFalse((root / "note.txt.sq").exists())

    def test_literal_in_an_importing_module_and_parallel_abstention(self):
        text = """io serial (n: U32): U32 =>
  let t = n
  for i in #[(-1.0), 1.0]:
    t := t + (if i < 0.0 then 1 else n)
  return t

func parallel (n: U32): U32 =>
  let t = n
  let items = @par_spark #[i | i <- 0..n]
  for i in #[2, 3, 4]:
    t := t + i
  return t + items.length

io concurrent (n: U32): U32 => parallel n
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "mixed.sq"
            path.write_text(text)
            cli("check", path)
            self.assertEqual([(h["code"], h["line"]) for h in self.findings(path)],
                             [("LITERAL_LOOP_ARRAY", 3)])
            path.write_text("// flags: --runtime-index-checks\n" + text)
            self.assertEqual(self.findings(path), [])

    def test_literal_loop_evidence_and_recheck(self):
        original = """func samples (n: U32): U32 =>
  let t = 0
  for i in 0..n:
    for side in #[(-1.0), 1.0]:
      t := t + (if side < 0.0 then i else i + 1)
  return t

func planes (n: U32): U32 =>
  let t = 0
  for i in 0..n:
    for target in #[4, 5, 6]:
      t := t + i + target
  return t

io pair (n: U32): U32 => samples n
io count (n: U32): U32 => planes n
"""
        fixed = original.replace("for side in #[(-1.0), 1.0]:",
                                 "for j in 0..2:\n      let side = if j == 0 then (-1.0) else 1.0")
        fixed = fixed.replace("#[4, 5, 6]", "4..7")
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "samples.sq"
            path.write_text(original)
            hints = self.findings(path)
            self.assertEqual([(h["code"], h["line"]) for h in hints],
                             [("LITERAL_LOOP_ARRAY", 4), ("LITERAL_LOOP_ARRAY", 11)])
            self.assertEqual(hints, self.findings(path, "--deny-warnings"))
            self.assertEqual([original[h["start"]:h["end"]] for h in hints], ["#[(-1.0), 1.0]", "#[4, 5, 6]"])
            self.assertIn("4..7", hints[1]["message"])
            self.assertTrue(all("benchmark" in h["message"] and h["severity"] == "hint" for h in hints))
            self.assertEqual(fix_all(path, original), (original, 0))
            for text in (original, fixed):
                path.write_text(text)
                cli("check", path)
                for n in (0, 1, 7, 257):
                    self.assertEqual(cli("run", path, "pair", str(n)), f"{n*n}\n")
                    self.assertEqual(cli("run", path, "count", str(n)), f"{3*n*(n-1)//2+15*n}\n")
            self.assertEqual(self.findings(path), [])

    def test_literal_loop_close_negatives(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "cases.sq"
            for seq in ("0, 2", "2, 1", "1, 1", "0, 1, n", "n, n + 1", "4294967294, 4294967295",
                        "0, (1 + n)", "10, 11, 12, 14", "1", "1u32, 2u32"):
                body = f"""func read (n: U32): U32 =>
  let t = n
  for v in #[{seq}]:
    t := t + v
  return t
io run (n: U32): U32 => read n
"""
                path.write_text(body)
                cli("check", path)
                self.assertEqual(self.findings(path), [], seq)
            pair = """func right (n: U32): U32 =>
  let total = n
  for v in #[1.0, 1.0]:
    total := total + (if v < 0.0 then n else 1)
  return total
io run (n: U32): U32 => right n
"""
            for seq in ("1.0, 1.0", "1.0, 2.0, 3.0", "1.0, (2.0 + 1.0)"):
                path.write_text(pair.replace("1.0, 1.0", seq))
                cli("check", path)
                self.assertEqual(self.findings(path), [])
            path.write_text(pair.replace("1.0, 1.0", "1.0, 2.0").replace("let total = n",
                            "let squid_lint_pair_step = n\n  let total = squid_lint_pair_step"))
            self.assertEqual(self.findings(path), [])


class Editor(unittest.TestCase):
    def test_formatter_examples(self):
        cases = json.loads((ROOT / "tests/cli/formatter.json").read_text())
        for name, (source, expected) in cases.items():
            with self.subTest(name=name):
                self.assertEqual(cli("fmt", "--stdin", source=source), expected)
                cli("fmt", "--stdin", "--check", source=expected)


    def test_spacing(self):
        for before, after in [
            ('import { f } from "./a"\nfunc g x =>\n  return f x\nfunc h x => x',
             'import { f } from "./a"\n\nfunc g x =>\n  return f x\n\nfunc h x => x'),
            ("func f (x:U32):U32=>x+1", "func f (x: U32): U32 => x + 1"),
            ("func demo xs =>\n    let odd = [x&1|x<-xs,if x>0]\n    return odd",
             "func demo xs =>\n  let odd = [x & 1 | x <- xs, if x > 0]\n  return odd"),
            ("func f xs => produce[outer]:\n    yield[outer] xs[0]+1 // note",
             "func f xs => produce[outer]:\n  yield[outer] xs[0] + 1  // note"),
            ('func f x => $"a  {x} //"','func f x => $"a  {x} //"'),
            ("let mask=left&right\nlet total=solve &xs[..]",
             "let mask = left & right\nlet total = solve &xs[..]"),
        ]:
            with self.subTest(before=before):
                result = cli("fmt", "--stdin", source=before)
                self.assertEqual(result, after + "\n")
                cli("fmt", "--stdin", "--check", source=result)
        bad = 'func f x => "unclosed'
        self.assertEqual(cli("fmt", "--stdin", source=bad), bad)

    def test_wrapping_and_type_witnesses(self):
        params = ["(very_long_parameter_name_" + str(i) + ": U32)" for i in range(3)]
        fields = ["very_long_field_name_" + str(i) + ": 100" for i in range(4)]
        cases = [
            ("func f () =>\n  use value:U32\n  use next:U32<-42",
             "func f () =>\n  use value :U32\n  use next: U32 <- 42"),
            ("func f " + " -> ".join(params) + ": U32 =>\n  return 42",
             "func f " + "\n  -> ".join(params) + ": U32 =>\n    return 42"),
            ("let r = { " + ", ".join(fields) + " }", "let r = {\n  " + ",\n  ".join(fields) + "\n}"),
            ("@[inline] func f x => x |> g |> h", "@[inline] func f x => x\n  |> g\n  |> h"),
        ]
        for source, expected in cases:
            with self.subTest(source=source):
                result = cli("fmt", "--stdin", source=source)
                self.assertEqual(result, expected + "\n")
                cli("fmt", "--stdin", "--check", source=result)

    def test_expression_grouping(self):
        for before, after in [
            ("(a*b)+c or b and c", "(a * b) + c or b and c"),
            ("a | b & c", "a | b & c"),
            ("x << 1+2", "x << 1 + 2"),
            ("solve ((a+1) * (b+1))", "solve ((a + 1) * (b + 1))"),
            ("(x+y).to_u8", "(x + y).to_u8"),
            ("#[(+ 1),(* 3),(10 -)]", "#[(+ 1), (* 3), (10 -)]"),
            ("increment<$>$Just value", "increment <$>$Just value"),
            ("case x of\n  -10 ..= -1 => false", "case x of\n  -10..= -1 => false"),
        ]:
            with self.subTest(before=before):
                result = cli("fmt", "--stdin", source="func f x => " + before)
                self.assertEqual(result, "func f x => " + after + "\n")
                cli("fmt", "--stdin", "--check", source=result)

    def test_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "main.sq"
            src.write_text("let x=2")
            (Path(tmp) / "squid.json").write_text("{}")
            skip = Path(tmp) / "build"
            skip.mkdir()
            (skip / "bad.sq").write_text("let y=3")
            cli("fmt", tmp, "--check", status=1)
            self.assertEqual(src.read_text(), "let x=2")
            cli("fmt", tmp)
            self.assertEqual(src.read_text(), "let x = 2\n")
            self.assertEqual((skip / "bad.sq").read_text(), "let y=3")
            cli("fmt", tmp, "--check")
            cli("fmt", "--unknown", status=2)
            src.write_text("let x= + ")
            cli("fmt", src, status=1)
            self.assertEqual(src.read_text(), "let x= + ")

    def test_view_simplification_preserves_evaluations(self):
        src = """type Box is data = $Box { items: #[U32] }

func Box.values (box: Box): #[U32] =>
  @trace "values"
  return box.items.copy

io size (xs: #[U32]): U32 =>
  let box = $Box { items: xs.copy }
  return use (&box.values[0..box.values.length]).length

io copies (xs: #[U32]): U32 =>
  return (&xs.copy[0..xs.copy.length]).length

io direct (xs: #[U32]): U32 =>
  return (&xs[0..xs.length]).length
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text(src)

            def run():
                p = subprocess.run([CLI, "run", path, "size", "[1,2,3]"], capture_output=True,
                                   text=True, timeout=30, check=True)
                return p.stdout, p.stderr

            self.assertEqual(run(), ("3\n", "values\nvalues\n"))
            replies = editor_session({path.as_uri(): src}, {"all": ("codeAction", 0, 0,
                {"context": {"only": ["source.fixAll"]}, "range": {
                    "start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 0}}})})
            action, = replies["all"]
            edit, = action["edit"]["changes"][path.as_uri()]
            self.assertEqual(edit["newText"], "..")
            self.assertEqual(edit["range"]["start"]["line"], 14)
            expected = src.replace("&xs[0..xs.length]", "&xs[..]")
            self.assertEqual(json.loads(cli("lint", "--json", "--simplify", path)), [])
            self.assertEqual(path.read_text(), expected)
            cli("check", path)
            self.assertEqual(run(), ("3\n", "values\nvalues\n"))
            cli("lint", "--simplify", path)
            self.assertEqual(path.read_text(), expected)

    def test_numeric_fixes_preserve_width_and_first_class_functions(self):
        src = """io add (): U32 =>
  let x = @u8.add 220 70
  return x.to_u32

io multiply (): U32 =>
  let x = @u8.mul 200 2
  return x.to_u32

io large (): U32 =>
  let precise = F64.abs 16777217.0
  return precise.to_u32

io squared (): U32 =>
  let precise = F64.square 4097.0
  return precise.to_u32

io negate (): Bool =>
  let invert = Bool.not
  return invert true

io direct (): Bool => Bool.not true
io typed (x: F64): F64 => F64.abs x
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"

            def outputs():
                return [cli("run", path, name).strip()
                        for name in ("add", "multiply", "large", "squared", "negate", "direct")]

            path.write_text(src)
            baseline = outputs()
            self.assertEqual(baseline, ["34", "144", "16777217", "16785409", "false", "false"])
            fixed, count = fix_all(path, src)
            self.assertEqual(count, 4)
            self.assertEqual(fixed, src.replace("@u8.", "U8.").replace("Bool.not true", "not true")
                             .replace("F64.abs x", "abs x"))
            path.write_text(fixed)
            cli("check", path)
            self.assertEqual(outputs(), baseline)
            self.assertEqual(fix_all(path, fixed), (fixed, 0))

    def test_numeric_aliases_match_the_shipped_prelude(self):
        prelude = (ROOT / "std/prelude.sq").read_text()
        aliases = re.findall(r"^pub const ((?:[IUF]\d+)\.\w+) = (@\w+\.\w+)$", prelude, re.M)
        self.assertGreater(len(aliases), 250)
        src = "".join(f"const f{i} = {raw}\n" for i, (_, raw) in enumerate(aliases))
        bare = {target: name for name, target in
                re.findall(r"^pub const (\w+) = (F32\.\w+)$", prelude, re.M)}
        expected = "".join(f"const f{i} = {bare.get(name, name)}\n" for i, (name, _) in enumerate(aliases))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text(src)
            fixed, count = fix_all(path, src)
            self.assertEqual(count, len(aliases))
            self.assertEqual(fixed, expected)
            path.write_text(fixed)
            cli("check", path)
            self.assertEqual(fix_all(path, fixed), (fixed, 0))

            shadow = "func sqrt (x: F32): F32 => x\nio root (x: F32): F32 => @f32.sqrt x\n"
            path.write_text(shadow)
            fixed, edits = fix_all(path, shadow)
            self.assertEqual((fixed, edits), (shadow.replace("@f32.sqrt", "F32.sqrt"), 1))
            path.write_text(fixed)
            self.assertEqual(float(cli("run", path, "root", "9")), 3.0)

    def test_comparison_with_bool_may_have_a_non_bool_receiver(self):
        src = """type Flag is data = $Flag Bool
func Flag.eq (_: Flag) -> (_: Bool): Bool => false
func Flag.ne (_: Flag) -> (_: Bool): Bool => true
io equal (): Bool =>
  let x = $Flag true
  return x == true
io different (x: U32): Bool =>
  let flag = $Flag (x > 0)
  return flag != false
const outside = $Flag true
io captured (): Bool =>
  let f = func (outside: Bool) => true
  return outside == true
io plain (x: Bool): Bool => x == true
io local (): Bool =>
  let flag = false
  return flag == false
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text(src)
            def run():
                return [cli("run", path, *args) for args in
                        [("equal",), ("different", "1"), ("captured",), ("plain", "true"),
                         ("plain", "false"), ("local",)]]
            before = run()
            self.assertEqual(before, ["false\n", "true\n", "false\n", "true\n", "false\n", "true\n"])
            fixed, edits = fix_all(path, src)
            self.assertEqual(edits, 2)
            self.assertIn("return x == true", fixed)
            self.assertIn("return flag != false", fixed)
            self.assertIn("Bool => x\n", fixed)
            self.assertIn("return not flag", fixed)
            path.write_text(fixed)
            self.assertEqual(run(), before)
            self.assertEqual(fix_all(path, fixed), (fixed, 0))

    def test_lookalike_maybe_constructors_are_not_prelude_values(self):
        body = """io value (): U32 =>
  let x = $Just 4u32
  return case x of
    $Just value => value
    $Nothing => 58
io tag (): Bool =>
  let x = $Just 4u32
  return case x of
    $Just _ => true
    $Nothing => false
"""
        decl = "type Other is data = $Just U32 | $Nothing\n"
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            (path.parent / "other.sq").write_text("pub " + decl)
            for head in (decl, 'import { Just, Nothing } from "./other"\n'):
                with self.subTest(head=head):
                    src = head + body
                    path.write_text(src)
                    self.assertEqual(cli("run", path, "value"), "4\n")
                    self.assertEqual(cli("run", path, "tag"), "true\n")
                    self.assertNotIn("Maybe.", cli("lint", "--json", path))
                    self.assertEqual(fix_all(path, src), (src, 0))
            body = body.replace("let x =", "let x: Maybe U32 =")
            path.write_text(body)
            fixed, edits = fix_all(path, body)
            self.assertEqual(edits, 2)
            self.assertIn("Maybe.is_some x", fixed)
            self.assertIn("Maybe.unwrap_or 58 x", fixed)
            path.write_text(fixed)
            self.assertEqual(cli("run", path, "value"), "4\n")
            self.assertEqual(cli("run", path, "tag"), "true\n")

    def test_local_associated_members_override_the_prelude(self):
        src = """func U8.add (_: U8) -> (_: U8): U8 => 99
func Array.slice (xs: #[U32]) -> (_: U32) -> (_: U32): #[U32] => @copy xs
io value (): U32 =>
  let n = @u8.add 255 1
  return n.to_u32
io size (xs: #[U32]): U32 => (Array.slice xs 1 5).length
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text(src)
            self.assertEqual(cli("run", path, "value"), "0\n")
            self.assertEqual(cli("run", path, "size", "[1,2,3]"), "3\n")
            self.assertEqual(json.loads(cli("lint", "--json", path)), [])
            self.assertEqual(fix_all(path, src), (src, 0))
            path.write_text(src.replace("@u8.add", "U8.add"))
            self.assertEqual(cli("run", path, "value"), "99\n")

    def test_keep_bounds_intrinsics(self):
        path = ROOT / "tests/lang/batch_a/tuple_reflection.sq"
        source = path.read_text()
        fixed, _ = fix_all(path, source)
        self.assertIn("@u32.lt index", fixed)
        with tempfile.TemporaryDirectory() as tmp:
            candidate = Path(tmp) / "main.sq"
            candidate.write_text(fixed)
            cli("check", candidate)

    def test_fix_all_preserves_length_proofs_and_widening_fallbacks(self):
        for name in (
            "compiler-goose/tests/fixtures/ordered_positions.sq",
            "tests/cli/compiler/scalar_niches_packing_switches_division_and_length_folding.sq",
            "tests/cli/guest/contextual_domains_flow_arithmetic_lengths_loops_niches_and_packed_arrays.sq",
        ):
            with self.subTest(name=name), tempfile.TemporaryDirectory() as tmp:
                path = ROOT / name
                fixed, _ = fix_all(path, path.read_text())
                candidate = Path(tmp) / "main.sq"
                candidate.write_text(fixed)
                cli("check", candidate)

        src = """type Tag = 0..=6
func read (tag: Maybe Tag): U32 =>
  return case tag of
    $Just value => value
    $Nothing => 100u32
io run (n: U32): U32 => read (@domain.check n)
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            for fallback in ("100u32", "100", "99 + 1"):
                source = src.replace("100u32", fallback)
                path.write_text(source)
                self.assertEqual(cli("run", path, "run", "7"), "100\n")
                self.assertEqual(fix_all(path, source), (source, 0))

    def test_repeated_prelude_names_stay_file_local(self):
        src = "".join(f"func f{i} (n: F32): F32 => F32.sqrt n\n" for i in range(120))
        late = "func sqrt (n: F32): F32 => n\n"
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            nested = root / "nested"
            nested.mkdir()
            (nested / "squid.json").write_text('{"prelude":"none"}')
            paths = [root / "a.sq", root / "b.sq", root / "c.sq", nested / "d.sq", root / "e.sq"]
            for path, text in zip(paths, [src, src + late, "// prelude: none\n" + src, src, src]):
                path.write_text(text)
            issues = json.loads(cli("lint", "--json", *paths))
            self.assertEqual([(Path(d["file"]), d["line"], d["code"]) for d in issues],
                             [(p, i, "PREFER_PRELUDE") for p in (paths[0], paths[-1]) for i in range(1,121)])
            self.assertEqual(fix_all(paths[1], src + late), (src + late, 0))
            self.assertEqual(fix_all(paths[0], src), (src.replace("F32.sqrt", "sqrt"), 120))

    def test_explicit_prelude_overrides(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            original = ("io selected (xs: #[U32]): U32 => (&xs[0..xs.length]).length\n"
                        "io copy (xs: #[U32]): U32 => xs.copy.length\n")
            path.write_text(original)
            uri = path.as_uri()
            start = {"line": 0, "character": 0}
            requests = {"fix": ("codeAction", 0, 0, {"context": {"only": ["source.fixAll"]},
                                                    "range": {"start": start, "end": start}}),
                        "probe": ("diagnostic", 0, 0, {"identifier": "squid-performance"})}
            ordinary = editor_session({uri: original}, requests, server_options=["--stdio"])
            self.assertTrue(ordinary["fix"])
            self.assertTrue(ordinary["probe"]["items"])
            custom = editor_session({uri: original}, requests, server_options=["--prelude", "none"])
            self.assertEqual(custom["fix"], [])
            self.assertEqual(custom["probe"]["items"], [])
            directive = "// Intro\n\n // prelude : none\n" + original
            path.write_text(directive)
            self.assertEqual(json.loads(cli("lint", "--json", "--simplify", path)), [])
            self.assertEqual(path.read_text(), directive)
            # A directive-shaped comment after the first declaration is ordinary prose.
            path.write_text(original + "// prelude: none\n")
            self.assertEqual([d["code"] for d in json.loads(cli("lint", "--json", path))],
                             ["WHOLE_VIEW", "BORROWED_ARRAY_COPY"])

    def test_operator_traits_are_implicit_import_uses(self):
        path = ROOT / "tests/std/linalg.sq"
        src = path.read_text()
        self.assertIn('import { Mul } from "std/ops"', src)
        self.assertNotIn("UNUSED_IMPORT", cli("lint", path, "--json"))
        self.assertEqual(fix_all(path, src), (src, 0))
        start = {"line": 0, "character": 0}
        replies = editor_session({path.as_uri(): src}, {"organize": ("codeAction", 0, 0,
            {"context": {"only": ["source.organizeImports"]},
             "range": {"start": start, "end": start}})})
        action, = replies["organize"]
        edit, = action["edit"]["changes"][path.as_uri()]
        self.assertIn('import { Mul } from "std/ops"', edit["newText"])
        with tempfile.TemporaryDirectory() as tmp:
            candidate = Path(tmp) / "main.sq"
            candidate.write_text('import { Mul } from "std/ops"\nio same (x: U32): U32 => x\n')
            issue, = json.loads(cli("lint", candidate, "--json"))
            self.assertEqual(issue["code"], "UNUSED_IMPORT")

    def test_fix_all_preserves_polymorphic_let_functions(self):
        src = """io run (n: U32): U32 =>
  let same = func x => x
  let typed: a -> a = (func x => x)
  let one = // Each call can take a different type.
    func _ => 1u32
  let v = typed (same n) + one n
  return if typed (same true) then v + one false else 0
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text(src)
            self.assertEqual(cli("run", path, "run", "3"), "5\n")
            self.assertEqual(fix_all(path, src), (src, 0))
            self.assertEqual(json.loads(cli("lint", path, "--json")), [])

    def test_logical_lines_bound_lambdas_and_operands(self):
        # The multiplication is inside parentheses, so even equal indentation
        # does not end the lambda. Only the two complete lambdas are editable.
        src = """func inc (x: U32): U32 => x + 1

io run (n: U32): U32 =>
  let add = keep (func x => x
    // The operator belongs to the function body.
    + 3)
  let scale = keep (func _ => 2u32
  * 3)
  let piped = keep (func x => x
    |> inc)
  let one = keep (func _ => 1u32)
  let plain = keep (func x => x)
  let v = add n
  v := self
    + scale n
  return v + piped n + one n + plain n

func keep value => value

io projected (xs: #[U32]): U32 =>
  let r = { values: xs }
  return @array.length r.values

io compare (n: U32): Bool =>
  return n == n
    + 1

io nonempty (xs: #[U32]): Bool =>
  return xs.length > 0
    + 1

io left (n: U32): Bool =>
  return 3 +
    n == n

func negate (x: Bool): Bool => not x

io bool_arg (flag: Bool): Bool =>
  return negate
    flag == false

io literal (): U32 =>
  return @copy 1u32
    |> inc
"""
        args = [("run", "4"), ("projected", "[3]"), ("projected", "[]"),
                ("compare", "17"), ("nonempty", "[3]"), ("left", "3"),
                ("bool_arg", "true"), ("bool_arg", "false"), ("literal", "()")]
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"

            def outputs():
                return [cli("run", path, name, value).strip() for name, value in args]

            path.write_text(src)
            expected = ["23", "1", "0", "false", "false", "false", "true", "false", "2"]
            self.assertEqual(outputs(), expected)
            reports = json.loads(cli("lint", "--json", "--simplify", path))
            self.assertEqual(path.read_text(), src)
            self.assertEqual([(r["line"], r["code"]) for r in reports],
                             [(11, "PREFER_PRELUDE"), (12, "PREFER_PRELUDE")])
            fixed, edits = fix_all(path, src)
            self.assertEqual(edits, 2)
            self.assertEqual(fixed, src.replace("func _ => 1u32", "always 1u32")
                             .replace("let plain = keep (func x => x)", "let plain = keep (identity)"))
            path.write_text(fixed)
            cli("check", path)
            self.assertEqual(outputs(), expected)
            self.assertEqual(fix_all(path, fixed), (fixed, 0))

    def test_grouped_conditions_and_complete_branch_diagnostics(self):
        src = """io outer (n: U32): U32 =>
  if n > 3 or n == 1:
    if n < 3:
      return 1
  return 0
io inner (n: U32): U32 =>
  if n != 0:
    if 8 / n == 2 or n < 2:
      return 1
  return 0
io guarded (n: U32): U32 =>
  if n > 1:
    if n < 9:
      return 3
// The else belongs to the outer if.
  else:
    return 4
  return 5
func inc (n: U32): U32 => n + 4
io continued (n: U32): U32 =>
  let flag = n < 2
  return (if flag then n else n
    // Still in the second branch.
    + 3)
io piped (n: U32): U32 =>
  let flag = n < 2
  return if flag then n else n
    |> inc
io duplicate (n: U32): U32 =>
  let flag = n < 2
  return if flag then inc n else inc n
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text(src)
            reports = json.loads(cli("lint", path, "--json"))
            self.assertEqual([(r["line"], r["code"]) for r in reports],
                             [(2, "COLLAPSIBLE_IF"), (7, "COLLAPSIBLE_IF"), (31, "DUPLICATE_BRANCH")])
            self.assertEqual(fix_all(path, src), (src, 0))

            def run():
                return [cli("run", path, name, n).strip()
                        for name in ("outer", "inner", "continued", "piped") for n in ("0", "1", "4")]

            expected = ["0", "1", "0", "0", "1", "1", "0", "1", "7", "0", "1", "8"]
            self.assertEqual(run(), expected)
            # Apply exactly the two conditions offered for manual review.
            merged = src
            for report in reversed(reports[:2]):
                condition = report["message"].split("`")[-2]
                merged = merged[:report["start"]] + condition + merged[report["end"]:]
            path.write_text(merged.replace("      return 1", "    return 1"))
            self.assertEqual(run(), expected)

    def test_self_comparison_needs_a_reflexive_primitive(self):
        src = """type Flag is data = $Flag Bool
func Flag.eq (_: Flag) -> (_: Flag): Bool => false
io overloaded (): Bool =>
  let x = $Flag true
  return x == x
io invalid (n: F32): Bool =>
  let a = (n - n) / n
  return a != a
io ordinary (n: U32): Bool => n == n
io boolean (flag: Bool): Bool => flag != flag
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text(src)
            reports = json.loads(cli("lint", path, "--json"))
            self.assertEqual([(r["line"], r["code"]) for r in reports],
                             [(9, "SELF_COMPARISON"), (10, "SELF_COMPARISON")])
            self.assertEqual(cli("run", path, "invalid", "0").strip(), "true")
            self.assertEqual(cli("run", path, "invalid", "1").strip(), "false")
            self.assertEqual(cli("run", path, "overloaded").strip(), "false")
            for name in ("compiler-goose/tests/fixtures/consumer_extrema.sq",
                         "tests/cli/fixtures/ink/math.sq"):
                self.assertNotIn("SELF_COMPARISON", cli("lint", ROOT / name, "--json"))

    def test_fix_all_preserves_branch_boundaries_and_lazy_arithmetic(self):
        src = """io fallback (n: U32): U32 =>
  let option: Maybe U32 = if n == 0 then $Just 7u32 else $Nothing
  return case option of
    $Just value => value
    $Nothing => 9u32 / n

io chain (n: U32): Bool =>
  let ok = n == 0
  return if ok then true else false and false

io complex (n: U32): Bool =>
  let ok = n == 0
  return if ok then false else true or true

io ordinary (n: U32): Bool =>
  let ok = n == 0
  return if ok then true else false

io smaller (n: U32): U32 =>
  return if n < 8 then n else 8 + n
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"

            def outputs():
                return [cli("run", path, name, arg).strip()
                        for name in ("fallback", "chain", "complex", "ordinary", "smaller")
                        for arg in ("0", "3", "12")]

            path.write_text(src)
            baseline = outputs()
            self.assertEqual(baseline[:6], ["7", "3", "0", "true", "false", "false"])
            fixed, count = fix_all(path, src)
            self.assertEqual(count, 2)
            self.assertIn("Maybe.unwrap_or_else (func () => 9u32 / n) option", fixed)
            self.assertIn("if ok then true else false and false", fixed)
            self.assertIn("if n < 8 then n else 8 + n", fixed)
            path.write_text(fixed)
            cli("check", path)
            self.assertEqual(outputs(), baseline)
            self.assertEqual(fix_all(path, fixed), (fixed, 0))

    def test_fix_all_preserves_case_ownership_effects_and_bounds(self):
        for name in ("examples/syntax.sq", "std/csv.sq",
                     "tests/lang/batch_d/vnext_syntax_and_symbols_ownership.sq",
                     "tests/lang/batch_d/bounds_extend_and_stride.sq"):
            with self.subTest(name=name):
                path = ROOT / name
                src = path.read_text()
                fixed, _ = fix_all(path, src)
                self.assertEqual(fixed.count("case "), src.count("case "))
                self.assertEqual(fixed.count("@storage.push"), src.count("@storage.push"))

    def test_prelude_advice_respects_user_bindings(self):
        src = """func collect (_: #[U32]): #[U32] => #[42u32]

io appended (xs: #[U32]): #[U32] =>
  let buf: #[U32] = #[]
  for x in xs:
    buf := self.push x
  return buf

func identity (_: U32): U32 => 42
func always (_: U32) -> (_: U32): U32 => 42
func abs (_: F64): F64 => 42.0f64

io same (x: U32): U32 =>
  let f = func value => value
  return f x

io constant (x: U32): U32 =>
  let f = func _ => 7u32
  return f x

io magnitude (x: F64): F64 => F64.abs x
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text(src)
            self.assertEqual(cli("run", path, "appended", "[1,2,3]"), "#[1, 2, 3]\n")
            self.assertEqual(json.loads(cli("lint", "--json", path)), [])
            # The unqualified name really would resolve to a different function.
            path.write_text(src.replace("  let buf: #[U32] = #[]\n  for x in xs:\n"
                                        "    buf := self.push x\n", "  let buf: #[U32] = collect xs\n"))
            self.assertEqual(cli("run", path, "appended", "[1,2,3]"), "#[42]\n")
            # With no conflicting declarations this is still an idiom hint.
            plain = src[src.index("io appended"):src.index("func identity")]
            path.write_text(plain)
            advice, = json.loads(cli("lint", "--json", path))
            self.assertEqual(advice["code"], "PREFER_PRELUDE")
            self.assertIn("collect", advice["message"])
            replies = editor_session({path.as_uri(): plain}, {"all": ("codeAction", 1, 2,
                {"context": {"only": ["quickfix", "source.fixAll"]}, "range": {
                    "start": {"line": 1, "character": 2}, "end": {"line": 1, "character": 20}}})})
            self.assertEqual(replies["all"], [])

    def test_lint_knows_what_uses_a_name(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "main.sq"
            view = 'import { Eq } from "std/equality"\n\nio main (): U32 =>\n  let xs = #[1u32, 2]\n'
            for operator in ("==", "!="):
                src.write_text(view + f"  return if &xs[..] {operator} &xs[0..2] then 1 else 0\n")
                self.assertEqual(json.loads(cli("lint", src, "--json")), [])
            src.write_text(view + "  return xs[0]\n")
            self.assertEqual([x["code"] for x in json.loads(cli("lint", src, "--json"))], ["UNUSED_IMPORT"])
            pair = "func both (x: U32): (\n  U32,\n  U32\n) => %s\n\nio main (): U32 => 1\n"
            src.write_text(pair % "(x, x)")
            self.assertEqual(json.loads(cli("lint", src, "--json")), [])
            src.write_text(pair % "(1, 2)")
            self.assertEqual([x["code"] for x in json.loads(cli("lint", src, "--json"))], ["UNUSED_PARAMETER"])

    def test_lints(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "main.sq"
            src.write_text('import * as a from "std/array"\n'
                           'func demo (x: U32) -> (y: U32): U32 =>\n'
                           '  let unused = 42\n  let z = @copy 5\n'
                           '  let view = &xs[0..xs.length]\n  if true:\n'
                           '    return x\n  return @todo\n  return 42\n')
            issues = json.loads(cli("lint", tmp, "--deny-warnings", "--json", status=1))
            self.assertEqual([x["code"] for x in issues], [
                "UNUSED_IMPORT", "UNUSED_PARAMETER", "UNUSED_LOCAL", "UNUSED_LOCAL",
                "REDUNDANT_COPY", "UNUSED_LOCAL", "WHOLE_VIEW", "CONSTANT_CONDITION",
                "UNFINISHED_TODO", "UNREACHABLE_CODE",
            ])
            self.assertEqual(issues[1]["col"], 24)
            self.assertEqual(issues[4]["severity"], "hint")
            self.assertEqual(src.read_bytes()[issues[8]["start"]:issues[8]["end"]], b"@todo")
            cli("lint", src, "--simplify")
            self.assertIn("let z = 5\n  let view = &xs[..]", src.read_text())
            src.write_text('func demo xs =>\n  let a = @copy xs\n  return (a, "@todo") // @todo\n')
            self.assertEqual(json.loads(cli("lint", src, "--simplify", "--json")), [])
            self.assertIn("@copy xs", src.read_text())


    def test_directories_named_build(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            messy = 'import * as unused from "std/array"\n\npub func two (x:U32):U32=>return x\n'
            for name in ("src/build/a.sq", "src/target/b.sq", "build/out.sq", "target/out.sq",
                         "node_modules/dep/c.sq", "src/node_modules/d.sq"):
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).write_text(messy)

            def linted(*args, **options):
                issues = json.loads(cli("lint", *args, "--json", "--no-performance", **options))
                return sorted({os.path.relpath(os.path.join(tmp, x["file"]), tmp).replace(os.sep, "/")
                               for x in issues if x["code"] == "UNUSED_IMPORT"})

            sources = ["src/build/a.sq", "src/target/b.sq"]
            # The current directory is a project, with or without a manifest,
            # regardless of how the path is spelled.
            for args in ((), (".",), ("./",), ("./.",), ("src/..",), ("src",), (tmp,), (f"{tmp}/src/..",)):
                self.assertEqual(linted(*args, cwd=tmp), sources, args)
            # An output directory passed by name is a source tree.
            self.assertEqual(linted("build", cwd=tmp), ["build/out.sq"])
            # A nested marked subproject skips its own build/target outputs.
            (root / "sub/squid.json").parent.mkdir(parents=True, exist_ok=True)
            (root / "sub/squid.json").write_text("{}\n")
            (root / "sub/build/out.sq").parent.mkdir(parents=True, exist_ok=True)
            (root / "sub/build/out.sq").write_text(messy)
            (root / "sub/src/ok.sq").parent.mkdir(parents=True, exist_ok=True)
            (root / "sub/src/ok.sq").write_text(messy)
            all_sources = sorted(sources + ["sub/src/ok.sq"])
            self.assertEqual(linted(".", cwd=tmp), all_sources)
            # From elsewhere, a manifest marks the project.
            (root / "squid.json").write_text("{}\n")
            self.assertEqual(linted(tmp), all_sources)
            cli("fmt", "--check", "src", cwd=tmp, status=1)
            cli("fmt", "src/..", cwd=tmp)
            for name in all_sources:
                self.assertNotEqual((root / name).read_text(), messy)
            for name in ("build/out.sq", "target/out.sq", "sub/build/out.sq", "src/node_modules/d.sq"):
                self.assertEqual((root / name).read_text(), messy)

    def test_lint_declaration_boundaries(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "main.sq"
            src.write_text(
                "func empty\n  (step: U32)\n  -> (init: U32): U32 =>\n    return init\n"
                "func decide (flag: Bool): U32 => do:\n  if flag:\n    return 1\n  else:\n    return 2\n"
                'test "collect":\n  let xs = #[]\n  for i in 0..4:\n    xs := self.push i\n  return xs.length == 4\n'
                "func gather (n: U32): #[U32] =>\n  let xs = #[]\n  for i in 0..n:\n    xs := self.push i\n  return xs\n"
            )
            issues = json.loads(cli("lint", src, "--json"))
            # Squid can reserve once for unconditional push loops.
            self.assertEqual(issues, [])

    def test_use_bindings_and_witnesses(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "main.sq"
            source = ("func work x =>\n"
                      "  use unused: U32 <~ x\n"
                      "  use (a, b) <- pair x\n"
                      "  use { left: value, right } <~ point x\n"
                      "  use value :U32\n"
                      "  return a\n")
            src.write_text(source)
            issues = json.loads(cli("lint", src, "--json"))
            self.assertEqual([(d["code"], source[d["start"]:d["end"]]) for d in issues], [
                ("UNUSED_LOCAL", "unused"), ("UNUSED_LOCAL", "b"), ("UNUSED_LOCAL", "right"),
            ])

    def test_flat_numeric_maps_need_no_specialization_hint(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "main.sq"
            src.write_text(
                'import * as map from "std/map"\n'
                'func words (): map.Map [U32, U32] => map.empty ()\n'
                'func wide (): map.Map [U64, U64] => map.empty ()\n'
            )
            self.assertEqual(json.loads(cli("lint", src, "--json")), [])

    def test_effect_markers_stay_on_conditions_and_subjects(self):
        src = """type Store is effect = { ready: U32 -> Bool, find: U32 -> Maybe U32 }
func walk (n: U32): U32 ! { Store } =>
  if use Store.ready n:
    if n < 4:
      return 2
  if n > 1:
    if use Store.ready n:
      return 4
  return case use Store.find n of
    $Just value => value
    $Nothing => 0
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text(src)
            cli("check", path)
            self.assertEqual(fix_all(path, src), (src, 0))
            self.assertEqual(json.loads(cli("lint", path, "--json")), [])

    def test_scoped_lints(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "main.sq"
            src.write_text(
                "type Buffer = #[U8]\n"
                "func measure (buf: Buffer) -> (pair: (U32, U32)): U32 =>\n"
                "  let (left, right) = pair\n"
                "  if buf.length > 0:\n    if left > 0:\n      return left\n"
                "  return 0\n"
                "func update (pairs: own #[(U32, U32)]): #[(U32, U32)] =>\n"
                "  for (k, v) := in pairs:\n    v := self + k\n  return pairs\n"
                "func choose (x: F64) -> (y: F64): F64 => if x <= y then x else y\n"
                "func limit (n: U32): U32 => if n < 8 then n else 8\n"
            )
            issues = json.loads(cli("lint", src, "--json"))
            self.assertEqual([(x["line"], x["code"]) for x in issues], [
                (3, "UNUSED_LOCAL"), (4, "COLLAPSIBLE_IF"), (4, "PREFER_IS_EMPTY"),
                (13, "PREFER_PRELUDE"),
            ])
            src.write_text("func read (x: *U32) -> (xs: *#[U32]) => return x\n")
            formatted = cli("fmt", "--stdout", src)
            self.assertEqual(formatted, "func read (x: * U32) -> (xs: *#[U32]) => return x\n")
            self.assertEqual(cli("fmt", "--stdin", source=formatted), formatted)

    def test_analysis(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "app.sq"
            src.write_text(
                'import { eq } from "std/equality"\n'
                'func f (flag: Bool) -> (xs: #[U32]) =>\n'
                '  if flag:\n'
                '    return xs.length == 0\n'
                '  return false\n'
                'func update (tokens: own #[Token]) =>\n'
                '  for t := in tokens:\n'
                '    t.start := self + 1\n'
                '  return tokens\n'
                'func g (a: F32) => a != a\n'
                'func h (x: U32) => x == x\n'
                'func next (n: U32) => @u32.add n 1\n'
                'func mag (x: F64) => F64.abs x\n'
            )
            self.assertEqual([x["code"] for x in json.loads(cli("lint", src, "--json"))], [
                "UNUSED_IMPORT", "PREFER_IS_EMPTY", "SELF_COMPARISON",
                "RAW_INTRINSIC", "PREFER_PRELUDE",
            ])
            std = Path(tmp) / "std"
            std.mkdir()
            src.rename(std / "app.sq")
            self.assertNotIn("RAW_INTRINSIC", cli("lint", std, "--json"))


def editor_session(docs, requests, root=None, *, server_options=()):
    frames = []

    def send(method, params, key=None):
        data = {"jsonrpc": "2.0", "method": method, "params": params}
        if key is not None:
            data["id"] = key
        body = json.dumps(data).encode()
        frames.append(f"Content-Length: {len(body)}\r\n\r\n".encode() + body)

    send("initialize", {"rootUri": root}, "init")
    for uri, source in docs.items():
        send("textDocument/didOpen", {"textDocument": {"uri": uri, "version": 1, "text": source}})
    for key, (method, line, col, options) in requests.items():
        if method == "workspace/symbol":
            send(method, options, key)
            continue
        send("textDocument/" + method, {"textDocument": {"uri": next(iter(docs))},
             "position": {"line": line, "character": col}, **options}, key)
    send("shutdown", {}, "end")
    send("exit", {})
    server = subprocess.run([CLI, "lsp", *server_options], input=b"".join(frames),
                            capture_output=True, check=True, timeout=15)
    if b"goose runtime error" in server.stderr:
        raise AssertionError(server.stderr.decode(errors="replace"))
    out = server.stdout
    replies = {}
    while out:
        header, out = out.split(b"\r\n\r\n", 1)
        length = int(header.split(b":")[1])
        response = json.loads(out[:length])
        out = out[length:]
        if "id" in response:
            replies[response["id"]] = response.get("result", response.get("error"))
    return replies


def fix_all(path, source):
    uri = path.as_uri()
    start = {"line": 0, "character": 0}
    reply = editor_session({uri: source}, {
        "all": ("codeAction", 0, 0, {"context": {"only": ["source.fixAll"]},
                                     "range": {"start": start, "end": start}}),
    })["all"]
    if not reply:
        return source, 0
    # The server can return a separate action for unused imports.
    edits = [edit for action in reply for edit in action["edit"]["changes"][uri]]
    lines = source.splitlines(keepends=True)

    def offset(pos):
        line = pos["line"]
        prefix = lines[line].encode("utf-16-le")[:2 * pos["character"]].decode("utf-16-le")
        return sum(map(len, lines[:line])) + len(prefix)

    edits.sort(key=lambda edit: offset(edit["range"]["start"]))
    limit = len(source)
    for edit in reversed(edits):
        region = edit["range"]
        first, end = offset(region["start"]), offset(region["end"])
        assert 0 <= first <= end <= limit, (path, edit)
        source = source[:first] + edit["newText"] + source[end:]
        limit = first
    return source, len(edits)


class Formatting(unittest.TestCase):
    def test_examples(self):
        params = ["(very_long_parameter_name_" + str(i) + ": U32)" for i in range(3)]
        fields = ["very_long_field_name_" + str(i) + ": 100" for i in range(4)]
        cases = [
            ("func f " + " -> ".join(params) + ": U32 =>\n    return 42",
             "func f " + "\n  -> ".join(params) + ": U32 =>\n    return 42\n"),
            ("func f () =>\n  return $Just { " + ", ".join(fields) + " }",
             "func f () =>\n  return $Just {\n    " + ",\n    ".join(fields) + "\n  }\n"),
            ("func f x =>\n    let r = { a: 1, b: 2, // note\n         c: x }\n    return (r) |> first |> second",
             "func f x =>\n  let r = {\n    a: 1,\n    b: 2,  // note\n    c: x\n  }\n"
             "  return (r)\n    |> first\n    |> second\n"),
            ('func f x =>\n    return $"🐙  // {x}" // α', 'func f x =>\n  return $"🐙  // {x}"  // α\n'),
            ('func f xs =>\n    return size &xs[..]', 'func f xs =>\n  return size &xs[..]\n'),
        ]
        for source, expected in cases:
            with self.subTest(source=source):
                self.assertEqual(cli("fmt", "-", source=source), expected)
                cli("fmt", "--stdin", "--check", source=expected)
        for bad in ['func f x => "unclosed', "func f x =>\n    return (", "func f x =>\nreturn 1"]:
            self.assertEqual(cli("fmt", "-", source=bad), bad)

    def test_long_sum_and_calls_in_unsaved_document(self):
        terms = [f"field_{i} * {i}" for i in range(1, 38)]
        src = ("func checksum values =>\n    let total = " + " + ".join(terms) + "\n"
               "    return assemble (transform left_hand_coordinate power_factor) "
               "(transform right_hand_coordinate power_factor)\n")
        expected = cli("fmt", "-", source=src)
        self.assertIn("return assemble\n    (transform left_hand", expected)
        self.assertLess(len(expected.splitlines()), 14)
        self.assertTrue(all(len(line.encode()) <= 100 for line in expected.splitlines()))
        self.assertEqual(cli("fmt", "-", source=expected), expected)
        reply = editor_session({"untitled:checksum": src}, {
            "fmt": ("formatting", 0, 0, {"options": {"tabSize": 4}}),
        })
        self.assertEqual(reply["fmt"][0]["newText"], expected)

    def test_check_write_and_unsaved_document(self):
        src = "io answer ():U32 =>\n    return (42)"
        expected = "io answer (): U32 =>\n  return (42)\n"
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.sq"
            path.write_text(src)
            cli("fmt", "--check", tmp, status=1)
            self.assertEqual(path.read_text(), src)
            self.assertEqual(cli("fmt", "--stdout", path), expected)
            cli("fmt", tmp)
            self.assertEqual(path.read_text(), expected)
            cli("fmt", "--check", path)
            cli("check", path)
            self.assertEqual(cli("run", path, "answer").strip(), "42")
            response = editor_session({path.as_uri(): src}, {
                "style": ("formatting", 0, 0, {"options": {"tabSize": 8, "insertSpaces": False}}),
                "default": ("formatting", 0, 0, {"options": {}}),
            })
            self.assertEqual(response["style"][0]["newText"], expected)
            self.assertEqual(response["default"][0]["newText"], cli("fmt", "-", source=src))


class LanguageServer(unittest.TestCase):
    def test_editor_reference(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "main.sq"
            uri = src.as_uri()
            source = ("type Pt = { x: U32, y: U32 }\n"
                      "func make (x: U32) -> (y: U32): Pt =>\n  return { x, y }\n"
                      "func call (): Pt => make 1 2\n"
                      'test "point":\n  let p: Pt = call ()\n  return p.x == 1\n')
            src.write_text(source)
            requests = {
                "rename": ("rename", 1, 11, {"newName": "px"}),
                "prepare": ("prepareRename", 1, 11, {}),
                "call": ("signatureHelp", 3, 27, {}),
                "test": ("codeLens", 0, 0, {}),
                "type": ("typeDefinition", 5, 6, {}),
            }
            r = editor_session({uri: source}, requests, Path(tmp).as_uri())
            self.assertEqual(r["init"]["capabilities"]["positionEncoding"], "utf-16")
            self.assertEqual(r["prepare"]["placeholder"], "x")
            edits = r["rename"]["changes"][uri]
            self.assertEqual([e["newText"] for e in edits], ["px", "x: px"])
            self.assertEqual(edits[0]["range"], r["prepare"]["range"])
            self.assertEqual(r["call"]["activeParameter"], 1)
            command = r["test"][0]["command"]
            self.assertEqual(command["command"], "squid.runTest")
            self.assertEqual(command["arguments"], [str(src), "point"])
            self.assertEqual(r["type"]["range"]["start"]["line"], 0)

    def test_refactors_and_source_actions(self):
        uri = "file:///tmp/actions.sq"
        source = ('import * as bytes from "std/bytes"\nimport { lines } from "std/text"\n'
                  'import { parse_u32 } from "std/text"\n'
                  'type Dir is data = $North | $South | $East | $West\n'
                  'func demo (d: Dir) -> (s: Text): U32 =>\n'
                  '  let ls = lines s\n  let v = parse_u32 s\n'
                  '  let flag = if ls.length > 0 then 1 else 2\n'
                  '  case d of\n    $North => return 1\n  return flag\n')

        def actions(line, start, end, *kinds):
            return ("codeAction", line, start, {"context": {"only": kinds}, "range": {
                "start": {"line": line, "character": start}, "end": {"line": line, "character": end}}})

        r = editor_session({uri: source}, {
            "imports": actions(0, 0, 2, "source.organizeImports"),
            "let": actions(5, 6, 6, "refactor.rewrite"),
            "refactor": actions(5, 6, 6, "refactor"),
            "unrestricted": actions(5, 6, 6),
            "invert": actions(7, 14, 14, "refactor.rewrite"),
            "case": actions(8, 3, 3, "quickfix"),
            "extract": actions(7, 16, 29, "refactor.extract"),
        })

        def replacements(key):
            self.assertEqual(len(r[key]), 1, (key, r[key]))
            return [x["newText"] for x in r[key][0]["edit"]["changes"][uri]]

        self.assertEqual(replacements("imports"), ['import { lines, parse_u32 } from "std/text"'])
        self.assertEqual(replacements("let"), [": Lines"])
        self.assertEqual(r["refactor"], r["let"])
        self.assertIn(r["let"][0], r["unrestricted"])
        self.assertEqual(replacements("invert"), ["if not (ls.length > 0) then 2 else 1"])
        self.assertEqual(replacements("case"), ["\n    $South => @hole\n    $East => @hole\n    $West => @hole"])
        self.assertEqual(replacements("extract"), ["let extracted = ls.length > 0\n  ", "extracted"])
        source = "func run (): U32 =>\n  let x = @copy 1\n  return @copy 2\n"
        r = editor_session({uri: source}, {"all": actions(0, 0, 0, "source.fixAll")})
        self.assertEqual(replacements("all"), ["", ""])
        source = ("func next n => 2 * @u32.add n 1\n"
                  "func read (x: Maybe U32) => case x of\n"
                  "  $Just v => v\n"
                  "  $Nothing => 0u32\n"
                  "func present xs => case lookup xs of\n"
                  "  $Just _ => true\n"
                  "  $Nothing => false\n")
        r = editor_session({uri: source}, {"all": actions(0, 0, 0, "source.fixAll")})
        self.assertEqual(replacements("all"), [
            "U32.add", "Maybe.unwrap_or 0u32 x", "Maybe.is_some (lookup xs)",
        ])

    def test_signature_help(self):
        uri = "untitled:sig"
        src = ("func add3 (a: U32) -> (b: U32) -> (c: U32): U32 => a + b + c\n"
               "func demo (x: U32): U32 =>\n"
               "  let r1 = add3 1 2 \n  let r2 = add3 (add3 1 2 ) 3\n"
               "  let r3 = x |> add3 2 \n  let r4 = @array.fill \n")
        r = editor_session({uri: src}, {
            "curried": ("signatureHelp", 2, 20, {}),
            "nested": ("signatureHelp", 3, 26, {}),
            "pipe": ("signatureHelp", 4, 23, {}),
            "intrinsic": ("signatureHelp", 5, 23, {}),
            "hover": ("hover", 5, 16, {}),
            "complete": ("completion", 5, 20, {}),
        })
        for call in ["curried", "nested", "pipe"]:
            self.assertEqual(r[call]["activeParameter"], 2, r[call])
            self.assertEqual(len(r[call]["signatures"][0]["parameters"]), 3)
        self.assertIn("@array.fill", r["intrinsic"]["signatures"][0]["label"])
        self.assertIn("Allocates", r["hover"]["contents"]["value"])
        self.assertIn("@array.fill", [x["label"] for x in r["complete"]])

    def test_type_navigation_and_lenses(self):
        uri = "file:///tmp/trait.sq"
        src = ('type Show a is trait = { show: a -> Text }\n'
               'type Point = { x: U32, y: U32 }\n'
               'const Point.Show: Show Point = { show: func p => "point" }\n'
               'func render (pt: Point): Text =>\n  let copy: Point = pt\n  return Point.Show.show copy\n'
               'test "point":\n  return ()\n'
               'func consume (xs: own Array U32): U32 => xs.length\n'
               'func add1 (n: U32): U32 => n + 1\n'
               'func demo (xs: own Array U32): U32 =>\n  let b = consume xs\n  return b |> add1\n')
        r = editor_session({uri: src}, {
            "type": ("typeDefinition", 4, 7, {}),
            "impl": ("implementation", 0, 6, {}),
            "lenses": ("codeLens", 0, 0, {}),
            "hints": ("inlayHint", 0, 0, {}),
        })
        self.assertEqual(r["type"]["range"]["start"]["line"], 1)
        self.assertEqual([x["range"]["start"]["line"] for x in r["impl"]], [2])
        self.assertEqual([x["command"]["command"] for x in r["lenses"]],
                         ["squid.showImplementations", "squid.runTest"])
        self.assertEqual(r["lenses"][0]["command"]["title"], "1 implementation")
        self.assertEqual(r["lenses"][1]["command"]["arguments"][-1], "point")
        self.assertEqual([x["label"] for x in r["hints"]], [": U32", "own", "-> U32"])

    def test_workspace_rename(self):
        with tempfile.TemporaryDirectory(prefix="squid editor ") as tmp:
            root = Path(tmp)
            helper = root / "math.sq"
            helper.write_text("pub func saved () => 1\n")
            client = root / "other.sq"
            client.write_text('import * as m from "./math"\nfunc bar () => m.double 2\n'
                              'func shadow (m: Pt) => m.double\n')
            uri = (root / "main.sq").as_uri()
            source = ('import { double } from "./math"\nfunc run () => double 2\n'
                      'func shadow (double: U32) => double\n'
                      'func local () => { double: 1 }\n'
                      'func loop (values: #[U32]) =>\n  for double in values:\n    use log double\n')
            r = editor_session({uri: source, helper.as_uri(): "// Multiply\npub func double (x: U32) => x + x\n"}, {
                "def": ("definition", 1, 16, {}),
                "hover": ("hover", 1, 16, {}),
                "refs": ("references", 1, 16, {}),
                "rename": ("rename", 1, 16, {"newName": "twice"}),
                "workspace": ("workspace/symbol", 0, 0, {"query": "bar"}),
            }, root.as_uri())
            self.assertEqual(r["def"]["uri"], helper.as_uri())
            self.assertEqual(r["def"]["range"]["start"]["line"], 1)
            self.assertIn("Multiply", r["hover"]["contents"]["value"])
            self.assertEqual(r["workspace"][0]["location"]["uri"], client.as_uri())
            self.assertEqual(len(r["refs"]), 3)
            changes = r["rename"]["changes"]
            self.assertEqual({k: len(v) for k, v in changes.items()}, {uri: 2, helper.as_uri(): 1, client.as_uri(): 1})
            self.assertEqual([e["range"]["start"]["line"] for e in changes[uri]], [0, 1])
            self.assertEqual(changes[client.as_uri()][0]["range"]["start"]["line"], 1)

    def test_apply_project_rename(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            helper = root / "math.sq"
            helper.write_text("pub func double (x: U32): U32 => x + x\n")
            main = root / "main.sq"
            main.write_text('import { double } from "./math"\nio answer (): U32 => double 21\n')
            before = cli("run", main, "answer")
            r = editor_session({main.as_uri(): main.read_text()}, {
                "rename": ("rename", 1, 21, {"newName": "twice"}),
            }, root.as_uri())
            for path in (main, helper):
                edits = r["rename"]["changes"][path.as_uri()]
                lines = path.read_text().splitlines(keepends=True)
                for change in sorted(edits, key=lambda e: e["range"]["start"]["line"], reverse=True):
                    start, end = change["range"]["start"], change["range"]["end"]
                    line = start["line"]
                    self.assertEqual(lines[line][start["character"]:end["character"]], "double")
                    lines[line] = lines[line][:start["character"]] + change["newText"] + lines[line][end["character"]:]
                path.write_text("".join(lines))
                self.assertNotIn("double", path.read_text())
            self.assertEqual(before, "42\n")
            self.assertEqual(cli("run", main, "answer"), before)

    def test_local_rename(self):
        uri = "untitled:rename"
        source = ('type Pt = { x: U32, y: U32 }\n'
                  'func make (x: U32) -> (y: U32): Pt =>\n'
                  '  let doubled = x + x\n  return { x, y: doubled }\n'
                  'func other (x: U32): U32 => x\n'
                  'func show (count: U32) => $"🐙 {{count}} count {count}, {$"{count + 1}"}"\n')
        r = editor_session({uri: source}, {
            "keyword": ("prepareRename", 1, 1, {}),
            "param": ("prepareRename", 1, 11, {}),
            "rename": ("rename", 1, 11, {"newName": "px"}),
            "bad": ("rename", 1, 11, {"newName": "func"}),
            "conflict": ("rename", 1, 11, {"newName": "y"}),
            "nested": ("rename", 5, 61, {"newName": "size"}),
        })
        self.assertIsNone(r["keyword"])
        self.assertEqual(r["param"]["placeholder"], "x")
        self.assertEqual([e["newText"] for e in r["rename"]["changes"][uri]], ["px", "px", "px", "x: px"])
        self.assertEqual(r["bad"]["code"], -32602)
        self.assertEqual(r["conflict"]["code"], -32602)
        self.assertEqual(len(r["nested"]["changes"][uri]), 3)

    def test_deferred_pattern_references_and_rename(self):
        uri = "untitled:deferred_pat"
        source = (
            'type Point is data = $Point { x: U32, y: U32 }\n'
            'const x: U32 = 99\n'
            'func run (n: U32): U32 =>\n'
            '  use (x, y) <~ (x + n, n + 1)\n'
            '  use $Point { x: px, y: height } <~ $Point { x, y }\n'
            '  return x + y + px + height\n'
            'func shorthand_rec (n: U32): U32 =>\n'
            '  use $Point { x, y: h } <~ $Point { x: n, y: n + 1 }\n'
            '  return x + h\n'
        )
        r = editor_session({uri: source}, {
            "global_refs": ("references", 1, 6, {"context": {"includeDeclaration": True}}),
            "inner_refs": ("references", 3, 7, {"context": {"includeDeclaration": True}}),
            "inner_rename": ("rename", 3, 7, {"newName": "a"}),
            "inner_conflict": ("rename", 3, 7, {"newName": "y"}),
            "rec_rename": ("rename", 7, 15, {"newName": "rx"}),
            "label_refs": ("references", 4, 22, {"context": {"includeDeclaration": True}}),
        })
        # Global `x` is referenced on line 1 (decl) and RHS of line 3 (`(x + n, ...)`),
        # NOT the shadowing pattern `x` on line 3 or line 5 or line 7/8.
        self.assertEqual([(loc["range"]["start"]["line"], loc["range"]["start"]["character"])
                          for loc in r["global_refs"]], [(1, 6), (3, 17)])
        # Shadowing deferred tuple binder `x` hits decl (3,7), shorthand field (4,46), and return (5,9).
        self.assertEqual([(loc["range"]["start"]["line"], loc["range"]["start"]["character"])
                          for loc in r["inner_refs"]], [(3, 7), (4, 46), (5, 9)])
        self.assertEqual([e["newText"] for e in r["inner_rename"]["changes"][uri]], ["a", "x: a", "a"])
        # Renaming `x` to sibling deferred pattern binder `y` is rejected as a conflict.
        self.assertEqual(r["inner_conflict"]["code"], -32602)
        # Renaming shorthand record pattern binder `x` preserves field label (`x: rx`).
        self.assertEqual([e["newText"] for e in r["rec_rename"]["changes"][uri]], ["x: rx", "rx"])
        # Record field label `y:` in pattern is not a binding reference.
        self.assertEqual(r["label_refs"], [])

    def test_requests(self):
        uri = "untitled:streams"
        src = 'func pair (x: U32) => produce:\n  yield x+1\n  yield @copy 2\n'
        src += 'func other (x: U32) => x // 🦑\n'
        doc = {"uri": uri, "version": 1, "text": src}
        messages = []

        def send(method, params=None, key=None):
            data = {"jsonrpc": "2.0", "method": method, "params": params or {}}
            if key is not None:
                data["id"] = key
            body = json.dumps(data).encode()
            messages.append(f"Content-Length: {len(body)}\r\n\r\n".encode() + body)

        send("initialize", key=1)
        send("textDocument/didOpen", {"textDocument": doc})
        for method in ["definition", "references", "completion", "hover", "formatting", "documentSymbol",
                       "documentHighlight", "codeAction", "foldingRange", "diagnostic", "semanticTokens/full"]:
            send(f"textDocument/{method}", {
                "textDocument": {"uri": uri},
                "position": {"line": 1, "character": 8},
                "range": {"start": {"line": 2, "character": 0}, "end": {"line": 2, "character": 16}},
            }, method)
        send("textDocument/definition", {
            "textDocument": {"uri": uri}, "position": {"line": 3, "character": 23},
        }, "other")
        send("workspace/symbol", {"query": "aIR"}, "symbols")
        send("textDocument/didClose", {"textDocument": doc})
        send("workspace/symbol", {"query": "aIR"}, "closed")
        send("shutdown", key=2)
        send("exit")
        out = subprocess.check_output([CLI, "lsp", "--stdio"], input=b"".join(messages), timeout=10)
        replies = {}
        while out:
            header, out = out.split(b"\r\n\r\n", 1)
            length = int(header.split(b":")[1])
            response = json.loads(out[:length])
            out = out[length:]
            if "id" in response:
                replies[response["id"]] = response["result"]
        self.assertEqual(replies["definition"]["range"]["start"]["character"], 11)
        self.assertEqual(replies["other"]["range"]["start"], {"line": 3, "character": 12})
        legend = replies[1]["capabilities"]["semanticTokensProvider"]["legend"]
        data = replies["semanticTokens/full"]["data"]
        line = col = 0
        tokens = {}
        for delta, dx, size, kind, flags in zip(*[iter(data)] * 5, strict=True):
            line += delta
            col = dx if delta else col + dx
            tokens[line, col] = legend["tokenTypes"][kind], size, flags
        self.assertEqual(tokens[0, 5], ("function", 4, 1))
        self.assertEqual(tokens[1, 8], ("parameter", 1, 2))
        self.assertEqual(tokens[3, 25], ("comment", 5, 0))
        self.assertEqual(len(replies["references"]), 1)
        self.assertEqual(len(replies["documentHighlight"]), 2)
        self.assertIn("produce", [c["label"] for c in replies["completion"]])
        self.assertIn("pair", replies["hover"]["contents"]["value"])
        self.assertEqual(replies["formatting"][0]["newText"], cli("fmt","--stdin",source=src))
        self.assertEqual(replies["documentSymbol"][0]["name"], "pair")
        self.assertEqual([x["name"] for x in replies["symbols"]], ["pair"])
        self.assertEqual(replies["symbols"][0]["location"]["uri"], uri)
        self.assertEqual(replies["closed"], [])
        self.assertEqual(replies["foldingRange"], [{"startLine": 0, "endLine": 2}])
        self.assertIn("edit", replies["codeAction"][0])
        self.assertEqual(replies["diagnostic"]["items"][0]["code"], "REDUNDANT_COPY")

    def test_native_completion_and_unsaved_dependency(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "main.sq"
            helper = Path(tmp) / "helper.sq"
            src.write_text("io main (): U32 => 0\n")
            helper.write_text("pub func saved () => 1\n")
            text = 'import { addone } from "./helper"\nio main (): U32 => addone 4\n'
            prefix = "const work = func (value: U32) : U32 => return va"
            messages = []

            def send(method, params, key=None):
                obj = {"jsonrpc": "2.0", "method": method, "params": params}
                if key is not None:
                    obj["id"] = key
                data = json.dumps(obj).encode()
                messages.append(f"Content-Length: {len(data)}\r\n\r\n".encode() + data)

            def opened(path, source):
                doc = {"uri": path.as_uri(), "version": 1, "text": source}
                send("textDocument/didOpen", {"textDocument": doc})
                return doc

            send("initialize", {}, 1)
            opened(helper, "pub func addone (x: U32): U32 => @u32.add x 1\n")
            main = opened(src, text)
            # Pull diagnostics once the compiler has the complete overlay set.
            send("textDocument/diagnostic", {"textDocument": main}, 2)
            with subprocess.Popen([CLI, "lsp", "--prelude", "none"], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE) as p:
                def request(key):
                    p.stdin.write(b"".join(messages))
                    p.stdin.flush()
                    messages.clear()
                    while True:
                        n = int(p.stdout.readline().split(b":")[1])
                        self.assertEqual(p.stdout.readline(), b"\r\n")
                        reply = json.loads(p.stdout.read(n))
                        if reply.get("id") == key:
                            return reply["result"]

                try:
                    self.assertEqual(request(2)["items"], [])
                    send("textDocument/hover", {"textDocument": main,
                         "position": {"line": 1, "character": 21}}, 6)
                    self.assertIn("addone", request(6)["contents"]["value"])
                    main["version"] = 2
                    send("textDocument/didChange", {"textDocument": main,
                         "contentChanges": [{"text": prefix + "\n"}]})
                    send("textDocument/diagnostic", {"textDocument": main}, 3)
                    self.assertEqual(request(3)["items"][0]["code"], "unknown_value")
                    send("textDocument/completion", {"textDocument": main,
                         "position": {"line": 0, "character": len(prefix)}}, 4)
                    item = request(4)[0]
                    self.assertEqual((item["label"], item["detail"]), ("value", "U32"))
                    self.assertEqual(item["textEdit"]["range"]["start"]["character"], len(prefix)-2)
                    typed = ("func identity (x: U32): U32 =>\n  let value = @u32.add x 1\n"
                             "  let unused = 0u32\n  return value\n")
                    main["version"] = 3
                    send("textDocument/didChange", {"textDocument": main, "contentChanges": [{"text": typed}]})
                    send("textDocument/diagnostic", {"textDocument": main}, 7)
                    # Lint stays live, but + is unavailable without the prelude.
                    self.assertEqual([d["code"] for d in request(7)["items"]], ["UNUSED_LOCAL"])
                    send("textDocument/hover", {"textDocument": main,
                         "position": {"line": 1, "character": 7}}, 8)
                    self.assertIn("U32", request(8)["contents"]["value"])
                    send("shutdown", {}, 5)
                    send("exit", {})
                    self.assertIsNone(request(5))
                    self.assertEqual(p.wait(timeout=5), 0)
                finally:
                    if p.poll() is None:
                        p.kill()

    def test_compiler_overlay(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "saved file.sq"
            original = "io main (): U32 => 42\n"
            src.write_text(original)
            doc = {"uri": src.as_uri(), "version": 1, "text": "io main (): U32 => missing\n"}
            with subprocess.Popen([CLI, "lsp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE) as p:
                self.addCleanup(p.kill)

                def send(method, key=None, **options):
                    msg = {"jsonrpc":"2.0","method":method,"params":{"textDocument":doc, **options}}
                    if key is not None:
                        msg["id"] = key
                    body = json.dumps(msg).encode()
                    p.stdin.write(f"Content-Length: {len(body)}\r\n\r\n".encode() + body)
                    p.stdin.flush()

                def receive():
                    n = int(p.stdout.readline().split(b":")[1])
                    self.assertEqual(p.stdout.readline(), b"\r\n")
                    return json.loads(p.stdout.read(n))

                try:
                    send("initialize",1)
                    self.assertEqual(receive()["id"],1)
                    send("textDocument/didOpen")
                    items = receive()["params"]["diagnostics"]
                    self.assertEqual(items[0]["code"],"unknown_value")
                    self.assertEqual(src.read_text(), original)
                    self.assertEqual(list(Path(tmp).glob("*.sq-tmp")), [])
                    # A full-range Fix All must not ask the compiler for type
                    # annotations on owned locals. Wait for a live checked overlay.
                    text = ("io main (n: U32): U32 =>\n  let xs = @array.generate n (func i => i)\n"
                            "  let total = 0u32\n  for x in xs:\n    total := self + x\n  return total\n")
                    doc.update(version=2, text=text)
                    send("textDocument/didChange", contentChanges=[{"text": text}])
                    self.assertEqual(receive()["method"], "textDocument/publishDiagnostics")
                    area = {"start": {"line": 0, "character": 0}, "end": {"line": 6, "character": 0}}
                    for key, kind in enumerate(("source.fixAll", "quickfix", "source.organizeImports"), 3):
                        send("textDocument/codeAction", key, range=area, context={"only": [kind]})
                        actions = receive()["result"]
                        self.assertTrue(all(action["kind"] == kind for action in actions))
                        if kind == "source.fixAll":
                            edits = [e for a in actions for e in a["edit"]["changes"][doc["uri"]]]
                            self.assertEqual([e["newText"] for e in edits], ["identity"])
                    self.assertEqual(src.read_text(), original)
                    send("shutdown",2)
                    self.assertEqual(receive()["id"],2)
                    send("exit")
                    self.assertEqual(p.wait(timeout=5),0)
                    self.assertNotIn(b"goose runtime error", p.stderr.read())
                finally:
                    if p.poll() is None:
                        p.kill()


if __name__ == "__main__":
    unittest.main()
