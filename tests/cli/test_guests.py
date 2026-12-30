"""Run Squid fixtures through the public compiler and Wasm execution boundary."""

import concurrent.futures
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from support import CLI, COMPILER, HERE, ROOT, ProjectClient, cli


class Guests(unittest.TestCase):
    def test_exports(self):
        calls = json.loads((HERE / "guest/calls.json").read_text())
        fixtures = {p.stem: p for p in (HERE / "guest").glob("*.sq")}
        runtime = {p.stem: p for p in (HERE / "runtime").glob("*.sq")}
        self.assertEqual(set(calls) - runtime.keys(), set(fixtures))

        def check(name):
            with tempfile.TemporaryDirectory() as work:
                wasm = Path(work) / "guest.wasm"
                if name in runtime:
                    cli("build", runtime[name], wasm, "--runtime-index-checks")
                else:
                    cli("build", fixtures[name], wasm)
                for *args, expected in calls[name]:
                    if expected == "!trap":
                        cli("run", wasm, *args, status=3)
                    else:
                        self.assertEqual(cli("run", wasm, *args), expected, (name, args))

        with concurrent.futures.ThreadPoolExecutor(6) as pool:
            jobs = {name: pool.submit(check, name) for name in calls}
            for name, result in jobs.items():
                with self.subTest(name=name):
                    result.result()

    def test_effect_examples(self):
        results = {
            "generic_effects": {"answer": "42", "deferred": "7", "const_answer": "42",
                                "effect_count": "1", "reads_reader": "true", "reads_other": "false"},
            "host_io": {"mocked": "42", "uses_host": "true"},
            "host_capabilities": {"uses_host": "true"},
        }
        with tempfile.TemporaryDirectory() as work:
            wasm = Path(work) / "effects.wasm"
            for name, calls in results.items():
                with self.subTest(example=name):
                    cli("build", ROOT / "examples" / (name + ".sq"), wasm, "--no-cache")
                    for export, expected in calls.items():
                        self.assertEqual(cli("run", wasm, export), expected, export)

    def test_ecs_example(self):
        with tempfile.TemporaryDirectory() as work:
            wasm = Path(work) / "ecs.wasm"
            cli("build", ROOT / "examples/ecs.sq", wasm, "--no-cache")
            for ticks in [*range(65), 100, 256]:
                with self.subTest(ticks=ticks):
                    self.assertEqual(float(cli("run", wasm, "run", str(ticks))), 33 + 6 * ticks)
                    self.assertEqual(cli("run", wasm, "ghost_count", str(ticks)), "4" if ticks else "0")
            self.assertEqual(float(cli("run", wasm, "snapshot")), 6)
            for ticks in ("0", "1", "100"):
                self.assertEqual(cli("run", wasm, "incomplete_unchanged", ticks), "true")

    def test_persistent_rolling_windows(self):
        fixture = HERE / "compiler/cursor_forks_reference_summaries_and_noncommutative_groups.sq"
        with tempfile.TemporaryDirectory() as tmp:
            wasm = Path(tmp) / "rolling.wasm"
            cli("build", fixture, wasm)

            def call(name, arg):
                return json.loads(cli("run", wasm, name, str(arg)).removeprefix("#"))

            # Permutations compose in order. Exchanging any two operands can
            # change a window even when a test using addition would pass.
            permutations = [(0, 1, 2), (1, 0, 2), (2, 1, 0), (0, 2, 1), (1, 2, 0), (2, 0, 1)]
            for width in (1, 2, 3, 4, 5, 15, 16, 17, 31, 63, 128, 129, 257, 258):
                expected = []
                for start in range(258 - width):
                    p = (0, 1, 2)
                    for i in range(start, start + width):
                        p = tuple(p[j] for j in permutations[i % 6])
                    expected.append(9 * p[0] + 3 * p[1] + p[2])
                for name in ("monoid", "group"):
                    with self.subTest(name=name, width=width):
                        self.assertEqual(call(name, width), expected)
            for name in ("group", "monoid"):
                cli("run", wasm, name, "0", status=3)
            for width in (1, 2, 3, 7, 29):
                first = width * (width - 1) // 2
                for name in ("forks", "group_forks"):
                    self.assertEqual(call(name, width), [first, first + width, first + width, first + 2 * width])
            self.assertEqual(call("references", 257), list(range(3, 768, 3)))

    def test_retained_compilation(self):
        # Replacing the same entry stresses invalidation across unrelated programs.
        # Compare every result with a new process using a different worker count.
        for folder in ("compiler", "runtime"):
            paths = sorted((HERE / folder).glob("*.sq"))
            self.assertTrue(paths)
            with tempfile.TemporaryDirectory() as tmp:
                entry = Path(tmp) / "main.sq"
                options = dict(executable=COMPILER, entry=entry, std_root=ROOT / "std",
                               prelude=ROOT / "std/prelude.sq", runtime_index_checks=folder == "runtime")
                with ProjectClient(**options, frontend_workers=4, semantic_workers=4) as retained:
                    for path in paths:
                        with self.subTest(program=path.stem):
                            sources = {entry: path.read_text()}
                            with ProjectClient(**options, frontend_workers=1, semantic_workers=1) as cold:
                                reference = cold.build(sources=sources)
                            self.assertTrue(reference.success, reference.diagnostics)
                            build = retained.build(sources=sources)
                            self.assertTrue(build.success, build.diagnostics)
                            self.assertEqual(build.wasm, reference.wasm)
                            wasm = Path(tmp) / "output.wasm"
                            wasm.write_bytes(build.wasm)
                            cli("validate", wasm)
                    retained.close()

    def test_retained_simd_edits_match_scalar_results(self):
        # The four source pairs change the multiplier, scale or reduction step.
        sources = sorted((HERE / "compiler").glob("retained_simd_literal_edits_match_cold_oracle*.sq"))
        self.assertEqual(len(sources), 8)
        def expected(n):
            endpoints = []
            checksums = []
            for multiplier in (1664525, 1664527):
                state = 1
                checksum = 0
                for _ in range(n):
                    state = (state * multiplier + 1013904223) & 0xffffffff
                    checksum ^= state & 255
                first = multiplier + 1013904223
                endpoints.append(first ^ state)
                checksums.append(checksum)
            return endpoints + checksums + [2, 4, n, 5 * n]

        with tempfile.TemporaryDirectory() as work:
            entry = Path(work) / "main.sq"
            wasm = Path(work) / "guest.wasm"
            with ProjectClient(executable=COMPILER, entry=entry, std_root=ROOT / "std",
                               prelude=ROOT / "std/prelude.sq") as server:
                for index, path in enumerate(sources):
                    result = server.build(sources={entry: path.read_text()})
                    self.assertTrue(result.success, result.diagnostics)
                    wasm.write_bytes(result.wasm)
                    for n in (1, 4, 15, 16, 17, 33):
                        self.assertEqual(cli("run", wasm, "run", str(n)), str(expected(n)[index]), (path, n))

    def test_suites_are_private_and_trace_goes_to_stderr(self):
        suites = HERE / "guest/normal_builds_strip_tests_and_test_builds_emit_and_run_cases.sq"
        trace = HERE / "compiler/cli_trace_writes_dynamic_text_to_stderr_without_changing_results.sq"

        def traced(*args):
            return subprocess.run([CLI, *args], capture_output=True, text=True, check=True, timeout=30)

        with tempfile.TemporaryDirectory() as work:
            wasm = Path(work) / "normal.wasm"
            cli("build", suites, wasm)
            self.assertEqual(cli("exports", wasm).splitlines(), ["squid:abi v8", "  func prod (U32) -> U32"])
            cli("build", trace, wasm)
            result = traced("run", wasm, "main", "17")
            self.assertEqual(result.stdout, "18\n")
            self.assertEqual(result.stderr, "λ: [17, 18]\n")

        result = traced("test", suites, trace, "--json")
        self.assertEqual(result.stderr, "λ: [6, 7]\n")
        report = json.loads(result.stdout)
        self.assertTrue(report["success"], report["failures"])
        self.assertEqual(report["testsPassed"], 5)
        self.assertEqual(report["assertionsPassed"], 5)

    def test_runtime_checks(self):
        with tempfile.TemporaryDirectory() as tmp:
            source = HERE / "retained_builds_can_opt_into_runtime_checks.sq"
            wasm = Path(tmp) / "read.wasm"
            cli("build", source, wasm, "--runtime-index-checks")
            self.assertEqual(cli("run", wasm, "read", "1"), "9")
            cli("run", wasm, "read", "2", status=3)

    def test_shared_imports(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name, value in [("Left", 19), ("Right", 23)]:
                methods = "".join(
                    f"func {name}.method{i} (n: {name}) -> (x: U32) => return @u32.add x {value}\n"
                    for i in range(90))
                (root / f"{name.lower()}.sq").write_text(
                    f"type {name} is data = ${name} U32\n{methods}func make () => return ${name} 0\n")
            imports = []
            for i in range(16):
                source = 'import * as left from "./left"\n'
                receiver = "left"
                if i == 15:
                    source += 'import * as right from "./right"\n'
                    receiver = "right"
                (root / f"x{i}.sq").write_text(source + f"func make () => return {receiver}.make ()\n")
                imports.append(f'import * as x{i} from "./x{i}"\n')
            entry = root / "main.sq"
            entry.write_text("".join(imports) + 'io answer (): U32 => return @u32.add '
                             '(@type.call "method89" (x0.make ()) 0) (@type.call "method89" (x15.make ()) 0)\n')
            for workers in ("1", "4"):
                wasm = root / f"{workers}.wasm"
                cli("build", entry, wasm, "--frontend-workers", workers, "--prelude", "none")
                self.assertEqual(cli("run", wasm, "answer"), "42")
            self.assertEqual((root / "1.wasm").read_bytes(), (root / "4.wasm").read_bytes())


if __name__ == "__main__":
    unittest.main()
