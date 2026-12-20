"""Fresh, unchanged and comment-only builds in Pen's native asset mode."""
import csv
import hashlib
import json
from pathlib import Path
import sys
import time

from survey import PEN, ROOT, STD, targets

sys.path.insert(0, str(ROOT))
from scripts.integration.project_client import ProjectClient


def measure(cc, path):
    project = path.parents[1]
    settings = json.loads((project / 'pen.json').read_text())['compiler']['settings']
    entry = path
    overlay = {}
    if path.parent.name == 'tests':
        # Pen test imports are relative to src, even when the file is in tests.
        entry = project / 'src/test_fixture.sq'
        overlay[entry] = path.read_text()
    start = time.monotonic_ns()
    with ProjectClient(executable=cc, entry=entry, prelude=STD/'prelude.sq', std_root=STD,
                       imports={k: (project/v).resolve() for k, v in settings['imports'].items()},
                       native_assets=dict(roots=[project/r for r in settings['nativeAssets']['roots']]),
                       runtime_index_checks=settings['runtimeIndexChecks'],
                       inference_budget=settings.get('inferenceBudget'), frontend_workers=8) as client:
        fresh = client.build(sources=overlay)
        first = time.monotonic_ns()
        same = client.build(sources=overlay)
        second = time.monotonic_ns()
        edited = client.build(sources={entry: path.read_text()+'\n// edit\n'})
        third = time.monotonic_ns()
        for result in (fresh, same, edited):
            if not result.success or result.wasm != fresh.wasm:
                raise ValueError((path, result.diagnostics[:1], 'build failed or bytes changed'))
        return [(first-start)//1000, (second-first)//1000, (third-second)//1000,
                len(fresh.wasm), hashlib.sha256(fresh.wasm).hexdigest()]


if __name__ == '__main__':
    entries = [p for p, _ in targets() if p.is_relative_to(PEN)]
    with Path(sys.argv[2]).open('w') as stream:
        writer = csv.writer(stream, lineterminator='\n')
        writer.writerow('entry round fresh_us same_us comment_us bytes sha256'.split())
        for i in range(-1, 7):
            for path in entries[i:] + entries[:i]:
                row = measure(Path(sys.argv[1]).resolve(), path)
                if i >= 0:
                    writer.writerow([path.relative_to(PEN), i, *row])
            stream.flush()
