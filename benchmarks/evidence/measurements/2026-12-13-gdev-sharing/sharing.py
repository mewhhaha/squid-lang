"""Measure library sharing on fresh Gdev builds, then check a second revision."""
import argparse
from hashlib import sha256
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-13-gdev-libraries")
from library import config, digest, measure, prepare, ProjectClient, record


def memory(cfg, bundle, sample, tag):
    with ProjectClient(**cfg, frontend_workers=8, profile_backend=True,
                       dependencies=str(bundle[0]), startup_timeout_ms=180000) as client:
        for iteration in range(2):
            result = client.build(timeout_ms=180000)
            stats = result.stats
            assert result.success and stats["cachedModules"] == bundle[1]
            profile = stats["phaseProfile"]
            assert profile["checking"]["parallel_worker_jobs"] == 226
            assert not profile["checking"]["parallel_retries"]
            record(sample=sample, tag=tag, iteration=iteration,
                   peak_kib=profile["peak_rss_kib"])


def library_cases(root, binaries, tmp):
    cases = {}
    for tag, compiler in binaries.items():
        cfg = config(root, compiler)
        cache = Path(tmp).resolve() / tag
        cache.mkdir()
        os.environ["SQUID_CACHE_DIR"] = str(cache)
        bundle = prepare(cfg, cache, True)
        del os.environ["SQUID_CACHE_DIR"]
        image, = (cache / "squid-project").glob("library-*")
        assert bundle[1] == 115
        record(tag=tag, image_bytes=image.stat().st_size)
        cases[tag] = dict(cfg, cache_dir=str(cache)), bundle
    return cases


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--root", type=Path, default=Path(".."))
    parser.add_argument("--pairs", type=int, default=12)
    parser.add_argument("--memory", type=int, default=3)
    args = parser.parse_args()
    binaries = dict(previous=args.baseline, shared=args.candidate)
    inputs = digest(args.root)
    hashes = {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    record(inputs=inputs, binaries=hashes)
    with TemporaryDirectory() as tmp:
        cases = library_cases(args.root, binaries, tmp)
        cases["source"] = config(args.root, args.candidate), None
        cases["previous_source"] = config(args.root, args.baseline), None
        for pair in range(-1, args.pairs):
            order = list(cases)
            index = (pair // 2) % len(order)
            order = order[index:] + order[:index]
            for tag in order[::(-1 if pair % 2 else 1)]:
                wasm = Path(tmp) / (tag + ".wasm") if pair == -1 else None
                row = measure(*cases[tag], pair == -1, wasm)
                assert row["fresh"] + row["cached"] == 341
                record(pair=pair, tag=tag, **row)
        for sample in range(args.memory):
            for tag in list(binaries)[::(-1 if sample % 2 else 1)]:
                memory(*cases[tag], sample, tag)
        outputs = set()
        for tag in binaries:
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
