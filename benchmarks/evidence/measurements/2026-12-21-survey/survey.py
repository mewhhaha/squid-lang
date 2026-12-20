"""Profile direct fresh builds from three adjacent Squid source checkouts."""
import csv
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
from collections import Counter

ROOT = Path(__file__).resolve().parents[4]
WORK = ROOT.parent
INK = WORK / 'ink'
PEN = WORK / 'pen'
STD = ROOT / 'std'


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def sources(repo):
    files = subprocess.check_output(['git', 'ls-files', '-z', '*.sq'], cwd=repo)
    return [repo / name.decode() for name in files.split(b'\0') if name]


def targets():
    for repo in (PEN, INK, ROOT):
        for path in sources(repo):
            parts = path.relative_to(repo).parts
            if repo == PEN:
                if parts[0] != 'examples' or (parts[2:] != ('src', 'main.sq') and parts[2] != 'tests'):
                    continue
            if repo == INK and parts[0] not in ('examples', 'tests', 'tools'):
                continue
            if repo == ROOT and (parts[0] not in ('examples', 'benchmarks', 'website') or parts[1] == 'evidence'):
                continue
            text = path.read_text()
            if 'tests' in parts and re.search(r'^test\s', text, re.M):
                yield path, 'test'
            elif re.search(r'^io\s', text, re.M):
                yield path, 'build'
            elif re.search(r'^test\s', text, re.M):
                yield path, 'test'


def command(cc, path, mode, temp, workers=0):
    opts = ['--std-root', STD]
    if '// prelude: none' not in path.read_text().splitlines()[:5]:
        opts.extend(['--prelude', STD / 'prelude.sq'])
    if path.name == 'ink_ecs_bench.sq':
        opts.extend(['--alias', f'ink/={INK}/lib'])
    if path.is_relative_to(INK):
        repo = INK
        settings = json.loads((repo / 'pen.json').read_text())['compiler']['settings']
        for alias, directory in settings['imports'].items():
            opts.extend(['--alias', f'{alias}={(repo / directory).resolve()}'])
        if settings.get('runtimeIndexChecks'):
            opts.append('--runtime-index-checks')
        if 'inferenceBudget' in settings:
            opts.extend(['--inference-budget', str(settings['inferenceBudget'])])
    if workers:
        opts.extend(['--frontend-workers', str(workers)])
    if mode == 'test':
        opts.append('--test')
    return [cc, 'build-project', path, temp / 'app.wasm', *opts]


def run(cmd):
    wasm = cmd[3]
    wasm.unlink(missing_ok=True)
    start = time.perf_counter_ns()
    result = subprocess.run(cmd, capture_output=True, timeout=60)
    wall = (time.perf_counter_ns() - start) // 1000
    records = [json.loads(line) for line in result.stdout.splitlines()]
    stats = {}
    if records and records[-1]['kind'] == 'compilation':
        stats = records.pop()
    row = dict(wall_us=wall, status=result.returncode, code='', location='', message='', wasm='')
    if result.returncode or not stats.get('success'):
        if not records:
            raise RuntimeError((cmd, result.stderr[-500:]))
        diag = records[0]
        row.update(code=diag['code'], location=diag.get('filename', '').replace(str(WORK) + '/', ''),
                   message=diag.get('message', '')[:180])
    else:
        row['wasm'] = digest(wasm)
    for k in ('files', 'source_bytes', 'check_us', 'load_us', 'lower_us', 'emit_us',
              'body_elaborations', 'body_lowerings', 'emitted_functions'):
        row[k] = stats.get(k, 0)
    return row, stats, result.stderr.decode()


def profile(path, stats, log):
    names, jobs, waits = {}, {}, Counter()
    for line in log.splitlines():
        if line.startswith('source-unit: '):
            _, uid, name = line.split(maxsplit=2)
            names[int(uid)] = name.replace(str(WORK) + '/', '')
        if line.startswith('unit '):
            unit, pid, *values = map(int, line.split()[1:])
            jobs[unit] = values
        if line.startswith('wait '):
            consumer, producer, duration, binding = map(int, line.split()[1:])
            waits[consumer, producer, binding] += duration
    counts = stats['phase_profile']['checking']
    assert len(jobs) == counts['parallel_worker_jobs'], path
    assert sum(sum(row[-3:]) for row in jobs.values()) == counts['parallel_worker_cpu_us'], path
    assert sum(row[3] for row in jobs.values()) == sum(waits.values()), path
    return names, jobs, waits


def survey(cc, out):
    out.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory() as tmp, (out/'survey.csv').open('w') as stream, \
            (out/'units.csv').open('w') as units, (out/'edges.csv').open('w') as edges:
        temp = Path(tmp)
        writer = None
        jobs_csv = csv.writer(units, lineterminator='\n')
        jobs_csv.writerow('entry module start_us end_us cpu_us wait_us check_us freeze_us lower_us'.split())
        deps = csv.writer(edges, lineterminator='\n')
        deps.writerow('entry consumer producer binding wait_us'.split())
        for path, mode in targets():
            if path.is_relative_to(PEN):
                continue  # Pen requires a session with native assets.
            name = str(path.relative_to(WORK))
            cmd = command(cc, path, mode, temp)
            row, stats, log = run(cmd + ['--profile', '--report-alloc'])
            runtime = '--runtime-index-checks' in cmd
            if row['code'] in ('index_proof_required', 'array_bounds') and not runtime:
                row, stats, log = run(cmd + ['--runtime-index-checks', '--profile', '--report-alloc'])
                runtime = True
            row = dict(entry=name, mode=mode, runtime_checks=int(runtime), **row, workers=0, last='', span_us=0)
            if row['wasm']:
                names, jobs, waits = profile(path, stats, log)
                row['workers'] = stats['phase_profile']['checking']['parallel_worker_processes']
                if jobs:
                    last = max(jobs, key=lambda uid: jobs[uid][1])
                    row.update(last=names[last], span_us=jobs[last][1])
                    for uid in sorted(jobs):
                        jobs_csv.writerow([name, names[uid], *jobs[uid]])
                    for (c, p, k), duration in sorted(waits.items()):
                        deps.writerow([name, names[c], names[p], k, duration])
            else:
                print(name, row['code'], row['message'], flush=True)
            if not writer:
                writer = csv.DictWriter(stream, row.keys(), lineterminator='\n')
                writer.writeheader()
            writer.writerow(row)
            stream.flush()


if __name__ == '__main__':
    survey(Path(sys.argv[1]).resolve(), Path(sys.argv[2]))
