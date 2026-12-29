from contextlib import chdir, redirect_stderr, redirect_stdout
import hashlib
import importlib.util
from io import BytesIO, StringIO
import json
import os
from pathlib import Path
import shlex
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

from scripts import build_compiler, build_goose_cli, test_compiler
from scripts.compiler_gate_state import failed_guest_files, file_digest, input_digest, recent_failures
from scripts.compiler_lease import CompilerBusyError, compiler_lease
from scripts.compiler_phase import Cancellation, Phase, run_phase, together
from scripts.integration.project_client import (
    MAX_FRAME_BYTES, ProjectClient, ProjectProtocolError, WASM_HEADER, encode_frame, read_frame,
)

ROOT = Path(__file__).resolve().parents[2]
RELEASE = ROOT / build_compiler.RELEASE_COMPILER


class BuildTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "linux", "needs Linux PATH lookup")
    def test_cli_relative_path_keeps_caller_compiler(self):
        with tempfile.TemporaryDirectory() as temp, chdir(temp), patch.object(build_goose_cli, "OUT", Path(temp)):
            stage = Path(temp) / "stage"
            stage.mkdir()
            source = stage / "cli.c"
            source.touch()
            for entry in ("localbin", ""):
                with self.subTest(entry=entry):
                    compiler = Path(entry) / "clang"
                    compiler.parent.mkdir(exist_ok=True)
                    compiler.write_text("#!/bin/sh\necho selected\n")
                    compiler.chmod(0o755)
                    with patch.dict(os.environ, PATH=entry + os.pathsep + os.environ["PATH"]):
                        generated = build_goose_cli.cli_object(stage, "-O2")
                        self.assertEqual(generated, source)
                        self.assertEqual(subprocess.check_output(["clang", generated]), b"selected\n")

    @unittest.skipUnless(sys.platform == "linux" and shutil.which("clang"), "needs Linux Clang")
    def test_cli_includes_resolve_from_caller(self):
        path = os.pathsep.join(map(os.path.abspath, os.get_exec_path()))
        with tempfile.TemporaryDirectory() as temp, chdir(temp), patch.object(build_goose_cli, "OUT", Path(temp)):
            stage = Path(temp) / "stage"
            stage.mkdir()
            source = stage / "cli.c"
            source.write_text("#include <marker.h>\nint main(void) { return MARKER; }\n")
            for directory, value in ((Path(temp), 42), (stage, 11)):
                (directory / "headers").mkdir()
                for folder in (directory, directory / "headers"):
                    (folder / "marker.h").write_text(f"#define MARKER {value}\n")

            def compile_and_run(unit):
                subprocess.run(["clang", "-O2", unit, "-pthread", "-o", "probe"], check=True)
                return subprocess.run(["./probe"]).returncode

            missing = str(stage / "missing")
            with patch.dict(os.environ, PATH=path, CPATH=missing, C_INCLUDE_PATH=missing):
                for key in ("CPATH", "C_INCLUDE_PATH"):
                    for entry in ("headers", os.pathsep + missing):
                        with self.subTest(key=key, entry=entry), patch.dict(os.environ, {key: entry}):
                            self.assertEqual(compile_and_run(source), 42)
                            generated = build_goose_cli.cli_object(stage, "-O2")
                            self.assertEqual(compile_and_run(generated), 42)

    @unittest.skipUnless(sys.platform == "linux" and shutil.which("clang"), "needs Linux Clang")
    def test_cli_object_reuse_and_invalidation(self):
        path = os.pathsep.join(map(os.path.abspath, os.get_exec_path()))
        with tempfile.TemporaryDirectory() as temp, patch.object(build_goose_cli, "OUT", Path(temp)), \
                patch.dict(os.environ, PATH=path, CPATH=temp, C_INCLUDE_PATH=temp):
            root = Path(temp)

            def build(directory, value, opt="-O2", expression="VALUE", *, hit=False):
                stage = root / directory
                stage.mkdir()
                (stage / "cli.c").write_text(
                    f'#include "value.h"\nint f(void) {{ return {expression}; }}\n')
                (stage / "value.h").write_text(f"#define VALUE {value}\n")
                with patch.object(subprocess, "run", wraps=subprocess.run) as run:
                    data = build_goose_cli.cli_object(stage, opt).read_bytes()
                commands = [call.args[0] for call in run.call_args_list]
                compiles = [cmd for cmd in commands if "-c" in cmd and "-###" not in cmd]
                self.assertEqual(len(compiles), 0 if hit else 1, directory)
                return data

            first = build("first", 1)
            self.assertEqual(build("second", 1, hit=True), first)
            self.assertNotEqual(build("header", 2), first)
            changed = build("source", 2, expression="VALUE + 1")
            build("debug", 2, "-O0", "VALUE + 1")
            self.assertEqual(build("release", 2, expression="VALUE + 1", hit=True), changed)
            cache = root / "cli-O2.cache"
            cache.write_bytes(cache.read_bytes()[:-1])
            self.assertEqual(build("damaged", 2, expression="VALUE + 1"), changed)
            with patch.object(Path, "read_bytes", autospec=True, side_effect=PermissionError):
                # Cache reads and publishing are optional. Clang still writes the object.
                stage = root / "denied"
                stage.mkdir()
                (stage / "cli.c").write_text("int f(void) { return 1; }\n")
                obj = build_goose_cli.cli_object(stage, "-O2")
            self.assertTrue(obj.is_file())
            cache.unlink()
            cache.mkdir()  # Neither readable as a file nor replaceable by one.
            self.assertEqual(build("unavailable", 1), first)

    def test_generated_program_cache(self):
        spec = importlib.util.spec_from_file_location("compiler_build", ROOT / "compiler-goose/build.py")
        driver = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(driver)
        with tempfile.TemporaryDirectory() as temp:
            build = Path(temp)
            source = build / "squid_goose.c"
            source.write_bytes(b"first")

            def compile_object(stage, command, timeout):
                Path(command[-1]).write_bytes(source.read_bytes())

            def program(opt="-O2", cc="clang"):
                return driver.cached_object("compile program", source, build, [cc], [opt], cc, 10)

            with patch.object(driver, "call", side_effect=compile_object) as compile:
                first = program()
                self.assertEqual(program(), first)
                self.assertEqual(compile.call_count, 1)
                self.assertNotEqual(program("-O0"), first)
                self.assertNotEqual(program(cc="other"), first)
                source.write_bytes(b"other")
                self.assertEqual(program().read_bytes(), b"other")
                self.assertEqual(first.read_bytes(), b"first")
                self.assertEqual(compile.call_count, 4)

    def test_build_commands(self):
        build = ["sh", "compiler-goose/build.sh"]
        self.assertEqual(build_compiler.build_command(), [*build, "--release"])
        self.assertEqual(build_compiler.build_command("dev"),
                         [*build, "--output", build_compiler.DEVELOPMENT_COMPILER])
        self.assertNotEqual(build_compiler.DEVELOPMENT_COMPILER, build_compiler.RELEASE_COMPILER)
        self.assertEqual(build_compiler.build_command("pgo", ["--output", "a path"]),
                         [*build, "--pgo", "--output", "a path"])

    @unittest.skipIf(os.name == "nt", "requires the build shell")
    def test_forwarded_arguments_and_unknown_argument_diagnostic(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            build = root / "compiler-goose"
            build.mkdir()
            driver = build / "driver.py"
            driver.write_text(
                "import argparse, json, pathlib\n"
                "p = argparse.ArgumentParser()\n"
                "p.add_argument('--release', action='store_true')\n"
                "p.add_argument('--output')\n"
                "p.add_argument('--cflag')\n"
                "a = p.parse_args()\n"
                "assert pathlib.Path('build/compiler-check.lock/owner.json').is_file()\n"
                "pathlib.Path('received.json').write_text(json.dumps(vars(a)))\n"
            )
            (build / "build.sh").write_text(f'exec {shlex.quote(sys.executable)} compiler-goose/driver.py "$@"\n')
            with patch.object(build_compiler, "ROOT", root), redirect_stdout(StringIO()):
                self.assertEqual(build_compiler.main(["--dev", "--cflag=-g", "--output", "a path"]), 0)
                self.assertEqual(json.loads((root / "received.json").read_text()),
                                 {"release": False, "output": "a path", "cflag": "-g"})
                with redirect_stderr(StringIO()) as stderr:
                    self.assertNotEqual(build_compiler.main(["--incremental"]), 0)
                self.assertIn("unrecognized arguments: --incremental", stderr.getvalue())
            self.assertFalse((root / "build/compiler-check.lock").exists())

    def test_lease_fails_fast_and_recovers_dead_owner(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            directory = root / "build/compiler-check.lock"
            with compiler_lease(root):
                owner = json.loads((directory / "owner.json").read_text())
                self.assertEqual(owner["pid"], os.getpid())
                with self.assertRaisesRegex(CompilerBusyError, "no build was queued"):
                    with compiler_lease(root):
                        self.fail("duplicate lease")
            self.assertFalse(directory.exists())
            directory.mkdir()
            child = subprocess.Popen([sys.executable, "-c", "pass"])
            child.wait()
            old_owner = json.dumps({"pid": child.pid, "started": "old"})
            (directory / "owner.json").write_text(old_owner)
            with compiler_lease(root):
                self.assertEqual(json.loads((directory / "owner.json").read_text())["pid"], os.getpid())
            digest = hashlib.sha256(old_owner.encode()).hexdigest()
            self.assertEqual((root / f"build/compiler-check.stale-{digest}/owner.json").read_text(), old_owner)

    def test_incomplete_lease_is_busy(self):
        with tempfile.TemporaryDirectory() as temp:
            (Path(temp) / "build/compiler-check.lock").mkdir(parents=True)
            with self.assertRaisesRegex(CompilerBusyError, "busy"):
                with compiler_lease(temp):
                    self.fail("took incomplete lease")


class StateTests(unittest.TestCase):
    def test_digests_are_buffered_and_detect_same_size_edits(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "input"
            missing = Path(temp) / "missing"
            for length in (0, 1, 65535, 65536, 65537, 1048575, 1048576, 1048577):
                with self.subTest(length=length):
                    data = (bytes(range(251)) * (length // 251 + 1))[:length]
                    path.write_bytes(data)
                    expected = hashlib.sha256(data).hexdigest()
                    self.assertEqual(file_digest(path), expected)
                    aggregate = hashlib.sha256()
                    aggregate.update((json.dumps(str(path), ensure_ascii=False) + expected).encode())
                    aggregate.update((json.dumps(str(missing), ensure_ascii=False) + "missing").encode())
                    self.assertEqual(input_digest([missing, path, path]), aggregate.hexdigest())
            previous = input_digest([path])
            info = path.stat()
            path.write_bytes(data[:-1] + bytes([data[-1] ^ 1]))
            os.utime(path, ns=(info.st_atime_ns, info.st_mtime_ns))
            self.assertNotEqual(input_digest([path]), previous)

    def test_failed_files_from_native_report(self):
        report = {"success": False, "failures": [
            "FAIL tests/lang/a.sq :: test: returned false",
            "FAIL tests/lang/a.sq: failed to compile",
            "FAIL tests/lang/a & b.sq (compile error):\nunknown method",
            "FAIL ../outside.sq: ignore",
            "FAIL tests/guest/old.test.ts: ignore",
            "malformed entry",
        ]}
        self.assertEqual(failed_guest_files(report, ROOT), ["tests/lang/a & b.sq", "tests/lang/a.sq"])

    def test_recent_failures_recover_from_missing_or_bad_state(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "recent-failures.json"
            self.assertEqual(recent_failures(path), [])
            for invalid in ("{", '{"file":"a.sq"}'):
                path.write_text(invalid)
                self.assertEqual(recent_failures(path), [])
            path.write_text('["a.sq", "old.test.ts", null, 2]')
            self.assertEqual(recent_failures(path), ["a.sq"])

    def test_module_paths_may_start_with_fail(self):
        report = {"failures": [
            "FAIL broken.sq: compile failed {}",
            "FAIL accepted.sq: expected rejection {}",
            "FAIL tests/case.sq:1 :: label.sq: compile failed details",
        ]}
        self.assertEqual(failed_guest_files(report, ROOT),
                         ["FAIL accepted.sq", "FAIL broken.sq", "tests/case.sq"])


class PhaseTests(unittest.TestCase):
    @unittest.skipIf(os.name == "nt", "requires POSIX process groups")
    def test_phase_budget_kills_descendant_and_preserves_partial_logs(self):
        with tempfile.TemporaryDirectory() as directory:
            ready = Path(directory) / "ready"
            escaped = Path(directory) / "escaped"
            child = ("import signal,time,pathlib,sys\n"
                     "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
                     "print('descendant started', flush=True)\n"
                     "pathlib.Path(sys.argv[1]).touch()\n"
                     "time.sleep(1)\n"
                     "pathlib.Path(sys.argv[2]).touch()\n")
            parent = ("import subprocess,sys\n"
                      "print('parent started', flush=True)\n"
                      "subprocess.run([sys.executable, '-c', *sys.argv[1:]], check=True)\n")
            token = Cancellation()
            phases = []
            worker = threading.Thread(target=lambda: phases.append(run_phase(
                "slow", [sys.executable, "-c", parent, child, str(ready), str(escaped)],
                directory, seconds=10, cancellation=token,
            )))
            with redirect_stdout(StringIO()), redirect_stderr(StringIO()):
                worker.start()
                try:
                    deadline = time.monotonic() + 5
                    while not ready.exists() and time.monotonic() < deadline:
                        time.sleep(0.01)
                    self.assertTrue(ready.exists(), "descendant did not become ready")
                    token.deadline = time.monotonic()
                finally:
                    if token.deadline is None:
                        token.cancel()
                    worker.join(timeout=5)
            self.assertFalse(worker.is_alive())
            phase, = phases
            self.assertEqual((phase.code, phase.stopped), (124, "budget"))
            self.assertLess(phase.wall_seconds, 10)
            log = Path(phase.stdout).read_text()
            self.assertIn("parent started", log)
            self.assertIn("descendant started", log)
            time.sleep(1)
            self.assertFalse(escaped.exists())

    def test_real_elapsed_phase_deadline_and_spawn_failure(self):
        with tempfile.TemporaryDirectory() as directory, \
             redirect_stdout(StringIO()), redirect_stderr(StringIO()):
            phase = run_phase("timer", [sys.executable, "-c", "import time; time.sleep(10)"],
                              directory, seconds=0.01)
            self.assertEqual((phase.code, phase.stopped), (124, "budget"))
            missing = run_phase("missing", [str(Path(directory) / "not-present")], directory)
            self.assertEqual(missing.code, 127)
            self.assertIn("not-present", Path(missing.stderr).read_text())

    def test_parallel_failure_waits_for_sibling_cleanup(self):
        with tempfile.TemporaryDirectory() as directory:
            token = Cancellation()
            phases = []
            ready = Path(directory) / "ready"

            def fail():
                deadline = time.monotonic() + 5
                while not ready.exists() and time.monotonic() < deadline:
                    time.sleep(0.01)
                if not ready.exists():
                    raise RuntimeError("sibling did not start")
                raise RuntimeError("release failed")

            def slow():
                phases.append(run_phase("native", [
                    sys.executable, "-c",
                    "import pathlib,sys,time; pathlib.Path(sys.argv[1]).touch(); time.sleep(10)",
                    str(ready),
                ], directory, cancellation=token, seconds=10))

            with redirect_stdout(StringIO()), redirect_stderr(StringIO()):
                with self.assertRaisesRegex(RuntimeError, "release failed"):
                    together([fail, slow], token, workers=2)
            self.assertEqual((phases[0].code, phases[0].stopped), (130, "cancelled"))


class GatePlanTests(unittest.TestCase):
    def test_full_gate_orders_native_phases_and_parallel_references(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "tests/lang").mkdir(parents=True)
            (root / "tests/lang/sample.sq").touch()
            steps = test_compiler.plan(test_compiler.parse_args(["--jobs", "4"]), root)
        expected = ["harness", "release-build", "goose-host-build", "verify-goosehash_constants", "verify-lexer_pow10"]
        references = [name for name, _ in test_compiler.REFERENCE_CHECKS]
        native = ["cli-build", "cli-test", "host-test", "editor-corpus", "cli-integration",
                  "language-spec", "guest-rejections", "guests-std", "guests-lang"]
        self.assertEqual([step.name for step in steps], [*expected, *references, *native])
        self.assertEqual(steps[0].command,
                         ["python3", "-m", "unittest", "discover", "-s", "tests/tooling", "-p", "test_*.py"])
        self.assertEqual(steps[1].command[-1], "--release")
        by_name = {step.name: step.command for step in steps}
        self.assertEqual(by_name["cli-build"], ["python3", "scripts/build_goose_cli.py"])
        self.assertEqual(by_name["cli-test"], ["python3", "tools/squid-cli-goose/test.py"])
        self.assertEqual(by_name["language-spec"], ["node", "--test", *sorted(path.relative_to(ROOT).as_posix()
                                                    for path in (ROOT / "tests/spec").glob("*.test.mjs"))])
        self.assertEqual(next(step.compiler for step in steps if step.name == "language-spec"),
                         build_compiler.RELEASE_COMPILER)
        self.assertEqual([[step.name for step in group] for group in test_compiler.group_steps(steps)],
                         [[name] for name in expected] + [references] + [[name] for name in native])
        self.assertEqual([step.command[-1] for step in steps if step.parallel_group], ["2", "1", "1"])
        self.assertEqual(steps[-1].guests, ("tests/lang",))
        self.assertEqual(steps[-1].compiler, build_compiler.RELEASE_COMPILER)

    def test_tooling_and_reference_sources_exist(self):
        for _, script in test_compiler.REFERENCE_CHECKS:
            self.assertTrue((ROOT / script).is_file())
        for test in ("test_scripts.py", "test_helix_languages.py"):
            self.assertTrue((ROOT / "tests/tooling" / test).is_file())
        self.assertTrue((ROOT / "tests/std").is_dir())
        steps = test_compiler.plan(test_compiler.parse_args([]))
        if (ROOT / "compiler-goose/tools/verify_bytes_pow10.py").is_file():
            self.assertIn("verify-bytes_pow10", [step.name for step in steps])

    def test_preflight_before_cli_tests_preserves_every_gate(self):
        for flags in ([], ["--skip-build"]):
            with self.subTest(flags=flags):
                args = test_compiler.parse_args(flags)
                steps = test_compiler.plan(args, preflight=["tests/std/a.sq"])
                names = [step.name for step in steps]
                i = names.index("preflight-regressions")
                self.assertEqual(names[i + 1], "cli-test")
                self.assertEqual(names[i - 1], "reference-fixtures" if flags else "cli-build")
                self.assertEqual(steps.pop(i).guests, ("tests/std/a.sq",))
                self.assertEqual(steps, test_compiler.plan(args))

    def test_remember_compile_and_rejection_failures_for_preflight(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            state = root / "failures.json"
            stdout = root / "guest.json"
            for name in ("broken file.sq", "accepted.sq"):
                (root / name).touch()
            stdout.write_text(json.dumps({"success": False, "failures": [
                'broken file.sq: compile failed {"kind":"diagnostic","filename":"other.sq"}',
                'accepted.sq: expected rejection {"kind":"compilation"}',
                '../outside.sq: compile failed {}',
                'gone.sq: compile failed {}',
                'unrelated.sq: unknown failure',
            ]}))
            phase = Phase("guests", [], 0.1, 1, str(stdout), "")
            step = test_compiler.Step("guests", [], guests=(".",))
            with redirect_stderr(StringIO()) as stderr:
                test_compiler.update_recent_failures(state, phase, step, root)
            self.assertIn("Saved for preflight: accepted.sq, broken file.sq", stderr.getvalue())
            self.assertEqual(recent_failures(state), ["accepted.sq", "broken file.sq", "gone.sq"])
            self.assertEqual(test_compiler.collect_preflight(root, state, ["accepted.sq"]),
                             ["accepted.sq", "broken file.sq"])

    def test_guest_mode_uses_release_and_tests_cli(self):
        args = test_compiler.parse_args(["--guest", "--jobs", "1", "--filter", "name", "a.sq"])
        guests, cli = test_compiler.plan(args)
        self.assertEqual(guests.guests, ("a.sq",))
        self.assertEqual(guests.compiler, build_compiler.RELEASE_COMPILER)
        self.assertEqual(guests.command[-4:], ["--filter", "name", "--", "a.sq"])
        self.assertIn("1", guests.command)
        self.assertEqual(cli.command, ["python3", "tools/squid-cli-goose/test.py"])

    def test_debug_build_supports_default_and_named_tests(self):
        steps = test_compiler.plan(test_compiler.parse_args(["--dev"]))
        self.assertEqual([step.name for step in steps], ["development-build", "goose-host-build", "cli-build", "focused-guests"])
        self.assertEqual(steps[0].command[-2:], ["--output", build_compiler.DEVELOPMENT_COMPILER])
        self.assertEqual(steps[-1].guests, ("tests/std",))
        self.assertEqual(steps[-1].compiler, build_compiler.DEVELOPMENT_COMPILER)
        steps = test_compiler.plan(test_compiler.parse_args(["--dev", "a.sq", "--skip-build", "b.sq"]))
        self.assertEqual(len(steps), 1)
        self.assertEqual(steps[0].guests, ("a.sq", "b.sq"))

    def test_test_command_preserves_file_arguments(self):
        command = test_compiler.test_command("squid", ["a space.sq"], 2)
        self.assertEqual(command, ["squid", "test", "--jobs", "2", "--bail", "--json", "--", "a space.sq"])

    def test_invalid_cli_combinations(self):
        for args, message in (
            (["--filter", "name"], "cannot be filtered"),
            (["tests/std/a.sq"], "cannot be filtered"),
            (["--dev", "--guest"], "not allowed with"),
            (["--guest", "notes.md"], "Expected a test file"),
            (["--jobs", str(test_compiler.MAX_JOBS + 1)], "--jobs must be 1 through"),
            (["--phase-seconds", "nan"], "--phase-seconds must be positive"),
        ):
            with self.subTest(args=args), redirect_stderr(StringIO()) as stderr:
                with self.assertRaises(SystemExit) as failure:
                    test_compiler.parse_args(args)
                self.assertEqual(failure.exception.code, 2)
                self.assertIn(message, stderr.getvalue())

    def test_gate_records_timing_and_remembers_then_clears_failure(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            compiler = root / build_compiler.DEVELOPMENT_COMPILER
            compiler.parent.mkdir(parents=True)
            compiler.touch()
            sample = root / "a.sq"
            sample.touch()
            args = test_compiler.parse_args(["--dev", "--skip-build", "a.sq", "--timings-dir", "timings"])

            def fake_phase(name, command, directory, cwd, env, **_):
                self.assertEqual(env["SQUIDC_BIN"], str(compiler))
                self.assertTrue((root / "build/compiler-check.lock/owner.json").is_file())
                code = int(fake_phase.fails)
                stdout, stderr = directory / "guest.stdout.log", directory / "guest.stderr.log"
                stdout.write_text(json.dumps({
                    "success": not code, "failures": ["FAIL a.sq :: example: failed"] if code else [],
                }))
                stderr.touch()
                return Phase(name, command, 0.1, code, str(stdout), str(stderr))

            fake_phase.fails = True
            with patch.object(test_compiler, "run_phase", fake_phase), \
                 redirect_stdout(StringIO()), redirect_stderr(StringIO()):
                with self.assertRaisesRegex(test_compiler.GateFailure, "focused-guests failed"):
                    test_compiler.run_gate(args, root)
                timing = root / "timings/timings.json"
                failures = root / "timings/recent-failures.json"
                report = json.loads(timing.read_text())
                self.assertFalse(report["success"])
                self.assertEqual(report["active"], [])
                self.assertEqual(report["phases"][0]["code"], 1)
                self.assertEqual(recent_failures(failures), ["a.sq"])
                fake_phase.fails = False
                test_compiler.run_gate(args, root)
                self.assertTrue(json.loads(timing.read_text())["success"])
                self.assertEqual(recent_failures(failures), [])


class ProjectClientTests(unittest.TestCase):
    def test_wire_frame_utf8_and_limits(self):
        metadata = {"kind": "build", "sources": [{"path": "/é.sq"}]}
        frame = b"".join(encode_frame(metadata, [b"\x00\xff"]))
        metadata_len, payload_len = struct.unpack_from("<II", frame)
        self.assertEqual(len(frame), 8 + metadata_len + payload_len)
        self.assertIn("é".encode(), frame)
        self.assertEqual(read_frame(BytesIO(frame)), (metadata, b"\x00\xff"))
        with self.assertRaisesRegex(ProjectProtocolError, "truncated"):
            read_frame(BytesIO(frame[:-1]))
        with self.assertRaisesRegex(ProjectProtocolError, "limits"):
            read_frame(BytesIO(struct.pack("<II", 20, MAX_FRAME_BYTES)))

    @unittest.skipIf(os.name == "nt", "test wire peer uses a shebang")
    def test_version_two_greeting_and_timed_out_build(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            executable = directory / "peer"
            executable.write_text(
                f"#!{sys.executable}\n"
                "import sys,time\n"
                f"sys.path.insert(0, {str(ROOT)!r})\n"
                "from scripts.integration.project_client import encode_frame, read_frame, MAX_FRAME_BYTES\n"
                "def send(meta):\n"
                "    sys.stdout.buffer.write(b''.join(encode_frame(meta)))\n"
                "    sys.stdout.buffer.flush()\n"
                "send(dict(kind='hello', protocol='squid-project', version=2, maxFrameBytes=MAX_FRAME_BYTES, "
                "compilerIdentity='a'*64, capabilities=['project-build','utf8_bytes','abort-disposes-process']))\n"
                "request, _ = read_frame(sys.stdin.buffer)\n"
                "assert request['version'] == 2\n"
                "send(dict(kind='open', id=request['id'], epoch='test', revision=0))\n"
                "read_frame(sys.stdin.buffer)\n"
                "time.sleep(10)\n",
            )
            executable.chmod(0o755)
            with ProjectClient(executable=executable, entry=directory / "main.sq") as client:
                self.assertEqual(client.compiler_identity, "a" * 64)
                with self.assertRaisesRegex(TimeoutError, "Project build timed out"):
                    client.build(timeout_ms=50)
                with self.assertRaisesRegex(ProjectProtocolError, "closed"):
                    client.build()

    @unittest.skipUnless(RELEASE.is_file(), "release compiler is not built")
    def test_live_compile_overlay_diagnostics_and_recovery(self):
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp) / "main.sq"
            original = "io answer (): U32 => 42\n"
            source.write_text(original, encoding="utf-8")
            with ProjectClient(executable=RELEASE, entry=source, std_root=ROOT / "std",
                               prelude=ROOT / "std/prelude.sq", native_assets={},
                               profile_backend=True, profile_trace=True) as client:
                self.assertRegex(client.compiler_identity, r"^[0-9a-f]{64}$")
                first = client.build()
                self.assertTrue(first.success, first.diagnostics)
                self.assertEqual(first.revision, 1)
                self.assertTrue(first.wasm.startswith(WASM_HEADER))
                self.assertEqual(first.diagnostics, [])
                self.assertGreater(len(first.wasm), len(WASM_HEADER))

                edited = client.build(sources={source: "// café\n" + original.replace("42", "43")})
                self.assertTrue(edited.success, edited.diagnostics)
                self.assertEqual(edited.revision, 2)
                self.assertNotEqual(first.wasm, edited.wasm)

                failed = client.build(sources={source: original.replace("42", "missing_name")})
                self.assertFalse(failed.success)
                self.assertEqual(failed.wasm, b"")
                self.assertEqual(failed.revision, edited.revision)
                self.assertEqual(failed.diagnostics[0]["filename"], str(source))
                self.assertEqual(failed.diagnostics[0]["offset_encoding"], "utf8_bytes")
                self.assertIn("missing_name", failed.diagnostics[0]["message"])

                recovered = client.build()
                self.assertTrue(recovered.success, recovered.diagnostics)
                self.assertEqual(recovered.revision, 3)
                self.assertEqual(recovered.wasm, first.wasm)
                self.assertEqual(source.read_text(encoding="utf-8"), original)
                client.close()
                self.assertTrue(client.profile_progress["events"])

    @unittest.skipUnless(RELEASE.is_file(), "release compiler is not built")
    def test_live_native_asset_payload_is_split_from_wasm(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            entry = root / "main.sq"
            asset = root / "a.bin"
            entry.write_text('import * as a from "./a.bin"\n'
                             'io const answer = case a.content of\n  $a.Content id => id\n')
            asset.write_bytes(b"\x00\xff\xfe")
            options = {"imports": [{"module": "a.bin.sq", "path": "a.bin", "kind": "reference",
                                    "type": "Content", "export": "content"}]}
            with ProjectClient(executable=RELEASE, entry=entry, std_root=ROOT / "std",
                               prelude=ROOT / "std/prelude.sq", native_assets=options) as client:
                first = client.build()
                self.assertTrue(first.success, first.diagnostics)
                item, = first.assets
                self.assertEqual(item["path"], str(asset))
                self.assertEqual(item["bytes"], b"\x00\xff\xfe")
                self.assertEqual(item["start"], len(first.wasm))
                self.assertEqual(item["sha256"], hashlib.sha256(item["bytes"]).hexdigest())

                edited = client.build(asset_sources={"a.bin": b"\xff\x00"})
                self.assertTrue(edited.success, edited.diagnostics)
                self.assertEqual(edited.revision, 2)
                self.assertEqual(edited.assets[0]["bytes"], b"\xff\x00")
                self.assertEqual(first.assets[0]["bytes"], asset.read_bytes())


class NativeTests(unittest.TestCase):
    """The compiler's C sources that share memory between processes."""

    def run_native(self, name, *sources, flags=()):
        native = ROOT / "compiler-goose/native"
        with tempfile.TemporaryDirectory() as work:
            program = Path(work) / name
            subprocess.run(["clang", "-std=gnu11", "-D_GNU_SOURCE", "-O1", "-pthread", "-I", native, *flags,
                            native / "tests" / f"{name}.c", *sources, "-o", program], check=True)
            subprocess.run([program], check=True, timeout=30)

    def test_queue(self):
        with tempfile.TemporaryDirectory() as work:
            clock = Path(work) / "clock.c"
            clock.write_text("#include <stdint.h>\n#include <time.h>\n"
                             "uint64_t squid_clock_ns(void) { struct timespec now; clock_gettime(CLOCK_MONOTONIC, &now);"
                             " return (uint64_t)now.tv_sec * 1000000000 + now.tv_nsec; }\n")
            self.run_native("persistent_queue_test", clock, flags=["-DPERSIST_WHITEBOX"])

    def test_allocation_observer(self):
        self.run_native("allocation_observer_test", ROOT / "compiler-goose/native/allocation_observer.c")
