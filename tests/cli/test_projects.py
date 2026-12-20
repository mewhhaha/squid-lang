"""Retained edit, work budget and dependency archive regression laws."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from support import COMPILER, HERE, ROOT, ProjectClient, cli


class ProjectTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.entry = self.tmp / "main.sq"
        self.wasm = self.tmp / "answer.wasm"

    def session(self, **options):
        return ProjectClient(executable=COMPILER, entry=self.entry, std_root=ROOT / "std",
                             prelude=ROOT / "std/prelude.sq", **options)

    def test_retained_edits(self):
        for path in (HERE / "fixtures/edits").glob("*.sq"):
            (self.tmp / path.name).write_bytes(path.read_bytes())
        ordinary = ["767.5", "3.0", "4.0"]

        def observe(build, expected):
            self.assertTrue(build.success, build.diagnostics)
            self.wasm.write_bytes(build.wasm)
            self.assertEqual([cli("run", self.wasm, export, "2.5")
                              for export in ("score", "walked", "carried")], expected)

        scenarios = [
            ("robots", {"const floor_half": "// trivia 雪\nconst floor_half"}, ordinary),
            ("robots", {"60.0": "61.0"}, ["780.0", "3.0", "4.0"]),
            ("robots", {"depth + 0.5": "depth + 0.6"}, ["767.5", "3.0", "4.1"]),
            ("robots", {"floor phase": "ceil phase"}, ["767.5", "4.0", "4.0"]),
            ("robots", {"width: F32 }": "width: F32, spare: F32 }",
                        "width: carry.width }": "width: carry.width, spare: 0.0 }",
                        "width: 1.0 }": "width: 1.0, spare: 0.0 }",
                        "let $Carry { depth, width }": "let $Carry { depth, width, spare }"}, ordinary),
            ("math", {"a.x * b.x + a.y * b.y": "a.y * b.y + a.x * b.x"}, ordinary),
            ("math", {"const unit =": "const unused = func (x: F32) => return x + 1.0\nconst unit ="}, ordinary),
            ("robots", {"floor phase + 1.0": "floor phase + missing_value"}, None),
            ("robots", {"width: carry.width }": "width: carry }"}, None),
            ("main", {"robots.walk x": "robots.walk missing_value"}, None),
            ("hud", None, None),
        ]
        with self.session(frontend_workers=4, semantic_workers=4) as retained:
            baseline = retained.build()
            observe(baseline, ordinary)
            self.assertEqual(retained.build().stats["freshModules"], 0)
            for name, changes, expected in scenarios:
                with self.subTest(module=name, changes=changes):
                    path = self.tmp / (name + ".sq")
                    source = None
                    if changes:
                        source = path.read_text()
                        for before, after in changes.items():
                            self.assertEqual(source.count(before), 1)
                            source = source.replace(before, after)
                    revision = retained.revision
                    edit = retained.build(sources={path: source})
                    with self.session(frontend_workers=1) as cold:
                        fresh = cold.build(sources={path: source})
                    self.assertEqual(edit.success, expected is not None, edit.diagnostics)
                    self.assertEqual(edit.success, fresh.success)
                    self.assertEqual(edit.diagnostics, fresh.diagnostics)
                    self.assertEqual(edit.wasm, fresh.wasm)
                    self.assertEqual(edit.revision, revision + int(edit.success))
                    if expected:
                        observe(edit, expected)
                    else:
                        self.assertTrue(edit.diagnostics)
                        self.assertFalse(edit.wasm)
                    restored = retained.build()
                    self.assertEqual(restored.wasm, baseline.wasm)
                    observe(restored, ordinary)

    def test_worker_and_inference_identity(self):
        self.entry.write_text("io const answer = func () => return 42\n")
        options = dict(executable=COMPILER, entry=self.entry)
        with ProjectClient(**options) as server:
            identity = server.compiler_identity
            standard = server.build()
            self.assertTrue(standard.success)
        with ProjectClient(**options, inference_budget=1000000, frontend_workers=2, semantic_workers=2) as server:
            self.assertEqual(server.compiler_identity, identity)
            self.assertEqual(server.build().wasm, standard.wasm)
        with ProjectClient(**options, inference_budget=1) as server:
            self.assertNotEqual(server.compiler_identity, identity)
            failure = server.build()
            self.assertEqual(failure.diagnostics[0]["code"], "inference_budget")
            self.assertEqual(failure.revision, 0)
        with ProjectClient(**options, runtime_index_checks=True) as server:
            self.assertNotEqual(server.compiler_identity, identity)

    def test_aggregate_shape_sharing(self):
        library = ["func layer0 x => return x"]
        for i in range(1, 13):
            call = f"layer{i - 1} x"
            shape = f"({call}, true, {call})"
            if i % 2 == 0:
                shape = f"{{ left: {call}, right: {call} }}"
            library.append(f"func layer{i} x => return {shape}")
        library.append("func both x -> y => return {left: (x, y), right: (x, y)}")
        (self.tmp / "library.sq").write_text("\n".join(library) + "\n")
        source = """import { both, layer2 } from "./library"
