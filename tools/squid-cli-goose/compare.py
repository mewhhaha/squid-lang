"""Check the editor corpus against reviewed outputs without modifying sources."""
import argparse
from collections import defaultdict
from hashlib import sha256
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "build/squid"
REFERENCE = ROOT / "tests/cli/editor.json"
CORPUS = ["examples", "std", "tests/lang", "tests/std"]


def run(*args, data=b""):
    return subprocess.check_output([CLI, *args], input=data, cwd=ROOT, timeout=60)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--record", action="store_true", help="replace reviewed format and lint digests")
    args = parser.parse_args()
    expected = {}
    if not args.record:
        expected = json.loads(REFERENCE.read_text())
    findings = json.loads(run("lint", "--json", *CORPUS))
    by_file = defaultdict(list)
    for entry in findings:
        by_file[entry["file"]].append(entry)
    results = {}
    failures = []
    for directory in CORPUS:
        for path in sorted((ROOT / directory).rglob("*.sq")):
            name = path.relative_to(ROOT).as_posix()
            source = path.read_bytes()
            formatted = run("fmt", "--stdin", data=source)
            if run("fmt", "--stdin", data=formatted) != formatted:
                failures.append(f"{name} changes on a second pass")
            diagnostics = json.dumps(by_file.pop(name, []), sort_keys=True).encode()
            results[name] = {key: sha256(value).hexdigest() for key, value in
                             (("fmt", formatted), ("lint", diagnostics))}
            if not args.record:
                for key, digest in results[name].items():
                    if digest != expected.get(name, {}).get(key):
                        failures.append(f"{name} {key} output changed")
    if by_file:
        failures.append(f"Diagnostics outside the corpus: {list(by_file)}")
    failures.extend(f"Removed {name}" for name in sorted(expected.keys() - results.keys()))
    if failures:
        raise SystemExit("\n".join(failures))
    if args.record:
        REFERENCE.write_text(json.dumps(results, indent=2, sort_keys=True) + "\n")
    print(f"Checked {len(findings)} lint diagnostics and {len(results)} files, including a second format pass")


if __name__ == "__main__":
    main()
