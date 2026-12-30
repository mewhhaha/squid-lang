"""Regression for retaining native visitor closures throughout a project session."""

from pathlib import Path
import tempfile
import unittest

from support import COMPILER, ROOT, ProjectClient, cli
from scripts.integration.measure_project_memory import (
    json_asset_sources, nested_type_sources, prepare_json_asset, resident, scan_sources,
)


class ProjectMemoryTests(unittest.TestCase):
    def check_repeated_edits(self, original, changed, rejected, answers, *, json_asset=False):
        folder = Path(self.enterContext(tempfile.TemporaryDirectory()))
        if json_asset:
            entry, leaf, native_assets = prepare_json_asset(folder)
        else:
            entry = leaf = folder / "main.sq"
            native_assets = None
        leaf.write_text(original)
        options = dict(executable=COMPILER, entry=entry, std_root=ROOT / "std",
                       prelude=ROOT / "std/prelude.sq", frontend_workers=1, native_assets=native_assets)
        overlay = "asset_sources" if json_asset else "sources"
        edit = {overlay: {leaf: changed}}
        with ProjectClient(**options) as clean:
            expected = clean.build(**edit)
            self.assertTrue(expected.success, expected.diagnostics)
        with ProjectClient(**options) as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            self.assertNotEqual(first.wasm, expected.wasm)
            bad = server.build(**{overlay: {leaf: rejected}})
            self.assertFalse(bad.success)
            if json_asset:
                self.assertEqual(bad.diagnostics[0]["code"], "asset_json")
            self.assertEqual(bad.revision, first.revision)
            self.assertEqual(server.build().wasm, first.wasm)
            samples = []
            for _ in range(8):
                update = server.build(**edit)
                self.assertEqual(update.wasm, expected.wasm, update.diagnostics)
                restored = server.build()
                self.assertEqual(restored.wasm, first.wasm, restored.diagnostics)
                samples.append(resident(server.pid).get("RssAnonKiB"))

            # Compare the same committed revision shape after two warmup cycles.
            # The old visitors kept 13–19 MiB across the next six pairs on Linux.
            # Leave room for allocator and page-accounting variability.
            if None not in samples:
                self.assertLess(samples[-1] - samples[1], 8 * 1024, samples)
            server.close()

        wasm = folder / "run.wasm"
        for module, answer in zip((first.wasm, expected.wasm), answers, strict=True):
            wasm.write_bytes(module)
            self.assertEqual(cli("run", wasm, "run", "17"), str(answer & 0xffffffff))

    def test_repeated_fresh_emission_releases_traversal_state(self):
        original, changed = scan_sources()
        value = 17
        for j in range(32):
            for x in (17, 1, 2, 3):
                for k in range(10):
                    value = (value * 31 + x + j + k) & 0xffffffff
            value = (value + j) & 0xffffffff
        self.check_repeated_edits(original, changed, changed.replace("x + n", "x + unknown_value"),
                                  (value, value + 17))

    def test_repeated_checks_release_nested_type_rewrites(self):
        original, changed = nested_type_sources()
        self.check_repeated_edits(original, changed, changed.replace("p0.apply", "p0.missing"), (18, 19))

    def test_repeated_catalog_edits_release_json_reader_state(self):
        original, changed = json_asset_sources()
        self.check_repeated_edits(original, changed, changed[:-1], (18, 17), json_asset=True)

    def test_parallel_eight_worker_catalog_edits_and_recovery(self):
        folder = Path(self.enterContext(tempfile.TemporaryDirectory()))
        imports, terms, asset_imports = [], [], []
        changed_overlays = {}
        for i in range(24):
            name = f"cat_{i}.json"
            leaf = folder / name
            orig = f'{{"meshes": ["a_{i}.mesh.json", "b_{i}.mesh.json"], "metadata": [{{"id": {i}}}]}}\n'
            mod = f'{{"meshes": ["b_{i}.mesh.json", "a_{i}.mesh.json"], "metadata": [{{"id": {i}}}]}}\n'
            leaf.write_text(orig)
            imports.append(f'import * as c{i} from "./{name}"')
            terms.append(f"(c{i}.meshes).b_{i}")
            asset_imports.append(dict(path=name, module=name + ".sq", kind="catalog"))
            changed_overlays[leaf] = mod
        entry = folder / "main.sq"
        entry.write_text("\n".join(imports) + "\nio run (n: U32): U32 => n + " + " + ".join(terms) + "\n")
        assets = dict(imports=asset_imports, roots=[])
        options = dict(executable=COMPILER, entry=entry, std_root=ROOT / "std",
                       prelude=ROOT / "std/prelude.sq", frontend_workers=8, native_assets=assets)
        with ProjectClient(**options) as clean:
            expected = clean.build(asset_sources=changed_overlays)
            self.assertTrue(expected.success, expected.diagnostics)
        with ProjectClient(**options) as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            bad_leaf = folder / "cat_17.json"
            bad = server.build(asset_sources={**changed_overlays, bad_leaf: '{"meshes": '})
            self.assertFalse(bad.success)
            self.assertEqual(bad.diagnostics[0]["code"], "asset_json")
            self.assertEqual(bad.revision, first.revision)
            recovered = server.build(asset_sources=changed_overlays)
            self.assertEqual(recovered.wasm, expected.wasm, recovered.diagnostics)
            undone = server.build()
            self.assertEqual(undone.wasm, first.wasm, undone.diagnostics)
            server.close()
        wasm = folder / "run.wasm"
        for module, answer in ((first.wasm, 17 + 24), (expected.wasm, 17)):
            wasm.write_bytes(module)
            self.assertEqual(cli("run", wasm, "run", "17"), str(answer))