io answer (n: U32): U32 => return do:
  let a = both n true
  let b = both false n
  let (number, flag) = a.right
  let (_, other) = b.left
  let nested = layer2 other
  let (_, _, last) = nested.right
  return if flag then @u32.add number last else 0
"""
        self.entry.write_text(source)
        with ProjectClient(executable=COMPILER, entry=self.entry, profile_backend=True) as server:
            build = server.build()
            self.assertTrue(build.success, build.diagnostics)
            self.assertLess(build.stats["phaseProfile"]["checking"]["type_nodes"], 2500)
            self.wasm.write_bytes(build.wasm)
            for value in (9, 21):
                self.assertEqual(cli("run", self.wasm, "answer", str(value)), str(2 * value))
            failed = server.build(sources={self.entry: source.replace("number last", "number flag")})
            self.assertEqual(failed.diagnostics[0]["code"], "type_mismatch")
            self.assertEqual(server.build().wasm, build.wasm)

    def test_compile_budgets(self):
        def chain(n, signature="x", diamond=False):
            lines = [f"const f_0 = func {signature} => return x + 1"]
            for i in range(n):
                body = f"f_{i} x + 1"
                if diamond:
                    body = f"f_{i} (f_{i} x)"
                lines.append(f"const f_{i+1} = func {signature} => return {body}")
            lines.append(f"io const main = func (x: U32) : U32 => return f_{n} x")
            return "\n".join(lines) + "\n"

        mono = "(x: U32) : U32"
        fanout = "".join(f"const g_{i} = func x => return x + x\n" for i in range(128))
        fanout += "io const main = func (x: U32) => return do:\n  let whole = 0\n  let fraction = 0.0\n"
        fanout += "".join(f"  whole := self + g_{i} x\n  fraction := self + g_{i} 1.0\n" for i in range(128))
        fanout += "  if fraction > 1.0:\n    break whole + 1\n  break whole\n"
        # Preserve the measured type-node and allocation budgets, independent of host speed.
        cases = [(chain(128, mono), 10461, 6350930, 150), (chain(64), 15068, 8536992, 105),
                 (chain(8, diamond=True), 10150, 3357343, 105), (fanout, 18554, 10786346, 150)]
        prelude_allowance = 262 + 390 + 64 + 260 + 720 + 3010 + 900 + 221 + 316 + 102 + 82 + 1203
        for source, nodes, allocated, percent in cases:
            with self.subTest(nodes=nodes):
                self.entry.write_text(source)
                output = subprocess.check_output([COMPILER, "build-project", self.entry, self.wasm,
                                                  "--prelude", ROOT / "std/prelude.sq"], timeout=30)
                stats = json.loads(output.splitlines()[-1])
                self.assertLessEqual(stats["type_nodes"], (nodes * 3 + 1) // 2 + prelude_allowance)
                memory = stats["memory"]
                if memory["coverage"] == "unavailable":
                    self.assertIsNone(memory["allocated_bytes"])
                else:
                    self.assertLessEqual(memory["allocated_bytes"], (allocated * percent + 99) // 100)
        for source in [chain(300, mono), chain(1000, mono), chain(300), chain(16, diamond=True)]:
            with self.session() as server:
                build = server.build(sources={self.entry: source})
                self.assertTrue(build.success, build.diagnostics)

    def test_dependency_cache_requires_exact_inputs(self):
        lib = self.tmp / "lib.sq"
        lib.write_text("const value = 42\n")
        self.entry.write_text('import {value} from "./lib"\nio const answer = value\n')
        archive = self.tmp / "deps.sqdep"
        env = dict(os.environ, SQUID_CACHE_DIR=str(self.tmp))
        subprocess.run([COMPILER, "dependencies", self.entry, archive, "--prelude", "none"],
                       capture_output=True, check=True, env=env, timeout=15)

        def build(success=True):
            result = subprocess.run([COMPILER, "build-project", self.entry, self.wasm,
                                     "--dependencies", archive, "--prelude", "none"],
                                    env=env, capture_output=True, timeout=15)
            self.assertEqual(result.returncode == 0, success, result.stdout)
            return json.loads(result.stdout.splitlines()[-1])["work"]["image_hit"]

        self.assertTrue(build())
        expected = self.wasm.read_bytes()
        original = archive.read_bytes()
        archive.write_bytes(original[:-1] + bytes([original[-1] ^ 1]))
        self.assertFalse(build(False))
        archive.write_bytes(original)
        lib.write_text("const value = 43\n")
        build(False)
        lib.write_text("const value = 42\n")
        self.assertTrue(build())
        slot, = (self.tmp / "squid-project").iterdir()
        image = slot.read_bytes()
        variants = [b"truncated"]
        for index in (len(image) - len(original) - 1, len(image) - 1):
            variants.append(image[:index] + bytes([image[index] ^ 1]) + image[index+1:])
        for variant in variants:
            slot.write_bytes(variant)
            self.wasm.unlink()
            self.assertFalse(build())
            self.assertEqual(self.wasm.read_bytes(), expected)
