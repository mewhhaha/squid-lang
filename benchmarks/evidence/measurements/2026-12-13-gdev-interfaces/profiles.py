"""Audit the worker path separately from timed builds, including an edited prelude."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
from tempfile import TemporaryDirectory

from scripts.integration.gdev_project import gdev_project
from scripts.integration.project_client import ProjectClient


def project(root, std, binary, name, entry):
    if name != "ink":
        return gdev_project(root / name, std, "src/main.sq", binary)
    return dict(executable=str(binary), entry=str(entry), prelude=str(std / "prelude.sq"),
                std_root=str(std), inference_budget=40_000_000, runtime_index_checks=True,
                imports={"ink/": str(root / "ink/lib"),
                         "pen/": str(root / "ink/tests/fixtures/pen")})


def record(config, label, name, overlay=None):
    with ProjectClient(**config, frontend_workers=8, profile_backend=True) as client:
        build = client.build(sources=overlay, timeout_ms=180_000)
    assert build.success and build.wasm, build.diagnostics
    stats = build.stats
    assert stats["sourceLoad"]["reusedSyntaxModules"] == stats["cachedModules"] == 0
    assert not stats.get("artifactHit")
    check = stats["phaseProfile"]["checking"]
    assert check["parallel_retries"] == 0
    assert check["parallel_worker_jobs"] == stats["freshModules"]
    verified = check.get("verified_preludes", 0)
    assert verified == int(label == "candidate"), (label, name, check)
    assert check["modules"] + verified == check["parallel_worker_jobs"]
    return dict(project=name, tag=label, wasm=sha256(build.wasm).hexdigest(),
                bytes=stats["sourceBytes"], loaded=stats["freshModules"],
                checked=check["modules"], verified=verified,
                **{k: stats["frontend"][k] for k in ("body_elaborations", "body_lowerings")},
                **{k: check[k] for k in ("scheme_calls", "type_nodes", "parallel_worker_cpu_samples")})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--root", type=Path, default=Path(".."))
    args = parser.parse_args()
    root = args.root.resolve()
    std = Path("std").resolve()
    prelude = std / "prelude.sq"
    with TemporaryDirectory() as tmp:
        entry = Path(tmp) / "ink-all.sq"
        lib = root / "ink/lib"
        entry.write_text("".join(
            f'import * as lib{i} from "ink/{path.relative_to(lib).with_suffix("")}"\n'
            for i, path in enumerate(sorted(lib.rglob("*.sq")))) + "io run (): U32 => return 0\n")
        rows = []
        for name in ("gdev", "wchair", "ink"):
            old = project(root, std, args.baseline.resolve(), name, entry)
            new = project(root, std, args.candidate.resolve(), name, entry)
            before = record(old, "baseline", name)
            after = record(new, "candidate", name)
            assert before["bytes"] == after["bytes"] and before["loaded"] == after["loaded"]
            rows.extend([before, after])
            if name == "gdev":
                miss = record(new, "edited", name, {str(prelude): prelude.read_text() + "\n"})
                for k in ("checked", "body_elaborations", "body_lowerings"):
                    assert miss[k] == before[k]
                rows.append(miss)
    print(json.dumps(rows, indent=2))


if __name__ == "__main__":
    main()
