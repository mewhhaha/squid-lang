"""Use a scripted peer to exercise the integration client's side of the wire."""

import hashlib
from io import BytesIO
import os
from pathlib import Path
import sys
import tempfile
import unittest

from support import ProjectClient
from test_protocol import frame, close
from scripts.integration.project_client import (
    HEADER, MAX_FRAME_BYTES, WASM_HEADER, ProjectProtocolError, read_frame,
)

HELLO = dict(kind="hello", protocol="squid-project", version=1, maxFrameBytes=MAX_FRAME_BYTES,
             compilerIdentity="a" * 64, capabilities=["project-build", "utf8_bytes",
             "abort-disposes-process", "source-overlays", "native-assets-v1"])
OPEN = dict(kind="open", id=1, epoch="1", revision=0)
START = frame(HELLO) + frame(OPEN)
STATS = dict(sourceBytes=0, freshModules=1, cachedModules=0, emittedFunctions=1,
             frontend={}, phaseProfile={})
SUCCESS = dict(kind="build", id=2, epoch="1", success=True, revision=1, stats=STATS)
ERROR = dict(filename="/main.sq", stage="frontend", code="unknown_name", message="Unknown name",
             start=4, end=7, offset_encoding="utf8_bytes")
REJECTION = dict(kind="build", id=2, epoch="1", success=False, revision=0, diagnostics=[ERROR])


class Transport(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.peer = self.root / "peer"
        self.peer.write_text(f"""#!{sys.executable}
import os, sys
from pathlib import Path
root = Path(__file__).parent
(root / "pid").write_text(str(os.getpid()))
wire = (root / "output").read_bytes()
for byte in wire[:16]:
    os.write(1, bytes([byte]))
sys.stdout.buffer.write(wire[16:])
sys.stdout.buffer.flush()
(root / "input").write_bytes(sys.stdin.buffer.read())
""")
        self.peer.chmod(0o700)

    def connect(self, wire, **options):
        (self.root / "output").write_bytes(wire)
        return self.enterContext(ProjectClient(executable=self.peer, entry=self.root / "src/../main.sq",
                                               startup_timeout_ms=5000, **options))

    def assert_reaped(self):
        pid = int((self.root / "pid").read_text())
        with self.assertRaises(ChildProcessError):
            os.waitpid(pid, os.WNOHANG)

    def test_fragmentation_rejection_and_owned_overlays(self):
        wire = START + frame(REJECTION) + frame(dict(SUCCESS, id=3), WASM_HEADER) + close(4, 1)
        client = self.connect(wire, imports={"ink/": self.root / "src/../ink"})
        with self.assertRaises(ValueError):
            client.build(sources={"": "invalid"})
        path = self.root / "main.sq"
        rejected = client.build(sources={path: "bad 雪", self.root / "old.sq": None})
        self.assertEqual(rejected.diagnostics, [ERROR])
        self.assertEqual(client.revision, 0)
        built = client.build()
        self.assertEqual(built.wasm, WASM_HEADER)
        self.assertEqual(client.revision, 1)
        client.close()
        client.dispose()
        self.assert_reaped()
        stream = BytesIO((self.root / "input").read_bytes())
        opening, _ = read_frame(stream)
        self.assertEqual(opening["entry"], str(path))
        self.assertEqual(opening["imports"], [dict(prefix="ink/", root=str(self.root / "ink"))])
        request, payload = read_frame(stream)
        self.assertEqual(payload, "bad 雪".encode())
        self.assertEqual(request["sources"], [
            dict(path=str(path), start=0, length=7, deleted=False),
            dict(path=str(self.root / "old.sq"), start=7, length=0, deleted=True),
        ])
        self.assertEqual(stream.read(), frame(dict(kind="build", id=3, epoch="1", revision=0)) + close(4, 1))

    def test_invalid_startup(self):
        for wire in [
            frame(dict(HELLO, version=3)), frame(dict(HELLO, compilerIdentity="abc")),
            frame(dict(HELLO, capabilities=[])), frame(HELLO, b"unexpected"),
            frame(HELLO) + frame(dict(OPEN, id=True)), frame(HELLO) + frame(dict(OPEN, epoch="")),
        ]:
            with self.subTest(wire=wire):
                with self.assertRaises(ProjectProtocolError):
                    self.connect(wire)
                self.assert_reaped()

    def invalid_build(self, wire, **options):
        client = self.connect(START + wire, **options)
        with self.assertRaises(ProjectProtocolError):
            client.build(timeout_ms=3000)
        self.assert_reaped()
        self.assertEqual(client.revision, 0)
        with self.assertRaisesRegex(ProjectProtocolError, "closed"):
            client.build()

    def test_invalid_builds_dispose_without_advancing(self):
        for changes in (dict(id=3), dict(kind="close"), dict(epoch="old"), dict(success=1),
                        dict(revision=2), dict(stats=dict(STATS, cachedModules=-1)), dict(assets=[])):
            with self.subTest(changes=changes):
                self.invalid_build(frame({**SUCCESS, **changes}, WASM_HEADER))
        for wire in [
            HEADER.pack(0, 0), HEADER.pack(1, MAX_FRAME_BYTES), frame(b"[]"), frame(b"{"), frame(b"\xff"),
            frame(SUCCESS, b"wrong"), frame(SUCCESS, WASM_HEADER + b"\x01\x08"),
            frame(REJECTION, b"wrong"), frame(dict(REJECTION, diagnostics=[])),
            frame(dict(REJECTION, diagnostics=[dict(ERROR, end=1)])),
        ]:
            with self.subTest(wire=wire):
                self.invalid_build(wire)

    def test_asset_payload_boundaries_and_digest(self):
        data = b"\xff\0"
        asset = dict(id=1, start=len(WASM_HEADER), length=len(data), path="/a", mediaType="🦑" * 128,
                     sha256=hashlib.sha256(data).hexdigest())
        reply = dict(SUCCESS, wasmBytes=len(WASM_HEADER), assets=[asset], assetDependencies=[],
                     assetStats=dict(parsed=1, reused=0, inputBytes=2, generatedBytes=0))
        payload = WASM_HEADER + data
        client = self.connect(START + frame(reply, payload) + close(3, 1), native_assets={})
        self.assertEqual(client.build().assets, [dict(asset, bytes=data)])
        client.close()
        for change in (dict(length=3), dict(length=1), dict(start=0), dict(sha256="0" * 64),
                       dict(mediaType="🦑" * 129)):
            with self.subTest(change=change):
                self.invalid_build(frame(dict(reply, assets=[{**asset, **change}]), payload), native_assets={})

    def test_bad_close_reaps_peer(self):
        for wire in (close(2, 1), close(2, False), close(3, 0)):
            with self.subTest(wire=wire):
                client = self.connect(START + wire)
                with self.assertRaises(ProjectProtocolError):
                    client.close()
                self.assert_reaped()

    def test_truncation_at_each_byte(self):
        packet = frame(SUCCESS, WASM_HEADER)
        for i in range(len(packet)):
            with self.assertRaises(ProjectProtocolError):
                read_frame(BytesIO(packet[:i]))
