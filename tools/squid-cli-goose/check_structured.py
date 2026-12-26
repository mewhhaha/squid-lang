"""Exercise the actual CLI without rewriting the editor corpus or its snapshots."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

from compare import CORPUS, ROOT, run


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tools", type=Path, help="path to squid-tools checkout")
    parser.add_argument("--baseline", type=Path, help="previous squid executable")
    parser.add_argument("--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    args = parser.parse_args()
    paths = [p for d in CORPUS for p in sorted((ROOT / d).rglob("*.sq"))]
    guests = [ROOT / "examples/scalar.sq", ROOT / "examples/streams.sq"]
    if args.tools:
        tools = sorted((args.tools.resolve() / "src").glob("*.sq"))
        assert tools
        paths.extend(tools)
        guests.extend(tools)

    def parse(path):
        result = subprocess.run([args.compiler, "parse", path], capture_output=True, timeout=30)
        assert result.returncode in (0, 1), result
        record = json.loads(result.stdout.splitlines()[-1])
        assert record["kind"] == "compilation"
        return record["success"], [record["stats"][k] for k in ("tokens", "syntax_nodes", "syntax_extra_words")]

    changed = different = rejected = 0
    with tempfile.TemporaryDirectory() as tmp:
        target = Path(tmp) / "after.sq"
        for path in paths:
            src = path.read_bytes()
            out = run("fmt", "--structured", "--stdin", data=src)
            assert run("fmt", "--structured", "--stdin", data=out) == out, path
            default = run("fmt", "--stdin", data=src)
            if args.baseline:
                assert default == subprocess.check_output(
                    [args.baseline, "fmt", "--stdin"], input=src), path
            changed += src != out
            different += out != default
            target.write_bytes(out)
            original = parse(path)
            assert original == parse(target), path
            if not original[0]:
                rejected += 1
                assert src == out, path
            if path in guests:
                builds = []
                # Exercise a nontrivial edit even on clean upstream examples.
                messy = Path(tmp) / "messy.sq"
                messy.write_bytes(b"".join(b" " * (len(line) - len(line.lstrip(b" "))) + line
                                            for line in src.splitlines(keepends=True)))
                restored = run("fmt", "--structured", "-", data=messy.read_bytes())
                assert restored == out and restored != messy.read_bytes(), path
                for entry in (path, messy, target):
                    wasm = Path(tmp) / "guest.wasm"
                    run("build", "--no-cache", entry, wasm)
                    builds.append(wasm.read_bytes())
                assert builds[0] == builds[1], path
                print(path.name, len(builds[0]), "identical Wasm bytes")
        if args.baseline:
            assert run("lint", "--json", *CORPUS) == subprocess.check_output(
                [args.baseline, "lint", "--json", *CORPUS], cwd=ROOT)
    print(f"{len(paths)} files, {changed} changed, {different} differ from default, "
          f"{rejected} rejected inputs left intact")


if __name__ == "__main__":
    main()
