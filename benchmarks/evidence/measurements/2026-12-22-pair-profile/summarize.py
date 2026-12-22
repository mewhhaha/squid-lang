"""Cross-check traces with hardware counters and print paired medians."""
import csv
from collections import defaultdict
from statistics import median, quantiles

with open('trace.csv') as f:
    trace = {r['module']: r for r in csv.DictReader(f)}
for version in ['0.18.34', '0.18.10']:
    runs = defaultdict(dict)
    with open(version + '.csv') as f:
        for r in csv.DictReader(f):
            key = int(r['process']), int(r['round'])
            module = r['module']
            name = module.split('-')[1].removesuffix('.so')
            assert key not in runs[name] and int(r['items']) == 100000
            runs[name][key] = {k: int(r[k]) for k in ('cycles', 'cpu_ns', 'wall_ns',
                                                      'instructions', 'branches', 'misses')}
    print(version, 'per item except time (ms per call) and misses (per call)')
    print('case      cycles  cpu_ms  wall_ms  insns  branches  misses')
    for name in ['candidate', 'unchecked', 'compact', 'packed', 'direct', 'flat', 'grouped', 'tree']:
        data = runs[name]
        assert len(data) == 144 and data.keys() == runs['flat'].keys()
        mids = {k: median(r[k] for r in data.values()) for k in data[1, 0]}
        for k in ('instructions', 'branches'):
            expected = int(trace[f'./{version}-{name}.so'][k])
            assert round(mids[k] / 100000) == expected
        print(f"{name:10} {mids['cycles']/1e5:6.1f} {mids['cpu_ns']/1e6:7.3f} "
              f"{mids['wall_ns']/1e6:7.3f} {mids['instructions']/1e5:7.2f} "
              f"{mids['branches']/1e5:7.2f} {mids['misses']:6.1f}")
    for name, ref in [('candidate', 'flat'), ('unchecked', 'candidate'), ('compact', 'unchecked'),
                      ('packed', 'compact'), ('packed', 'candidate'), ('packed', 'flat'),
                      ('direct', 'flat'), ('grouped', 'flat'), ('tree', 'packed')]:
        print(name, 'vs', ref)
        for k in ('cycles', 'cpu_ns', 'wall_ns'):
            ratios = [r[k] / runs[ref][i][k] - 1 for i, r in runs[name].items()]
            q1, _, q3 = quantiles(ratios, n=4)
            print(f'  {k:7} {median(ratios):+.1%}  IQR {q1:+.1%} to {q3:+.1%}  '
                  f'{sum(x < 0 for x in ratios)} wins')
