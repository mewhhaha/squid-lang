"""Run the extra observer and Squid-TS's own parser and binder exports on identical inputs."""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile

from common import HERE, digest, write_json
from measure import COMPARISONS, TAGS, cold, variant
from ports import prepare


def check(args):
    out = args.out.resolve()
    out.mkdir(exist_ok=True, parents=True)
    records = {}
    for tag in args.tags:
        dest = out / tag
        dest.mkdir(exist_ok=True)
        executable = (args.main if tag == "stock" else args.compiler).resolve()
        builds = {}
        with tempfile.TemporaryDirectory() as work:
            root = Path(work) / "client"
            prepare(args.ts, root, variant(tag))
            shutil.copyfile(HERE / "slice.sq", root / "slice.sq")
            for program in ("slice.sq", "tests/squid/parser.sq", "tests/squid/bind.sq"):
                name = Path(program).stem
                builds[name] = cold(executable, tag, root, Path(program), False, 1, dest)
                print(tag, name, builds[name]["wasm_bytes"], flush=True)
        records[tag] = dict(compiler=digest(executable.read_bytes()), builds=builds)
    write_json(out / "build.json", records)
    with (out / "check.jsonl").open("w") as log:
        subprocess.run(["node", HERE / "slice.mjs", out, *args.tags], check=True, stdout=log)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("ts", type=Path)
    cli.add_argument("out", type=Path)
    cli.add_argument("--main", type=Path, required=True)
    cli.add_argument("--compiler", type=Path, required=True)
    cli.add_argument("--tags", choices=TAGS, nargs="+", default=COMPARISONS)
    check(cli.parse_args())
