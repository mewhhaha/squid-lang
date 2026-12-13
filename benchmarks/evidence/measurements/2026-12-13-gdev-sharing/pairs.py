"""Measure worker startup costs in adjacent pairs, splitting user and system CPU."""
from hashlib import sha256
from pathlib import Path
from resource import getrusage, RUSAGE_CHILDREN
import sys
from tempfile import TemporaryDirectory

from sharing import config, digest, library_cases, measure, record


def compare(root, binaries, pairs, library):
    inputs = digest(root)
    hashes = {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    record(inputs=inputs, binaries=hashes)
    with TemporaryDirectory() as tmp:
        if library:
            cases = library_cases(root, binaries, tmp)
        else:
            cases = {tag: (config(root, compiler), None) for tag, compiler in binaries.items()}
        for pair in range(pairs):
            for tag in list(binaries)[::(-1 if pair % 2 else 1)]:
                before = getrusage(RUSAGE_CHILDREN)
                row = measure(*cases[tag], False, None)
                after = getrusage(RUSAGE_CHILDREN)
                assert row["fresh"] == (226 if library else 341)
                record(pair=pair, tag=tag, **row, faults=after.ru_minflt - before.ru_minflt,
                       user_ms=round((after.ru_utime - before.ru_utime) * 1000, 3),
                       system_ms=round((after.ru_stime - before.ru_stime) * 1000, 3))
    assert inputs == digest(root)
    assert hashes == {k: sha256(v.read_bytes()).hexdigest() for k, v in binaries.items()}
    record(inputs=inputs)


if __name__ == "__main__":
    root, baseline, candidate = map(Path, sys.argv[1:4])
    library = "--library" in sys.argv[5:]
    binaries = (dict(previous=baseline, shared=candidate) if library
                else dict(previous_source=baseline, source=candidate))
    compare(root, binaries, int(sys.argv[4]), library)
