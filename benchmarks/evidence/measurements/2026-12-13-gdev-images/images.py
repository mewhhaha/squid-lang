"""Fresh Gdev processes, comparing source, portable bundles and prepared images."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parent.with_name("2026-12-13-gdev-libraries")))
from library import ProjectClient, config, digest, measure, prepare, record


def admission(cfg, bundle, cache, repeats):
    path, count = bundle
    cmd = [cfg["executable"], "build-project", path.with_suffix(".sq"),
           path.with_suffix(".wasm"), "--dependencies", path,
           "--prelude", cfg["prelude"], "--std-root", cfg["std_root"],
           "--inference-budget", str(cfg["inference_budget"])]
    if cfg["runtime_index_checks"]:
        cmd.append("--runtime-index-checks")
    for key, value in cfg["imports"].items():
        cmd.extend(["--alias", key + "=" + value])
    for index in range(repeats):
        for hit in ([False, True] if index % 2 == 0 else [True, False]):
            env = {"SQUID_CACHE_DIR": str(cache)} if hit else {}
            out = subprocess.run(cmd, env=env, capture_output=True, text=True, check=True)
            work = json.loads(out.stdout.splitlines()[-1])["work"]
            assert work["cached_modules"] == count and work["image_hit"] == hit
            record(probe=index, image=hit, **{k: work[k] for k in
                                            ("decode_us", "validation_us", "source_us")})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--digest-compiler", type=Path,
                        help="Also test an intermediate compiler using digest-keyed images")
    parser.add_argument("--root", type=Path, default=Path(".."))
    parser.add_argument("--pairs", type=int, default=12)
    parser.add_argument("--probes", type=int, default=5)
    parser.add_argument("--std-only", action="store_true")
    parser.add_argument("--source-comparison", action="store_true",
                        help="Measure only current source and mapped builds")
    parser.add_argument("--wasm", type=Path)
    args = parser.parse_args()
    inputs = digest(args.root)
    binaries = dict(baseline=args.baseline, candidate=args.candidate)
    if args.digest_compiler:
        binaries["digest"] = args.digest_compiler
    hashes = {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    record(inputs=inputs, binaries=hashes)
    old, new = config(args.root, args.baseline), config(args.root, args.candidate)
    with TemporaryDirectory() as tmp:
        cache = Path(tmp).resolve()
        os.environ.pop("SQUID_CACHE_DIR", None)
        cases = {}
        if not args.source_comparison:
            previous = prepare(old, cache, not args.std_only)
            saved = previous[0].rename(cache / "previous.sqdep"), previous[1]
            cases["previous"] = old, saved
        if args.digest_compiler:
            other = config(args.root, args.digest_compiler)
            other_cache = cache / "digest"
            other_cache.mkdir()
            os.environ["SQUID_CACHE_DIR"] = str(other_cache)
            other_bundle = prepare(other, other_cache, not args.std_only)
            other_image, = (other_cache / "squid-project").glob("library-*")
            record(digest_image_bytes=other_image.stat().st_size)
            cases["digest"] = dict(other, cache_dir=str(other_cache)), other_bundle
        os.environ["SQUID_CACHE_DIR"] = str(cache)
        bundle = prepare(new, cache, not args.std_only)
        del os.environ["SQUID_CACHE_DIR"]
        image, = (cache / "squid-project").glob("library-*")
        record(image_bytes=image.stat().st_size)
        cases["source"] = new, None
        if not args.source_comparison:
            cases["portable"] = new, bundle
        cases["mapped"] = dict(new, cache_dir=str(cache)), bundle
        for pair in range(-1, args.pairs):
            order = list(cases)
            offset = 0 if args.source_comparison else (pair // 2) % len(order)
            order = order[offset:] + order[:offset]
            for label in order[::(-1 if pair % 2 else 1)]:
                wasm = args.wasm if label == "mapped" and pair == -1 else None
                record(pair=pair, tag=label, **measure(*cases[label], pair == -1, wasm))
        if not args.source_comparison:
            admission(new, bundle, cache, args.probes)
        else:
            cases["portable"] = new, bundle
        # Compare emitted bytes without worker scheduling differences.
        outputs = set()
        for tag in cases.keys() - {"source"}:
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
