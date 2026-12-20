"""Run Squid fixtures through the public compiler and Wasm execution boundary."""

import concurrent.futures
import json
from pathlib import Path
import tempfile
import unittest

from support import COMPILER, HERE, ROOT, ProjectClient, cli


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
