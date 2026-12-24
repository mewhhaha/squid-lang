"""Asset snapshots, generated modules and rollback through serve-project."""

import hashlib
from pathlib import Path
import tempfile
import unittest

from support import COMPILER, ProjectClient, cli


def mapping(path, kind, **options):
    return {"path": path, "module": path + ".sq", "kind": kind, **options}


def reference(path, **options):
    return mapping(path, "reference", type="Content", export="content", **options)


class Assets(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.entry = self.root / "main.sq"
        self.entry.write_text("io const answer = 42\n")

    def session(self, *imports, roots=()):
        return ProjectClient(executable=COMPILER, entry=self.entry,
                             native_assets=dict(imports=imports, roots=roots))

    def observe(self, build, **calls):
        self.assertTrue(build.success, build.diagnostics)
        wasm = self.root / "asset.wasm"
        wasm.write_bytes(build.wasm)
        for name, result in calls.items():
            self.assertEqual(cli("run", wasm, name), str(result))

    def rejected(self, build, code, stage="asset"):
        self.assertFalse(build.success)
        self.assertFalse(build.wasm)
        diagnostic = build.diagnostics[0]
        self.assertEqual((diagnostic["code"], diagnostic["stage"]), (code, stage))
        self.assertTrue(diagnostic["message"])
        return diagnostic

    def test_typed_readers_and_reuse(self):
        inputs = [
            ("data.json", "json", '{"answer":20}'),
            ("catalog.json", "catalog", '{"meshes":["first.mesh.json","second.mesh.json"],"materials":[],"sounds":[]}'),
            ("text.json", "text", '{"greeting":"å…","lines":["a",""]}'),
            ("shader.wgsl", "wgsl", "alias Scalar=f32; struct Parameters { gain:Scalar } const count=1u+21u;"),
        ]
        for path, _, source in inputs:
            (self.root / path).write_bytes(source.encode())
        self.entry.write_text("""import * as config from "./data.json"
import * as catalog from "./catalog.json"
import * as words from "./text.json"
import * as shader from "./shader.wgsl"
io const answer = @u32.add (config.value).answer shader.count
io const mesh = (catalog.meshes).second
io const letter = do:
  let greeting = (words.text).greeting
  return if @u32.lt 0 (@array.length greeting) then @array.get greeting 0 else 0
""")
        with self.session(*(mapping(path, kind) for path, kind, _ in inputs)) as client:
            first = client.build()
            self.observe(first, answer=42, mesh=1, letter=229)
            self.assertEqual(first.assets, [])
            self.assertEqual(first.asset_stats["parsed"], 4)
            self.assertEqual({d["path"]: d["sha256"] for d in first.asset_dependencies},
                             {str(self.root / path): hashlib.sha256(data.encode()).hexdigest()
                              for path, _, data in inputs})
            second = client.build()
            self.assertEqual(second.wasm, first.wasm)
            self.assertEqual((second.asset_stats["parsed"], second.asset_stats["reused"]), (0, 4))

    def test_positioned_asset_errors(self):
        cases = [
            ("json", b"{", "asset_json"),
            ("json", b"\xff", "asset_unicode"),
            ("catalog", b'{"meshes":["a.mesh.json","a.json"]}', "asset_catalog"),
            ("text", '{"greeting":"😀😀\\n"}'.encode(), "asset_font"),
            ("tunables", b'{"tunables":[{"name":"x","default":2,"min":0,"max":1}]}', "asset_tunables"),
            ("wgsl", b"struct Parameters { x:u32 }", "asset_wgsl_parameters"),
            ("wgsl", b"const packed=pack2x16float(vec2f(1.0));", "asset_wgsl_evaluation"),
        ]
        for kind, data, code in cases:
            with self.subTest(code=code), self.session(mapping("input", kind)) as client:
                result = client.build(asset_sources={"input": data})
                diagnostic = self.rejected(result, code)
                self.assertEqual(diagnostic["filename"], str(self.root / "input"))
                self.assertLessEqual(diagnostic["end"], len(data))
                self.assertEqual(result.revision, 0)
                if kind == "text":
                    self.assertEqual(diagnostic["message"], "text greeting: the font has no 😀\n")

    def test_mixed_edits_rollback_and_source_collisions(self):
        path = self.root / "data.json"
        path.write_text('{"answer":42}')
        sources = {self.entry: 'import * as config from "./data.json"\nio const answer = (config.value).answer\n'}
        edit = {"data.json": '{"answer":43}'}
        with self.session(mapping("data.json", "json")) as client:
            original = client.build(sources=sources)
            self.observe(original, answer=42)
            edited = client.build(sources=sources, asset_sources=edit)
            self.observe(edited, answer=43)
            self.assertEqual(path.read_text(), '{"answer":42}')
            for data, code in [("{", "asset_json"), (None, "asset_missing")]:
                self.rejected(client.build(sources=sources, asset_sources={path: data}), code)
            failed = client.build(sources={self.entry: "io const answer: U32 = true\n"},
                                  asset_sources={path: '{"answer":44}'})
            self.assertFalse(failed.success)
            self.assertNotEqual(failed.diagnostics[0]["stage"], "asset")
            collision = {self.root / "data.json.sq": "const answer = 0\n"}
            self.rejected(client.build(sources=collision), "DuplicateAssetModule", "build-project")
            self.assertEqual(client.revision, 2)
            restored = client.build(sources=sources, asset_sources=edit)
            self.assertEqual(restored.wasm, edited.wasm)
            self.assertEqual(restored.asset_stats["reused"], 1)
            path.unlink()
            self.rejected(client.build(sources=sources), "asset_input")
            recovered = client.build(sources=sources, asset_sources={path: '{"answer":42}'})
            self.assertEqual(recovered.wasm, original.wasm)

    def test_binary_content_handles_and_aliases(self):
        self.entry.write_text("""import * as a from "./a.bin"
import * as alias from "./alias"
io const answer = case a.content of
  $a.Content id => id
io const same = case alias.content of
  $alias.Content id => id
""")
        with self.session(reference("b.bin"), reference("a.bin"), reference("a.bin", module="alias.sq")) as client:
            first = client.build(asset_sources={"a.bin": b"\0\xff\xfe", "b.bin": b""})
            self.observe(first, answer=1, same=1)
            self.assertEqual([(a["id"], Path(a["path"]).name) for a in first.assets],
                             [(1, "a.bin"), (2, "b.bin")])
            second = client.build(asset_sources={"a.bin": b"\x09\x08\x07", "b.bin": b""})
            self.observe(second, answer=1, same=1)
            self.assertEqual(first.assets[0]["bytes"], b"\0\xff\xfe")
            self.assertEqual(second.assets[0]["bytes"], b"\x09\x08\x07")
            self.assertEqual(second.assets[1]["length"], 0)

    def test_discovery_rechecks_disk_and_overlays(self):
        (self.root / "assets").mkdir()
        path = self.root / "assets/new.wgsl"
        source = {self.entry: 'import * as shader from "./assets/new.wgsl"\nio const answer = shader.count\n'}
        with self.session(roots=[self.root]) as client:
            self.observe(client.build(), answer=42)
            path.write_text("const count=7u;")
            self.observe(client.build(sources=source), answer=7)
            path.unlink()
            self.assertEqual(client.build().asset_dependencies, [])
            self.observe(client.build(sources=source, asset_sources={path: "const count=8u;"}), answer=8)
            hidden = client.build(asset_sources={path: None})
            self.observe(hidden, answer=42)
            self.assertEqual(hidden.asset_dependencies, [])

    def test_symlink_retarget_and_duplicate_identity(self):
        first, second, link = [self.root / name for name in ("first.json", "second.json", "link.json")]
        first.write_text('{"answer":1}')
        second.write_text('{"answer":2}')
        link.symlink_to(first)
        self.entry.write_text('import * as config from "./link.json"\nio const answer = (config.value).answer\n')
        with self.session(mapping("link.json", "json")) as client:
            self.observe(client.build(), answer=1)
            link.unlink()
            link.symlink_to(second)
            result = client.build()
            self.observe(result, answer=2)
            self.assertEqual(result.asset_dependencies[0]["path"], str(link))
            self.assertEqual(result.asset_stats["parsed"], 1)
            duplicate = client.build(asset_sources={link: '{"answer":3}', second: '{"answer":4}'})
            self.rejected(duplicate, "DuplicateSourcePath", "build-project")
            self.assertEqual(client.build().wasm, result.wasm)

    def test_oversized_reply_does_not_commit(self):
        paths = [self.root / f"blob{i}.bin" for i in range(4)]
        for i, path in enumerate(paths):
            path.write_bytes(bytes([i]))
        with self.session(*(reference(path.name) for path in paths)) as client:
            first = client.build()
            self.observe(first, answer=42)
            for path in paths:
                with path.open("wb") as stream:
                    stream.truncate(16 * 1024 * 1024)
            self.rejected(client.build(), "response_limit", "build-project")
            self.assertEqual(client.revision, 1)
            for i, path in enumerate(paths):
                path.write_bytes(bytes([i]))
            recovered = client.build()
            self.assertEqual(recovered.asset_stats["reused"], 4)
            self.assertEqual((recovered.wasm, recovered.assets), (first.wasm, first.assets))
