"""Profile one live Gdev build against an already prepared std + Ink library."""
from hashlib import sha256
import json
from pathlib import Path
import sys

sys.path.insert(0, "benchmarks/evidence/measurements/2026-12-13-gdev-libraries")
from library import config, ProjectClient

compiler, library = map(Path, sys.argv[1:])
cfg = config(Path("..").resolve(), compiler)
with ProjectClient(**cfg, frontend_workers=8, cache_dir=str(library.parent.resolve()),
                   dependencies=str(library.resolve()), profile_backend=True,
                   startup_timeout_ms=180000) as client:
    result = client.build(timeout_ms=180000)
    assert result.success and result.stats["cachedModules"] == 115
    profile = result.stats["phaseProfile"]
    checking = profile["checking"]
    assert checking["parallel_worker_jobs"] == 226 and not checking["parallel_retries"]
    print(json.dumps({
        "compiler": sha256(compiler.read_bytes()).hexdigest(),
        "phases_us": {k: v["us"] for k, v in profile["phases"].items() if v["us"]},
        "checking": {k: checking[k] for k in (
            "parallel_worker_jobs", "parallel_worker_reply_bytes", "parallel_worker_cpu_us",
            "import_requests", "imported_schemes", "type_nodes")},
        "import_nodes_added": checking["normalization"]["import_nodes_added"],
    }, indent=2))
