"""Regression for retaining native visitor closures throughout a project session."""

from pathlib import Path
import tempfile
import unittest

from support import COMPILER, ROOT, ProjectClient, cli
from scripts.integration.measure_project_memory import resident, scan_sources


class ProjectMemoryTests(unittest.TestCase):
    def test_repeated_fresh_emission_releases_traversal_state(self):
        folder = Path(self.enterContext(tempfile.TemporaryDirectory()))
        entry = folder / "main.sq"
        original, changed = scan_sources()
        entry.write_text(original)
        options = dict(executable=COMPILER, entry=entry, std_root=ROOT / "std",
                       prelude=ROOT / "std/prelude.sq", frontend_workers=1)
        edit = {entry: changed}
        with ProjectClient(**options) as clean:
            expected = clean.build(sources=edit)
            self.assertTrue(expected.success, expected.diagnostics)
        with ProjectClient(**options) as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            self.assertNotEqual(first.wasm, expected.wasm)
            bad = server.build(sources={entry: changed.replace("x + n", "x + unknown_value")})
            self.assertFalse(bad.success)
            self.assertEqual(bad.revision, first.revision)
            self.assertEqual(server.build().wasm, first.wasm)
            samples = []
            for _ in range(8):
                update = server.build(sources=edit)
                self.assertEqual(update.wasm, expected.wasm, update.diagnostics)
                restored = server.build()
                self.assertEqual(restored.wasm, first.wasm, restored.diagnostics)
                samples.append(resident(server.pid).get("RssAnonKiB"))

            # Compare the same committed revision shape after two warmup cycles.
            # The old visitors kept ~19 MiB across the next six pairs on Linux.
            # Leave room for allocator and page-accounting variability.
            if None not in samples:
                self.assertLess(samples[-1] - samples[1], 8 * 1024, samples)

        value = 17
        for j in range(32):
            for x in (17, 1, 2, 3):
                for k in range(10):
                    value = (value * 31 + x + j + k) & 0xffffffff
            value = (value + j) & 0xffffffff
        wasm = folder / "run.wasm"
        for module, answer in ((first.wasm, value), (expected.wasm, value + 17)):
            wasm.write_bytes(module)
            self.assertEqual(cli("run", wasm, "run", "17"), str(answer & 0xffffffff))
