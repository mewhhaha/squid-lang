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
    parser.add_argument("--all-tracked", action="store_true", help="include all tracked Squid files")
    args = parser.parse_args()

    def tracked(root):
        files = subprocess.check_output(["git", "ls-files", "-z", "--", "*.sq"], cwd=root)
        return [root / name for name in files.decode().split("\0") if name]

    paths = [p for d in CORPUS for p in sorted((ROOT / d).rglob("*.sq"))]
    if args.all_tracked:
        paths = tracked(ROOT)
    guests = [ROOT / "examples/scalar.sq", ROOT / "examples/streams.sq"]
    if args.all_tracked:
        guests.extend(ROOT / "tests/cli/guest" / name for name in (
            "array_and_composite_mutation_witnesses_2.sq",
            "captured_iteration.sq",
            "indirect_mutation_and_process_ownership.sq",
            "lanes_in_elements_keep_their_values.sq",
            "sum_narrowing_eliminates_redundant_arms_and_else_guards.sq",
        ))
    if args.tools:
        tools = sorted((args.tools.resolve() / "src").glob("*.sq"))
        assert tools
        paths.extend(tracked(args.tools.resolve()) if args.all_tracked else tools)
        guests.extend(tools)

    def parse(path):
        result = subprocess.run([args.compiler, "parse", path], capture_output=True, timeout=30)
        assert result.returncode in (0, 1), result
        record = json.loads(result.stdout.splitlines()[-1])
        assert record["kind"] == "compilation"
        return record["success"], [record["stats"][k] for k in ("tokens", "syntax_nodes", "syntax_extra_words")]

    changed = different = rejected = wide_before = wide_after = 0
    with tempfile.TemporaryDirectory() as tmp:
        target = Path(tmp) / "after.sq"
        for path in paths:
            src = path.read_bytes()
            out = run("fmt", "--stdin", data=src)
            assert run("fmt", "--stdin", data=out) == out, path
            if args.baseline:
                previous = subprocess.check_output([args.baseline, "fmt", "--stdin"], input=src)
                different += out != previous
                wide_before += sum(len(line) > 100 for line in previous.splitlines())
                wide_after += sum(len(line) > 100 for line in out.splitlines())
            changed += src != out
            target.write_bytes(out)
            original = parse(path)
            assert original == parse(target), path
            if not original[0]:
                rejected += 1
                assert src == out, path
            elif args.all_tracked:
                # A guard that returns every input unchanged is idempotent.
                # Demand a real edit even on already clean valid files.
                assert run("fmt", "-", data=src + b"\n\n") == out, path
            if path in guests:
                builds = []
                # Exercise a nontrivial edit even on clean upstream examples.
                messy = Path(tmp) / "messy.sq"
                messy.write_bytes(b"".join(b" " * (len(line) - len(line.lstrip(b" "))) + line
                                            for line in src.splitlines(keepends=True)))
                restored = run("fmt", "-", data=messy.read_bytes())
                assert restored == out and restored != messy.read_bytes(), path
                for entry in (path, messy, target):
                    wasm = Path(tmp) / "guest.wasm"
                    run("build", "--no-cache", entry, wasm)
                    builds.append(wasm.read_bytes())
                assert builds[0] == builds[1] == builds[2], path
                print(path.name, len(builds[0]), "identical Wasm bytes")
    if args.baseline:
        print(f"{different} differ from baseline, lines over 100 bytes {wide_before} -> {wide_after}")
    print(f"{len(paths)} files, {changed} changed, "
          f"{rejected} rejected inputs left intact")


if __name__ == "__main__":
    main()
