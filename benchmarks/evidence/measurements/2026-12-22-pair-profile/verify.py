"""Use the original invocation harness to check all control modules."""
import ctypes as c
from pathlib import Path
import random
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / '2026-12-22-consumers'))
import bench

rng = random.Random(142)
checks = [[], [1], [0], [0xffffffff], [7, 7, 7], [2, 1, 1, 0xffffffff], [2, 1, 3, 7, 0, 9]]
checks += [[rng.getrandbits(32) for i in range(rng.randrange(1024))] for _ in range(100)]
for aot in sys.argv[1:]:
    with tempfile.TemporaryDirectory() as work:
        for line in Path(__file__).with_name('modules.sha256').read_text().splitlines():
            name = Path(line.split()[1]).stem
            invoke, drop = bench.guest(aot, work, name)
            for xs in checks:
                bench.PACKET = (c.c_uint32 * (len(xs) + 1))(len(xs), *xs)
                total = sum(xs) + len(xs) + min(xs, default=0) + max(xs, default=0)
                bench.EXPECTED = total & 0xffffffff
                invoke()
            drop()
            print(name, aot, len(checks))
