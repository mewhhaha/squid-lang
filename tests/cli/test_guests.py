"""Run Squid fixtures through the public compiler and Wasm execution boundary."""

import concurrent.futures
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
CLI = HERE.parents[1] / "build/squid"


def cli(*args):
    proc = subprocess.run([CLI, *args], capture_output=True, text=True, timeout=60)
    if proc.returncode:
        raise AssertionError((args, proc.returncode, proc.stdout, proc.stderr))
    return proc.stdout.strip()


class Guests(unittest.TestCase):
    def test_exports(self):
        sources = HERE / "guest"
        calls = json.loads((sources / "calls.json").read_text())
        self.assertEqual(set(calls), {path.stem for path in sources.glob("*.sq")})

        def check(name):
            with tempfile.TemporaryDirectory() as work:
                wasm = Path(work) / "guest.wasm"
                cli("build", sources / (name + ".sq"), wasm)
                for *args, expected in calls[name]:
                    self.assertEqual(cli("run", wasm, *args), expected, (name, args))

        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            jobs = {name: pool.submit(check, name) for name in calls}
            for name, result in jobs.items():
                with self.subTest(name=name):
                    result.result()

    def test_runtime_checks(self):
        with tempfile.TemporaryDirectory() as tmp:
            source = HERE / "retained_builds_can_opt_into_runtime_checks.sq"
            wasm = Path(tmp) / "read.wasm"
            cli("build", source, wasm, "--runtime-index-checks")
            self.assertEqual(cli("run", wasm, "read", "1"), "9")
            trap = subprocess.run([CLI, "run", wasm, "read", "2"], capture_output=True, timeout=10)
            self.assertEqual(trap.returncode, 3)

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
