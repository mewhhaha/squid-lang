"""Measure Gdev with three release compilers and isolated verified libraries."""
import argparse
from hashlib import sha256
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-13-gdev-sharing")
from sharing import config, digest, library_cases, measure, ProjectClient, record


def profile(cfg, bundle):
    with ProjectClient(**cfg, frontend_workers=8, profile_backend=True,
                       dependencies=str(bundle[0]) if bundle else None,
                       startup_timeout_ms=180000) as client:
        result = client.build(timeout_ms=180000)
    assert result.success and result.wasm, result.diagnostics
    stats = result.stats
    assert not stats.get("artifactHit")
    assert stats["cachedModules"] == (115 if bundle else 0)
    checking = stats["phaseProfile"]["checking"]
    assert checking["parallel_worker_jobs"] == stats["freshModules"]
    assert checking["parallel_retries"] == 0
    return dict(fresh=stats["freshModules"], cached=stats["cachedModules"],
                types=checking["type_nodes"], requests=checking["import_requests"],
                added=checking["normalization"]["import_nodes_added"],
                visited=checking["normalization"]["import_depth_entries"],
                reply_bytes=checking["parallel_worker_reply_bytes"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("old", type=Path, help="published 0.11.1 bin/squidc")
    parser.add_argument("base", type=Path, help="release build of 78d9f183")
    parser.add_argument("new", type=Path, help="0.12.1 candidate")
    parser.add_argument("--root", type=Path, default=Path(".."))
    parser.add_argument("--pairs", type=int, default=10)
    parser.add_argument("--profiles", type=int, default=3)
    args = parser.parse_args()
    binaries = dict(old=args.old, base=args.base, new=args.new)
    inputs = digest(args.root)
    hashes = {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    record(inputs=inputs, binaries=hashes)
    with TemporaryDirectory() as tmp:
        cases = {tag: (config(args.root, compiler), None) for tag, compiler in binaries.items()}
        cases.update(library_cases(args.root, dict(base_lib=args.base, new_lib=args.new), tmp))
        for sample in range(args.profiles):
            for tag in cases:
                record(sample=sample, tag=tag, **profile(*cases[tag]))
        for pair in range(args.pairs):
            order = list(cases)
            index = (pair // 2) % len(order)
            order = order[index:] + order[:index]
            for tag in order[::(-1 if pair % 2 else 1)]:
                wasm = Path(tmp) / (tag + ".wasm") if pair == 0 else None
                row = measure(*cases[tag], False, wasm)
                assert row["fresh"] + row["cached"] == 341
                record(pair=pair, tag=tag, **row)
        outputs = set()
        for tag in ("base_lib", "new_lib"):
            cfg, (library, count) = cases[tag]
            with ProjectClient(**cfg, frontend_workers=1, dependencies=str(library),
                               startup_timeout_ms=180000) as client:
                result = client.build(timeout_ms=180000)
            assert result.success and result.stats["cachedModules"] == count
            outputs.add(sha256(result.wasm).hexdigest())
        assert len(outputs) == 1, outputs
        record(serial_wasm=outputs.pop())
    assert inputs == digest(args.root)
    assert hashes == {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    record(inputs=inputs)


if __name__ == "__main__":
    main()
