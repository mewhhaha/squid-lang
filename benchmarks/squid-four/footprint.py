"""Count changed source separately from experiments, generated output, tests and docs."""
import argparse
from collections import Counter
import json
from pathlib import Path
import subprocess


def count(file):
    if not file:
        return Counter()
    data = file.read_bytes()
    lines = data.splitlines()
    return Counter(files=1, bytes=len(data), lines=len(lines),
                   nonblank=sum(1 for line in lines if line.strip()))


def groups(root):
    compiler = root / "compiler-goose"
    manifest = json.loads((compiler / "build/generated-sources.json").read_text())
    result = {part: {name: compiler / name for name in manifest[part]} for part in ("sources", "outputs")}
    result["identity"] = {name: compiler / name for name in ("src/source_identity.goose", "build/source-identity.json")}
    result["cli"] = {"runner.goose": root / "tools/squid-cli-goose/runner.goose"}
    assert {p for p in (compiler / "src").rglob("*.goose")} == (
        set(result["sources"].values()) | set(result["outputs"].values()) | {compiler / "src/source_identity.goose"})
    for key in ("four", "tests", "harness", "docs"):
        result[key] = {}
    for folder in ("compiler-four", "benchmarks/squid-four"):
        for p in (root / folder).rglob("*"):
            if not p.is_file() or "__pycache__" in p.parts:
                continue
            key = "four" if folder == "compiler-four" else "harness"
            if p.suffix == ".md":
                key = "docs"
            elif p.name.startswith("test_") or p.name == "clock.sq":
                key = "tests"
            result[key][str(p.relative_to(root))] = p
    for name in ("tests/cli/instance.mjs", "tests/cli/test_collection_segments.py", "tests/tooling/test_four.py",
                 "tests/cli/test_three.py", "tests/cli/three.mjs"):
        if (root / name).is_file():
            result["tests"][name] = root / name
    return result


def compare(before, after):
    total, delta = Counter(), Counter()
    files = {}
    for path in sorted(before.keys() | after.keys()):
        old, new = before.get(path), after.get(path)
        a, b = count(old), count(new)
        total.update(b)
        delta.update(b)
        delta.subtract(a)
        if old is None:
            added, removed = b["lines"], 0
        elif new is None:
            added, removed = 0, a["lines"]
        elif old.read_bytes() != new.read_bytes():
            diff = subprocess.run(["git", "diff", "--no-index", "--numstat", old, new], capture_output=True)
            assert diff.returncode == 1, diff.stderr
            added, removed, _ = diff.stdout.split(b"\t", 2)
        else:
            continue
        files[path] = dict(add=int(added), delete=int(removed))
        delta.update(files[path])
    assert delta["add"] - delta["delete"] == delta["lines"]
    return dict(total=total, delta=delta, files=files)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("baseline", type=Path)
    cli.add_argument("builds", type=Path, nargs="+")
    args = cli.parse_args()
    base = groups(args.baseline)
    for build in args.builds:
        report = {name: compare(base[name], paths) for name, paths in groups(build).items()}
        print(json.dumps(dict(build=build.resolve().name, groups=report), sort_keys=True))
