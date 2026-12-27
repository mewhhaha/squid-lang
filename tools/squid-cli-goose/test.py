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

ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "build/squid"


def cli(*args, source="", status=0):
    p = subprocess.run([CLI, *args], input=source, text=True, capture_output=True, timeout=30)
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
            (root / "squid.json").write_text(json.dumps({"generators": [
                {"module": "prices", "input": "units.csv", "generator": "csv_gen.sq"},
                {"module": "shader.sq", "input": "unit.wgsl", "generator": "wgsl_gen.sq"},
            ]}))
            src = root / "main.sq"
            src.write_text('import { specs } from "./prices"\nimport { boost } from "./shader"\n'
                           'io answer (): U32 => specs.at(0).hp + boost\n')
            cli("build", src)
            self.assertEqual(cli("run", src.with_suffix(".wasm"), "answer"), "42\n")
            self.assertFalse((root / "prices.sq").exists())
            self.assertFalse((root / "shader.sq").exists())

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
             "REPEATED_ARRAY_SCAN"}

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
                'import { Eq } from "std/equality"\n'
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


def editor_session(docs, requests, root=None):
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
    out = subprocess.check_output([CLI, "lsp"], input=b"".join(frames), timeout=15)
    replies = {}
    while out:
        header, out = out.split(b"\r\n\r\n", 1)
        length = int(header.split(b":")[1])
        response = json.loads(out[:length])
        out = out[length:]
        if "id" in response:
            replies[response["id"]] = response.get("result", response.get("error"))
    return replies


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
            "invert": actions(7, 14, 14, "refactor.rewrite"),
            "case": actions(8, 3, 3, "quickfix"),
            "extract": actions(7, 16, 29, "refactor.extract"),
        })

        def replacements(key):
            self.assertEqual(len(r[key]), 1, (key, r[key]))
            return [x["newText"] for x in r[key][0]["edit"]["changes"][uri]]

        self.assertEqual(replacements("imports"), ['import { lines, parse_u32 } from "std/text"'])
        self.assertEqual(replacements("let"), [": Lines"])
        self.assertEqual(replacements("invert"), ["if not (ls.length > 0) then 2 else 1"])
        self.assertEqual(replacements("case"), ["\n    $South => @hole\n    $East => @hole\n    $West => @hole"])
        self.assertEqual(replacements("extract"), ["let extracted = ls.length > 0\n  ", "extracted"])
        source = "func run (): U32 =>\n  let x = @copy 1\n  return @copy 2\n"
        r = editor_session({uri: source}, {"all": actions(0, 0, 0, "source.fixAll")})
        self.assertEqual(replacements("all"), ["", ""])
        source = ("func next n => 2 * @u32.add n 1\n"
                  "func read xs => case lookup xs of\n"
                  "  $Just v => v\n"
                  "  $Nothing => fallback ()\n")
        r = editor_session({uri: source}, {"all": actions(0, 0, 0, "source.fixAll")})
        self.assertEqual(replacements("all"), [
            "(n + 1)", "Maybe.unwrap_or_else (func () => fallback ()) (lookup xs)",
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
                    typed = "func identity (x: U32): U32 =>\n  let value = @u32.add x 1\n  return value\n"
                    main["version"] = 3
                    send("textDocument/didChange", {"textDocument": main, "contentChanges": [{"text": typed}]})
                    send("textDocument/diagnostic", {"textDocument": main}, 7)
                    self.assertEqual([d["code"] for d in request(7)["items"]], ["RAW_INTRINSIC"])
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
            with subprocess.Popen([CLI, "lsp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as p:
                self.addCleanup(p.kill)

                def send(method, key=None):
                    msg = {"jsonrpc":"2.0","method":method,"params":{"textDocument":doc}}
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
                    send("shutdown",2)
                    self.assertEqual(receive()["id"],2)
                    send("exit")
                    self.assertEqual(p.wait(timeout=5),0)
                finally:
                    if p.poll() is None:
                        p.kill()


if __name__ == "__main__":
    unittest.main()
