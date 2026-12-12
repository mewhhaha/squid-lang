"""Measure fresh checker workers on growing constant sets and Pen's protocol."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import shutil
from statistics import median
from tempfile import TemporaryDirectory

from scripts.integration.project_client import ProjectClient


def measure(entry, compilers, pairs, case, sources=None, **options):
    hashes = set()
    jobs = set()
    cpu = {tag: [] for tag in compilers}
    for pair in range(pairs):
        for tag in list(compilers)[::(-1)**pair]:
            with ProjectClient(executable=str(compilers[tag].resolve()), entry=str(entry),
                               frontend_workers=4, profile_backend=True, **options) as client:
                build = client.build(sources=sources)
            assert build.success, build.diagnostics
            assert build.stats["cachedModules"] == 0
            checking = build.stats["phaseProfile"]["checking"]
            assert checking["parallel_retries"] == 0
            assert checking["parallel_worker_jobs"] == build.stats["freshModules"] >= 17
            jobs.add(checking["parallel_worker_jobs"])
            cpu[tag].append(checking["parallel_worker_cpu_us"])
            hashes.add(sha256(build.wasm).hexdigest())
    assert len(hashes) == len(jobs) == 1
    digest = hashes.pop()
    print(json.dumps(dict(case=case, modules=jobs.pop(), worker_us=cpu,
                          median_us={tag: median(values) for tag, values in cpu.items()},
                          wasm=digest)), flush=True)
    return digest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--root", type=Path, default=Path(".."))
    parser.add_argument("--pairs", type=int, default=8)
    args = parser.parse_args()
    compilers = dict(baseline=args.baseline, candidate=args.candidate)
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        # Keep even the smallest case above the parallel checker threshold.
        identity = "func id (n: U32) => return n\n"
        imports = ""
        for i in range(16):
            (root / f"x{i}.sq").write_text(identity)
            imports += f'import {{ id as x{i} }} from "./x{i}"\n'
        entry = root / "main.sq"
        entry.write_text(imports + "io answer (n: U32): U32 => return x0 n\n")
        for size in (400, 800, 1600, 3200):
            constants = "".join(f"const k{i} = {i}\n" for i in range(size))
            (root / "x0.sq").write_text(constants + "func id (n: U32) => return @u32.add n k0\n")
            measure(entry, compilers, args.pairs, size)

        (root / "x0.sq").write_text(identity)
        shutil.copytree(args.root / "gdev/pen", root / "pen")
        entry.write_text(imports + 'import * as p from "./pen/protocol"\n'
                         "io answer (n: U32): U32 => return p.max_state_floats\n")
        path = root / "pen/protocol.sq"
        source = path.read_text()
        typed, count = re.subn(r"^(const \w+) = ([0-9]+)$", r"\1: U32 = \2", source, flags=re.M)
        assert count > 0
        # The overlay controls for unrelated imports, freezing and lowering.
        options = dict(prelude=str(Path("std/prelude.sq").resolve()), std_root=str(Path("std").resolve()))
        digest = measure(entry, compilers, args.pairs, "pen/protocol.sq", {str(path): source}, **options)
        control = measure(entry, compilers, args.pairs, f"{count} explicit widths", {str(path): typed}, **options)
        assert digest == control


if __name__ == "__main__":
    main()
