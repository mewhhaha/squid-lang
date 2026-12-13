"""Split the prior five declaration traces by the actual prelude boundary."""
from collections import Counter, defaultdict
from pathlib import Path
import json
import sys


def trace(file):
    groups, reached = {}, {}
    samples = Counter()
    for line in file.read_text().splitlines():
        tag, unit, *fields = line.split()
        if tag == "PROBEM":
            path = " ".join(fields)
            groups[unit] = ("prelude" if path.endswith("/std/prelude.sq") else
                            "std" if "/std/" in path else "ink" if "/ink/" in path else "gdev")
            continue
        key = unit, *fields[:2]
        if tag == "PROBEL":
            reached[key] = int(fields[2])
        else:
            assert tag in ("PROBEI", "PROBED", "PROBEF")
            samples[key] += int(fields[2])
    assert len(groups) == 341 and len(samples) == 10286
    summary = defaultdict(Counter)
    for key, ns in samples.items():
        name = groups[key[0]] + ("_reachable" if reached[key] else "_outside")
        summary[name].update(bodies=1, ns=ns)
    return summary


if __name__ == "__main__":
    runs = [trace(file) for file in sorted(Path(sys.argv[1]).glob("release-trace*"))]
    assert len(runs) == 5
    print(json.dumps(runs, indent=2, sort_keys=True))
