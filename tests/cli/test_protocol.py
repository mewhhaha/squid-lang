"""Conformance checks at the framed compiler boundary, including terminal errors."""

from io import BytesIO
from pathlib import Path
import os
import subprocess
import tempfile
import unittest

from unittest.mock import patch

from support import COMPILER, ROOT
from scripts.integration.project_client import HEADER, encode_frame, read_frame

OPEN = dict(kind="open", version=1, id=1, entry="/main.sq")
BUILD = dict(kind="build", id=2, epoch="1", revision=0)
SOURCE = dict(path="/main.sq", start=0, length=0)


def frame(metadata, payload=b""):
    if isinstance(metadata, bytes):
        return HEADER.pack(len(metadata), len(payload)) + metadata + payload
    return b"".join(encode_frame(metadata, [payload]))


def close(request_id, revision):
    return frame(dict(kind="close", id=request_id, epoch="1", revision=revision))


class Protocol(unittest.TestCase):
    def exchange(self, packets, error=None):
        result = subprocess.run([COMPILER, "serve-project"], input=b"".join(packets),
                                capture_output=True, timeout=10)
        self.assertEqual(result.returncode, int(error is not None), result.stderr)
        if error:
            self.assertEqual(result.stderr.decode().strip().splitlines()[-1], "squidc: " + error)
        stream = BytesIO(result.stdout)
        hello, payload = read_frame(stream)
        self.assertEqual(payload, b"")
        self.assertRegex(hello.pop("compilerIdentity"), "^[0-9a-f]{64}$")
        self.assertEqual(hello, dict(kind="hello", protocol="squid-project", version=1,
                                     maxFrameBytes=67108864, capabilities=[
                                         "project-build", "utf8_bytes", "abort-disposes-process",
                                         "source-overlays", "native-assets-v1",
                                         "editor-completion-v1", "editor-check-v1", "lint-cache-v1"]))
        replies = []
        while stream.tell() < len(result.stdout):
            replies.append(read_frame(stream))
        return replies

    def terminal(self, code, packet, opening=None):
        packets = []
        expected = []
        if opening:
            packets.append(frame(opening))
            expected.append((dict(kind="open", id=1, epoch="1", revision=0), b""))
        packets.append(packet)
        with self.subTest(code=code, request=packet[:180]):
            self.assertEqual(self.exchange(packets, code), expected)

    def test_framing_and_startup(self):
        for packet in [b"\x01\x02", HEADER.pack(2, 0), HEADER.pack(2, 1) + b"{}"]:
            self.terminal("TruncatedFrame", packet)
        for size in [(0, 0), (16777217, 0), (1, 67108864)]:
            self.terminal("FrameTooLarge", HEADER.pack(*size))
        for data in [b"?", b"\xff"]:
            self.terminal("SyntaxError", frame(data))
        self.terminal("DuplicateField", frame(b'{"kind":"open","id":1,"id":2}'))
        self.terminal("UnknownField", frame(dict(OPEN, unknown=0)))
        self.terminal("UnexpectedToken", frame(dict(OPEN, id=True)))
        self.terminal("NotOpen", frame(dict(kind="build", id=1)))
        self.terminal("InvalidOpen", frame(dict(OPEN, entry="relative")))
        self.terminal("RequestOrder", frame(dict(OPEN, id=0)))
        for override in [{}, dict(version=2), dict(version="2"), dict(version=None)]:
            self.terminal("VersionMismatch", frame(dict(kind="open", id=1, entry="/main.sq", **override)))
        self.assertEqual(self.exchange([]), [])
        self.assertEqual(len(self.exchange([frame(OPEN)])), 1)

    def test_request_order_and_overlay_partitions(self):
        self.terminal("InvalidOpen", frame(dict(OPEN, lintCache="invalid")))
        self.terminal("InvalidRequest", frame(dict(BUILD, lintCache="reuse")), OPEN)
        self.terminal("AlreadyOpen", frame(dict(OPEN, id=2)), OPEN)
        self.terminal("RequestOrder", frame(dict(BUILD, id=1)), OPEN)
        for metadata in [dict(BUILD, revision=1), dict(BUILD, epoch="2"),
                         dict(kind="build", id=2, revision=0)]:
            self.terminal("RevisionMismatch", frame(metadata), OPEN)
        for extra in [dict(version=1), dict(snapshot=0), dict(filename="/x"), dict(position=0)]:
            self.terminal("InvalidRequest", frame(BUILD | extra), OPEN)
        self.terminal("InvalidRequest", frame(dict(BUILD, kind="close"), b"x"), OPEN)
        self.terminal("SourceLimit", frame(dict(BUILD, sources=[SOURCE] * 4097)), OPEN)
        self.terminal("DuplicateField", frame(
            b'{"kind":"build","id":2,"epoch":"1","revision":0,"sources":'
            b'[{"path":"/main.sq","start":0,"length":0,"length":0}]}'), OPEN)
        for field in ("sources", "assetSources"):
            opening = dict(OPEN, nativeAssets={})
            for part, data in [(dict(SOURCE, start=1), b""),
                               (dict(SOURCE, deleted=True, length=1), b"x"), (SOURCE, b"y")]:
                self.terminal("InvalidSources", frame(BUILD | {field: [part]}, data), opening)
        self.terminal("InvalidSources", frame(dict(BUILD, sources=[dict(SOURCE, length=1)]), b"\xff"), OPEN)
        self.terminal("InvalidRequest", frame(dict(BUILD, assetSources=[SOURCE])), OPEN)
        self.terminal("InvalidRequest", frame(dict(BUILD, kind="close", assetSources=[SOURCE])),
                      dict(OPEN, nativeAssets={}))
        for invalid in [dict(filename="/" + "雪" * 1366), dict(position=None),
                        dict(snapshot=None), dict(filename=None)]:
            complete = dict(BUILD, kind="complete", snapshot=1, position=0, filename="/x")
            self.terminal("InvalidCompletionRequest", frame(complete | invalid), OPEN)

    def test_zero_snapshot_is_recoverable(self):
        invalid = dict(BUILD, kind="complete", snapshot=0, position=0, filename="/main.sq")
        _, (reply, data), closed = self.exchange([frame(OPEN), frame(invalid), close(3, 0)])
        self.assertEqual((reply["success"], reply["revision"], data), (False, 0, b""))
        self.assertEqual(reply["diagnostics"][0]["code"], "invalid_completion")
        self.assertEqual(closed, (dict(kind="close", id=3, epoch="1", revision=0), b""))

    def test_native_options(self):
        item = dict(module="/asset.sq", path="/input", kind="json")
        self.terminal("InvalidNativeAssets", frame(dict(OPEN, nativeAssets=dict(roots=["relative"]))))
        self.terminal("UnknownField", frame(dict(OPEN, nativeAssets=dict(unknown=True))))
        ref = dict(item, kind="reference", type="Content", export="content")
        for mapping in [dict(item, module="relative.sq"), dict(item, module="/asset.json"),
                        dict(item, type="Content"), ref, dict(ref, mediaType=""),
                        dict(ref, mediaType="x\ny"), dict(ref, mediaType="😀" * 129),
                        dict(ref, mediaType="a" * 257), dict(ref, mediaType="x\ry"),
                        dict(ref, mediaType="x\0")]:
            self.terminal("InvalidNativeAssets", frame(dict(OPEN, nativeAssets=dict(imports=[mapping]))))

    @unittest.skipUnless(os.name == "posix", "uses a private artifact directory")
    def test_lint_cache_requires_the_same_preceding_edits(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, XDG_CACHE_HOME=str(root)))
        path = str(root / "main.sq")
        padding = b"//" + b"x" * 262144 + b"\n"

        def run(mode, values, committed):
            packets = [frame(dict(OPEN, entry=path, lintCache=mode))]
            for i, value in enumerate(values):
                text = padding + b"io test (n: U32): U32 => return %du32\n" % value
                overlay = dict(SOURCE, path=path, length=len(text))
                packets.append(frame(dict(BUILD, id=i+2, revision=i, sources=[overlay]), text))
            packets.append(close(len(values)+2, committed))
            return self.exchange(packets)[1:-1]

        original = run("reuse", [1, 2, 3], 3)
        warm = run("reuse", [1, 2, 3], 3)
        self.assertTrue(all(r["stats"]["artifactHit"] for r, _ in warm))
        self.assertEqual([w for _, w in original], [w for _, w in warm])
        # Replace just the prefix. Trial 3 itself is unchanged, but
        # retained compilation would now reach it through trial 4.
        run("refresh", [1, 4], 2)
        first, second, (failure, body) = run("reuse", [1, 4, 3], 2)
        self.assertTrue(first[0]["stats"]["artifactHit"] and second[0]["stats"]["artifactHit"])
        self.assertEqual((failure["success"], failure["revision"], body), (False, 2, b""))
        self.assertEqual(failure["diagnostics"][0]["code"], "lint_cache_miss")

    @unittest.skipUnless(os.name == "posix", "uses a private artifact directory")
    def test_lint_cache_distinguishes_unchanged_images_from_operand_edits(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, XDG_CACHE_HOME=str(root)))
        entry = root / "main.sq"
        source = b"//" + b"x" * 262144 + b"\nio test (n: U32): U32 => return n + 10\n"
        entry.write_bytes(source)

        def run(mode, overlays, committed):
            opening = dict(OPEN, entry=str(entry), stdRoot=str(ROOT / "std"),
                           prelude=str(ROOT / "std/prelude.sq"), lintCache=mode)
            packets = [frame(opening)]
            for i, (path, text) in enumerate(overlays):
                overlay = dict(SOURCE, path=str(path), length=len(text))
                packets.append(frame(dict(BUILD, id=i+2, revision=i, sources=[overlay]), text))
            packets.append(close(len(overlays)+2, committed))
            return self.exchange(packets)[1:-1]

        # A long run may change a file outside the imported graph. Its
        # overlay must still participate in the key for every revision.
        unused = [(root / "unused.sq", b"const item = %d\n" % n) for n in range(49)]
        cold = run("reuse", unused[:48], 48)
        self.assertEqual(cold[1][0]["stats"]["relocatedOperands"], 0)
        self.assertEqual(cold[1][0]["stats"]["analysis"]["inputs"], "identical")
        self.assertTrue(all(w == cold[0][1] for _, w in cold))
        warm = run("reuse", unused, 48)
        self.assertTrue(all(r["stats"]["artifactHit"] and w == cold[0][1] for r, w in warm[:48]))
        self.assertEqual(warm[48][0]["diagnostics"][0]["code"], "lint_cache_miss")
        self.assertEqual(warm[48][0]["revision"], 48)
        self.assertEqual(len(list((root / "squid-lint").glob("build-*"))), 48)
        changed = run("reuse", [unused[0], unused[2]], 1)
        self.assertEqual(changed[1][0]["diagnostics"][0]["code"], "lint_cache_miss")

        # A nonzero operand edit patches a borrowed image. It must not
        # turn into evidence that another process can load from disk.
        edits = [unused[0], (entry, source.replace(b"+ 10", b"+ 11"))]
        first, patched = run("refresh", edits, 2)
        self.assertGreater(patched[0]["stats"]["relocatedOperands"], 0)
        self.assertNotEqual(first[1], patched[1])
        first, missed = run("reuse", edits, 1)
        self.assertTrue(first[0]["stats"]["artifactHit"])
        self.assertEqual(missed[0]["diagnostics"][0]["code"], "lint_cache_miss")

    def test_completion_on_a_pair_loop_preserves_the_editor_session(self):
        # A type-annotation refactor asks for the first use of pairs. Its
        # inferred iteration constraint can contain compiler-only binders.
        data = b"""io test (n: U32): U32 =>
  let pairs = #[(n, n)]
  let total = 0u32
  for (x, y) in pairs:
    total := self + x + y
  return total
"""
        with tempfile.TemporaryDirectory() as tmp:
            entry = Path(tmp) / "main.sq"
            entry.write_bytes(data)
            path = str(entry)
            opening = dict(OPEN, entry=path, stdRoot=str(ROOT / "std"), prelude=str(ROOT / "std/prelude.sq"))
            request = dict(BUILD, kind="complete", snapshot=2, filename=path,
                           position=data.index(b"in pairs:") + len(b"in pairs"),
                           sources=[dict(SOURCE, path=path, length=len(data))])
            _, (result, _), (build, wasm), _ = self.exchange([
                frame(opening), frame(request, data), frame(dict(BUILD, id=3)), close(4, 1)])
        self.assertEqual((result["kind"], result["snapshot"], result["revision"]), ("complete", 2, 0))
        self.assertIn("pairs", [item["insertText"] for item in result["items"]])
        self.assertTrue(build["success"])
        self.assertTrue(wasm.startswith(b"\0asm"))

    def test_completion_and_rejections_preserve_the_committed_program(self):
        with tempfile.TemporaryDirectory() as tmp:
            entry = Path(tmp) / "main.sq"
            entry.write_text("io const answer = 42\n")
            path = str(entry)
            queries = [
                "// 雪\nconst work = func (value: U32) : U32 => return va|",
                "const work = func (value: U32) : U32 => return do:\n"
                "  let original = value\n  value := true\n  return @ho|le",
                "const good = 42\nconst bad = (\nconst invented = 3\nconst work = goo|",
                "const bad = (\n// goo|",
                "|雪",
            ]
            packets = [frame(dict(OPEN, entry=path)), frame(BUILD)]
            for index, marked in enumerate(queries, 3):
                left, right = marked.split("|")
                data = (left + right).encode()
                offset = len(left.encode())
                if index == 7:
                    offset = 1  # inside the multibyte character
                packets.append(frame(dict(BUILD, id=index, revision=1, kind="complete", snapshot=index,
                                          position=offset, filename=path,
                                          sources=[dict(path=path, start=0, length=len(data))]), data))
            packets.extend([
                frame(dict(BUILD, id=8, revision=1, kind="complete", snapshot=8, position=0,
                           filename=path + ".missing")),
                frame(dict(BUILD, id=9, revision=1, sources=[dict(SOURCE, path=path)] * 2)),
                frame(dict(BUILD, id=10, revision=1, filename=None, position=None, snapshot=None)),
                close(11, 2),
            ])
            replies = self.exchange(packets)
        self.assertEqual(len(replies), 11)
        for index, (meta, data) in enumerate(replies, 1):
            self.assertEqual((meta["id"], meta["epoch"]), (index, "1"))
            if 3 <= index <= 9:
                self.assertEqual((meta["revision"], data), (1, b""))
            if 3 <= index <= 8:
                self.assertEqual((meta["kind"], meta["snapshot"]), ("complete", index))
                self.assertLessEqual(len(frame(meta)), 256 * 1024 + HEADER.size)
        first, scope, broken, comment, invalid, missing, duplicate = [m for m, _ in replies[2:9]]
        item, = first["items"]
        self.assertEqual((item["insertText"], item["kind"], item["match"]), ("value", "value", "exact"))
        context = first["context"]
        self.assertEqual(context["nodes"][context["expected"]]["kind"], "u32")
        self.assertEqual([(i["insertText"], i["match"]) for i in scope["items"]
                          if i["insertText"] in ("original", "value")],
                         [("original", "exact"), ("value", "incompatible")])
        self.assertEqual(scope["replace"]["end"] - scope["replace"]["start"], 5)
        self.assertIsNone(broken["context"])
        self.assertTrue(broken["diagnostics"])
        self.assertEqual([i["insertText"] for i in broken["items"]], ["good"])
        self.assertEqual((comment["items"], comment["diagnostics"], comment["context"]), ([], [], None))
        for reply, code in [(invalid, "invalid_position"), (missing, "missing_source"),
                            (duplicate, "DuplicateSourcePath")]:
            self.assertFalse(reply["success"])
            self.assertEqual(reply["diagnostics"][0]["code"], code)
        self.assertTrue(replies[1][1].startswith(b"\0asm"))
        self.assertEqual(replies[1][1], replies[9][1])
        self.assertEqual(replies[-1], (dict(kind="close", id=11, epoch="1", revision=2), b""))
