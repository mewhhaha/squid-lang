"""Bundle numeric observations and fingerprints only. Exclude client code, binaries and paths."""
import argparse
import io
import json
from pathlib import Path
import tarfile

from common import digest
from ports import TABLES, SCRIPT, FINDINGS, LINE


def aliases(root):
    result = {str(TABLES): "binder", str(SCRIPT): "modifiers", str(FINDINGS): "diagnostics",
              str(LINE): "lines", "src/internal/stringutil/character.sq": "chars",
              "src/internal/syntax/field.sq": "fields"}
    for path in sorted(root.glob("*/manifest.json")):
        controls = json.loads(path.read_text()).get("controls", {})
        if not controls:
            continue
        entries = sorted(name for name in next(iter(controls.values()))["entries"] if name != "src/tsc.sq")
        assert len(entries) == 38
        for i, source in enumerate(entries, 1):
            result[source] = f"entry-{i:02}"
            for suffix in (".so", ".wasm"):
                result[Path(source).stem + suffix] = result[source] + suffix
        return result
    raise ValueError("missing entry inventory")


def redact(item, labels):
    if isinstance(item, dict):
        out = {}
        for k, v in item.items():
            if k == "sources" and isinstance(v, dict) and "delta" not in v:
                # The inventory already stores a digest of paths and contents.
                assert len(v) == 572
                continue
            if k == "predicates" and isinstance(v, list):
                v = list(range(len(v)))
            out[labels.get(k, k)] = redact(v, labels)
        return out
    if isinstance(item, list):
        return [redact(v, labels) for v in item]
    if isinstance(item, str):
        return labels.get(item, item)
    return item


def collect(root):
    labels = aliases(root)
    files = ("metadata.json", "footprint.jsonl", "ports.json", "checks.json", "capacity.json",
             "core/*.jsonl", "words.jsonl", "strict.jsonl",
             "scanner/build.json", "scanner/*.jsonl", "predicates/build.json", "predicates/*.jsonl",
             "primitive-predicates/build.json", "primitive-predicates/*.jsonl",
             "lookup/build.json", "lookup/*.jsonl",
             "kernels/build.json", "kernels/*.jsonl",
             "collections/build.json", "collections/time.jsonl", "slices/build.json", "slices/*.jsonl",
             "primitive-slices/build.json", "primitive-slices/*.jsonl",
             "guest-check/end-to-end.json", "guest-check/predicate-calls.json",
             "primitive-check/end-to-end.json", "primitive-check/graph-calls.json",
             "literal-check/end-to-end.json", "literal-check/graph-calls.json",
             "audit-*/*-functions.json",
             "*/manifest.json", "*/samples.jsonl", "*/answers.json")
    for pattern in files:
        for path in sorted(root.glob(pattern)):
            name = path.relative_to(root).as_posix()
            lines = path.read_text().splitlines() if path.suffix == ".jsonl" else [path.read_text()]
            data = "".join(json.dumps(redact(json.loads(s), labels), sort_keys=True,
                                      separators=(",", ":")) + "\n" for s in lines).encode()
            assert data and all(k not in data for k in (b"/workspace/", b"/home/", b"tests/squid/", b"src/internal/")), name
            yield name, data


def write(root, output):
    with tarfile.open(output, "w:xz") as archive:
        for name, data in collect(root):
            member = tarfile.TarInfo(name)
            member.size = len(data)
            archive.addfile(member, io.BytesIO(data))
    with tarfile.open(output) as archive:
        for name, data in collect(root):
            assert archive.extractfile(name).read() == data
    print(digest(output.read_bytes()), output.name)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("root", type=Path)
    cli.add_argument("output", type=Path)
    args = cli.parse_args()
    write(args.root, args.output)
