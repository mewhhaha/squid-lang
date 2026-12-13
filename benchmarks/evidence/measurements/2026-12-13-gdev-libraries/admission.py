"""Separate portable bundle decoding and validation using the CLI's cache metrics."""
from pathlib import Path
import argparse
import json
import subprocess
from tempfile import TemporaryDirectory

from library import config, prepare, record

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("compiler", type=Path)
parser.add_argument("--root", type=Path, default=Path(".."))
args = parser.parse_args()
cfg = config(args.root, args.compiler)
for ink in (False, True):
    with TemporaryDirectory() as tmp:
        bundle, count = prepare(cfg, Path(tmp), ink)
        entry = bundle.with_suffix(".sq")
        cmd = [cfg["executable"], "build-project", entry, entry.with_suffix(".wasm"),
               "--dependencies", bundle, "--prelude", cfg["prelude"],
               "--std-root", cfg["std_root"], "--inference-budget", str(cfg["inference_budget"])]
        if cfg["runtime_index_checks"]:
            cmd.append("--runtime-index-checks")
        for key, path in cfg["imports"].items():
            cmd.extend(["--alias", key + "=" + path])
        for run in range(5):
            result = subprocess.run(cmd, capture_output=True, text=True)
            assert result.returncode == 0, (result.stdout, result.stderr)
            work = json.loads(result.stdout.splitlines()[-1])["work"]
            assert work["cached_modules"] == count
            record(run=run, cached=count, **{key: work[key] for key in
                                              ("decode_us", "validation_us", "source_us")})
