"""Probe whether the existing standalone dependency writer accepts Gdev's std imports."""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

MODULES = ("array bytes codec default equality flat functor hash kernel map ops ord "
           "runtime set simd string string_pattern text vector word").split()


def probe(compiler, root, module, source=None):
    entry = root / "main.sq"
    output = root / f"{module}.sqdep"
    if source is not None:
        (root / "example.sq").write_text(source + "\n")
        target = "./example"
    else:
        target = f"std/{module}"
    entry.write_text(f'import * as lib from "{target}"\nio run (): U32 => return 0\n')
    result = subprocess.run([compiler.resolve(), "dependencies", entry, output,
                             "--prelude", Path("std/prelude.sq").resolve(),
                             "--std-root", Path("std").resolve(), "--inference-budget", "40000000"],
                            capture_output=True, text=True)
    records = [json.loads(line) for line in result.stdout.splitlines()]
    stats = records[-1]
    assert stats["kind"] == "cache_metrics" and stats["work"]["frontend_us"] > 0
    if result.returncode:
        assert not output.exists()
        if records[0]["code"] == "result_not_owned":
            assert records[0]["stage"] == "lower"
            assert Path(records[0]["filename"]).name == "example.sq"
            assert (records[0]["start"],records[0]["end"]) == (47,48)
            return records[0]["code"]
        assert records[0]["code"] == "InvalidArtifact"
        assert not stats["work"]["freeze_us"] and not stats["work"]["encode_us"]
        return records[0]["code"]
    assert stats["success"] and output.stat().st_size
    output.unlink()
    return "written"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    args = parser.parse_args()
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        cases = dict.fromkeys(MODULES)
        cases.update({
            "identity": "pub func example (x: String): String => return x",
            "length": "pub func example (x: String): U32 => return x.length",
            "maybe": "pub func example (x: Maybe U32): Maybe U32 => return x",
            "empty": 'pub func example (): String => return ""',
            "byte_array": 'pub func example (): #[U8] => return "a"',
        })
        for module, source in cases.items():
            a = probe(args.baseline, root, module, source)
            b = probe(args.candidate, root, module, source)
            assert b == ("result_not_owned" if module == "identity" else "written")
            print(module, a, b, flush=True)


if __name__ == "__main__":
    main()
