"""Compare failed parallel builds with ordinary diagnostics on a disposable Gdev copy."""

import argparse
from pathlib import Path
import shlex
import shutil
import tempfile

from scripts.integration.gdev_project import gdev_project
from scripts.integration.project_client import ProjectClient


def reject(root, compiler):
    project = gdev_project(root / "gdev", "std", "src/main.sq", compiler)
    with ProjectClient(**project, frontend_workers=8) as client:
        result = client.build(timeout_ms=60000)
    assert not result.success and result.diagnostics
    return result.diagnostics, client._stderr.decode().splitlines()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--root", type=Path, default=Path(".."))
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        for folder in ("gdev/src", "gdev/pen", "gdev/devtools", "ink/lib"):
            shutil.copytree(args.root / folder, root / folder)
        shutil.copyfile(args.root / "gdev/pen.json", root / "gdev/pen.json")
        binary = root / "joined"
        command = shlex.quote(str(args.compiler.resolve()))
        binary.write_text(f'#!/bin/sh\nexport SQUID_PROBE_GROUPS=1\nexec {command} "$@"\n')
        binary.chmod(0o700)
        source = root / "gdev/src/world_storage.sq"
        original = source.read_text()
        for name in ("encode_schema", "decode_schema"):
            newline = original.index("\n", original.index(f"\nfunc {name} ") + 1)
            line = original[:newline].count("\n") + 2
            error = "\n  let fragment_error: U32 = false"
            source.write_text(original[:newline] + error + original[newline:])
            ordinary, _ = reject(root, args.compiler)
            joined, trace = reject(root, binary)
            assert joined == ordinary, (ordinary, joined)
            diagnostic = joined[0]
            assert diagnostic["filename"].endswith("world_storage.sq"), diagnostic
            start = len(original[:newline].encode())
            assert start <= diagnostic["start"] <= start + len(error), diagnostic
            assert any(row.startswith("P ") and row.split()[2] == "48" for row in trace), trace
            print(name, line, diagnostic["code"], diagnostic["start"], diagnostic["end"],
                  [row for row in trace if "_FAIL " in row])


if __name__ == "__main__":
    main()
