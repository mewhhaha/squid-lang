"""Exercise two late invalidations in a private compiler. Run from repo root."""
from pathlib import Path
import shutil
import subprocess
import tempfile

from scripts.integration.project_client import ProjectClient


def edit(path, old, new):
    source = path.read_text()
    assert source.count(old) == 1, old
    path.write_text(source.replace(old, new))


def exercise(exe, original, changed, reason):
    entry = exe.parent / "main.sq"
    entry.write_text(original)
    options = dict(executable=exe, entry=entry, prelude=Path("std/prelude.sq"),
                   std_root=Path("std"), runtime_index_checks=True, frontend_workers=1)
    with ProjectClient(**options) as session:
        initial = session.build(timeout_ms=30000)
        assert initial.success, initial.diagnostics
        for index, source in enumerate([changed, original, changed]):
            result = session.build(sources={entry: source}, timeout_ms=30000)
            assert result.success, result.diagnostics
            if index == 0:
                stats = result.stats["analysis"]
                assert stats["path"] == "fresh" and stats["inputs"] == reason, stats
                assert not stats["storageHits"] and not stats["proofsRestored"]
            with ProjectClient(**options) as independent:
                fresh = independent.build(sources={entry: source}, timeout_ms=30000)
                assert fresh.success and fresh.wasm == result.wasm, fresh.diagnostics
            assert (initial.wasm == result.wasm) == (source == original)
    if reason == "operators":
        assert b"discarding assembled replay" in session._stderr
    print(reason, "fallback, revert and reapply matched isolated builds")


def main():
    with tempfile.TemporaryDirectory() as work:
        root = Path(work)
        compiler = root / "compiler-goose"
        for part in ["src", "native", "tools"]:
            shutil.copytree(Path("compiler-goose") / part, compiler / part)
        for file in ["build.py", "build.sh"]:
            shutil.copy(Path("compiler-goose") / file, compiler / file)
        (root / "std").mkdir()
        shutil.copy("std/prelude.sq", root / "std")
        reuse = compiler / "src/reuse"
        # A session cannot load a different compiler mid-request. Simulate an
        # older producer only for receipts containing a bounds proof.
        edit(reuse / "project_server_build.goose",
             "analysis_version:squid_reuse_body_image::analysis_version,",
             "analysis_version:if sites.len!=0 {1} else {image::analysis_version},")
        # Fail after assembly, so dependency edges, tables and code have all
        # been mutated. Use the existing staged-dependency abort path.
        edit(reuse / "body_image.goose", "import check.core;",
             "import check.core;\nimport support.native;")
        edit(reuse / "body_image.goose", "if hasStagedUnit(pending.sites,changed_unit) {",
             'if inputs==Match.operators {squid_native::debug_write("discarding assembled replay\\n");}\n'
             '    if inputs==Match.operators || hasStagedUnit(pending.sites,changed_unit) {')
        exe = root / "squidc"
        subprocess.run(["sh", compiler / "build.sh", "--output", exe], check=True)
        proof = """io run (xs: #[U32]): U32 =>
  if xs.length >= 2:
    return xs[1]
  return 4
"""
        exercise(exe, proof, proof.replace("return 4", "return 7"), "version")
        callback = (Path(__file__).parent / "callback.sq").read_text()
        exercise(exe, callback, callback.replace("x + 1", "x * 1"), "operators")


if __name__ == "__main__":
    main()
