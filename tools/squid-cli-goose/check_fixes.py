"""Apply actual LSP Fix All edits to temporary copies and recheck them."""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile

from compare import CLI, CORPUS, ROOT
import test as editor


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=CLI, help="language server to audit")
    parser.add_argument("--suites", action="store_true", help="run both suites against the edited std and tests")
    args = parser.parse_args()
    editor.CLI = args.cli.resolve()
    total = files = edits = 0
    failures = []
    changes = {}
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        for directory in CORPUS:
            shutil.copytree(ROOT / directory, root / directory)
        # Keep each file's original dependencies until the individual checks finish.
        for path in sorted(root.rglob("*.sq")):
            name = path.relative_to(root)
            if "rejected" in name.parts:
                continue
            total += 1
            src = path.read_text()
            result, count = editor.fix_all(path, src)
            if not count:
                continue
            files += 1
            edits += count
            for variant, source in (("original", src), ("edited", result)):
                path.write_text(source)
                check = subprocess.run([CLI, "check", path, "--std-root", root / "std"],
                                       capture_output=True, text=True, timeout=60, cwd=root)
                if check.returncode:
                    failures.append(f"{name} ({variant})\n{check.stderr or check.stdout}")
                    break
            path.write_text(src)
            changes[path] = result
        print(f"Checked {total} source files, {edits} edits in {files} files, {len(failures)} failures", flush=True)
        if failures:
            raise SystemExit("\n".join(failures))
        if not edits:
            raise SystemExit("Expected some Fix All edits")
        if args.suites:
            for path, result in changes.items():
                path.write_text(result)
            for directory in ("tests/std", "tests/lang"):
                subprocess.run([CLI, "test", directory, "--no-cache", "--jobs", "4", "--std-root", root / "std"],
                               cwd=root, check=True)


if __name__ == "__main__":
    main()
