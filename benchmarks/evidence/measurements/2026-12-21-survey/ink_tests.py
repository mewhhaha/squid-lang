"""Measure standalone Ink test modules with Pen's indexing and import settings."""
import csv
import json
import os
import re
from pathlib import Path
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor, as_completed

from survey import INK, ROOT, targets


def test(path, label):
    cmd = [ROOT / 'build/squid', 'test', '--runtime-index-checks', '--alias',
           f'pen/={INK}/tests/fixtures/pen', '--json', path.relative_to(INK)]
    if label:
        cmd.extend(["--filter", label])
    start = time.monotonic()
    run = subprocess.run(cmd, cwd=INK, capture_output=True, timeout=180, env=dict(
        os.environ, SQUID_HOME=str(ROOT), SQUIDC_BIN=str(ROOT / 'compiler-goose/build/squidc-goose')))
    result = json.loads(run.stdout)
    if label and result['testsPassed'] != 1:
        raise ValueError((label, result))
    return dict(case=label, module=str(path.relative_to(INK)), elapsed_ms=round((time.monotonic()-start)*1000),
                passed=result['testsPassed'], failed=result['testsFailed'],
                error=' '.join(s.splitlines()[0][:130] for s in result['failures'])[:240])


if __name__ == '__main__':
    selected = [p for p, mode in targets() if p.is_relative_to(INK / 'tests')
                and (mode == 'test' or p.parent.name == 'rejected')]
    jobs = [(p, '') for p in selected]
    if '--cases' in sys.argv:
        jobs = [(p, label) for p in selected if p.stem in ('prepared-physics', 'rollback', 'shadow')
                for label in re.findall(r'^test "([^"]+)"', p.read_text(), re.M)]
    with ThreadPoolExecutor(4) as pool, Path(sys.argv[1]).open('w') as stream:
        writer = csv.DictWriter(stream, ['module', 'case', 'elapsed_ms', 'passed', 'failed', 'error'], lineterminator='\n')
        writer.writeheader()
        for job in as_completed([pool.submit(test, p, label) for p, label in jobs]):
            writer.writerow(job.result())
            stream.flush()
