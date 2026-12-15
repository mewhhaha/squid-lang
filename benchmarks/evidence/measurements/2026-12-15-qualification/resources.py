"""Recheck edit receipts and compare an input-dependent scratch bound with ABI counters."""
from pathlib import Path
import json
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "2026-12-15-evidence"))
from receipts import check, instrument, run
from scripts.check_optimizations import RegionChecks
from scripts.integration.project_client import ProjectClient


def evaluate(bound, args):
    total = bound["constant"]
    for term in bound["alignedProducts"]:
        n = args[term["parameter"]]
        a = term["alignment"]
        total += ((n * term["stride"] + a - 1) // a) * a
    return total


def measure(compiler, path):
    control = check(compiler, path)
    for row in control["edits"]:
        for key in ("dependencies", "recomputed", "reused", "properties", "unknownCosts"):
            del row[key]
    src = HERE / "dynamic.sq"
    with ProjectClient(executable=compiler, entry=src, prelude=Path("std/prelude.sq"),
                       std_root=Path("std"), runtime_index_checks=True) as client:
        result = client.build()
        assert result.success, result.diagnostics
        record = RegionChecks().check(result.wasm, "run")
        assert record["upperBytes"]["scratch"] is None
        bounds = record["symbolicBytes"]
        assert bounds["scratch"] == bounds["payload"]
        observed = run(instrument(result.wasm))
        assert [x[0] for x in observed] == [0, 7, 7, 7]
        samples = []
        for n, (_, scratch, _) in zip([0, 1, 7, 32], observed, strict=True):
            limit = evaluate(bounds["scratch"], [n])
            assert scratch <= limit
            samples.append(dict(n=n, observed=scratch, bound=limit))
        control.update(symbolic=bounds, samples=samples)
    return control


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        print(json.dumps(measure(Path(sys.argv[1]), Path(tmp) / "main.sq"), indent=1))
