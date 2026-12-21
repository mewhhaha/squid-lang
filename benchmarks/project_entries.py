"""Build and exercise the four survey entries that need a surrounding project."""
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from scripts.integration.gdev_project import gdev_project
from scripts.integration.project_client import ProjectClient

GDEV = "14ac0df1f59ca42fabf4f47ac31426703a215d86"
INK = "130d38bf8ffc1d11256c70316edb7943eb515c1b"
HTTP = ROOT / "benchmarks/http-server"
CLI = ROOT / "build/squid"
COMPILER = ROOT / "compiler-goose/build/squidc-goose"


def extract(work, name, revision, *paths):
    dest = work / name
    dest.mkdir()
    with tempfile.TemporaryFile() as output:
        subprocess.run(["git", "archive", revision, *paths], cwd=ROOT.parent / name,
                       stdout=output, check=True)
        output.seek(0)
        with tarfile.open(fileobj=output) as archive:
            archive.extractall(dest, filter="data")
    return dest


def gdev_entries(work):
    extract(work, "ink", INK, "lib")
    root = extract(work, "gdev", GDEV, "pen.json", "devtools", "pen", "src",
                   "performance/maxed_support.sq", "test_support", "benchmarks/fixtures/maxed-carrying.bin")
    for src, folder in (("case-studies/gdev-seeds.sq", "performance"),
                        ("language/spark_routes.sq", "performance/modernize")):
        entry = root / folder / Path(src).name
        entry.parent.mkdir(exist_ok=True)
        shutil.copyfile(ROOT / "benchmarks" / src, entry)
        with ProjectClient(**gdev_project(root, ROOT / "std", entry, COMPILER)) as client:
            result = client.build(timeout_ms=120_000)
        if not result.success:
            raise RuntimeError(result.diagnostics)
        (work / entry.with_suffix(".wasm").name).write_bytes(result.wasm)


def array(name, values, kind="U32"):
    return f'const {name}: #[{kind}] = #[' + ', '.join(map(str, values)) + ']\n'


def catalog(keys):
    # Four lanes per bucket. Leave an empty lane to terminate misses.
    buckets = 1
    while 4 * buckets <= len(keys):
        buckets *= 2
    ids, hashes = [0] * (4 * buckets), [0] * (4 * buckets)
    offsets = [0]
    for index, key in enumerate(keys, 1):
        offsets.append(offsets[-1] + len(key))
        fingerprint = 2166136261
        for byte in key:
            fingerprint = ((fingerprint ^ byte) * 16777619) & 0xffffffff
        slot = 4 * (fingerprint % buckets)
        while ids[slot]:
            slot = (slot + 1) % len(ids)
        ids[slot], hashes[slot] = index, fingerprint
    return ('import * as bytes from "std/bytes"\nimport * as simd from "std/simd"\n'
            f'const asset_bucket_mask: U32 = {buckets - 1}\n'
            + array("asset_keys", b"".join(keys), "U8") + array("asset_offsets", offsets)
            + array("asset_ids", ids) + array("asset_hashes", hashes))


def trie(keys):
    # State zero is dead. Reserve column zero for bytes outside the alphabet.
    alphabet = [0] * 256
    for column, byte in enumerate(sorted(set(b"".join(keys))), 1):
        alphabet[byte] = column
    width = max(alphabet) + 1
    edges = [0] * (2 * width)
    assets = [0] * (2 * width)
    for index, key in enumerate(keys, 1):
        state = width
        for byte in key:
            slot = state + alphabet[byte]
            if not edges[slot]:
                child = len(edges)
                if child > 65535:
                    raise ValueError("Fixture exceeds 16-bit trie states")
                edges[slot] = state << 16 | child
                edges.extend([0] * width)
                assets.extend([0] * width)
            state = edges[slot] & 65535
        assets[state] = index
    return (f'const trie_root: U32 = {width}\n' + array("trie_alphabet", alphabet, "U8")
            + array("trie_asset", assets) + array("trie_next", edges))


def http_entries(work):
    keys = [b"a", b"b", b"c", b"e", b"g", b"i", b"a/\xff"]
    for generator in (catalog, trie):
        name = generator.__name__
        entry = work / f"{name}.sq"
        entry.write_text(generator(keys) + (HTTP / "path.sq").read_text()
                         + (HTTP / entry.name).read_text())
        subprocess.run([CLI, "build", entry, entry.with_suffix(".wasm"), "--no-cache",
                        "--runtime-index-checks"], check=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        http_entries(work)
        gdev_entries(work)
        subprocess.run(["node", ROOT / "benchmarks/project_entries.mjs", work], check=True)
