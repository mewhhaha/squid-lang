"""Summarize fresh Gdev observations from the two optional compiler probes."""
from collections import Counter, defaultdict
from hashlib import sha256
import json
from pathlib import Path
import sys


def declarations(trace):
    units, reachable = {}, {}
    samples = defaultdict(dict)
    for line in trace.read_text().splitlines():
        tag, unit, *rest = line.split()
        if tag == "PROBEM":
            assert unit not in units
            path = " ".join(rest)
            units[unit] = "ink" if "/ink/" in path else "std" if "/std/" in path else "gdev"
            continue
        key = unit, *rest[:2]
        if tag == "PROBEL":
            if rest[:2] != ["0", "0"]:
                assert key not in reachable
                reachable[key] = int(rest[2])
        else:
            assert tag not in samples[key]
            samples[key][tag] = int(rest[2])
    assert len(units) == 341
    groups = defaultdict(Counter)
    for key, times in samples.items():
        name = units[key[0]] + ("_reachable" if reachable[key] else "_outside")
        groups[name].update(bodies=1, references_ns=times["PROBED"],
                            infer_ns=times["PROBEI"], finish_ns=times["PROBEF"])
    return groups


def summaries(path):
    scans, module_scans, queries = Counter(), Counter(), []
    for line in path.read_text().splitlines():
        tag, unit, binding, value = line.split()
        if tag == "PROBES":
            scans[unit, binding] += 1
            if value == "1":
                module_scans[unit] += 1
        else:
            assert tag == "PROBEQ"
            queries.append((unit, binding, value))
    return dict(scans=sum(scans.values()), functions=len(scans),
                module_scans=sum(module_scans.values()), modules_solved=len(module_scans),
                queries=len(queries), nonzero=sum(v != "0" for _, _, v in queries),
                digest=sha256(json.dumps(queries).encode()).hexdigest())


if __name__ == "__main__":
    folder = Path(sys.argv[1])
    record = dict(declarations=[declarations(path) for path in sorted(folder.glob("release-trace*"))])
    for name in ("before", "after"):
        record[name] = summaries(folder / (name + ".txt"))
    assert record["before"]["digest"] == record["after"]["digest"]
    print(json.dumps(record, indent=2, sort_keys=True))
